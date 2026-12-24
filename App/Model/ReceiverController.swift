import AppKit
import KeydeckCore
import Network
import Observation

/// Runs on a Mac that is controlled by the main Mac.
@MainActor @Observable
final class ReceiverController {
    private(set) var connected: Pairing?
    private(set) var isControlled = false
    private(set) var networkProblem: String?
    private(set) var pairing: PairingPrompt?
    /// Pairing is offered while nothing is paired, or for a short time after asking for it.
    private(set) var pairingOpenUntil: Date?

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private var input: Announcement?
    @ObservationIgnored private var pairingOffer: Announcement?
    @ObservationIgnored private var pairingSession: PairingSession?
    /// Connections that have not proved they are paired yet.
    @ObservationIgnored private var candidates: [Peer] = []
    @ObservationIgnored private var peer: Peer?
    @ObservationIgnored private let injector = Injector(post: { $0.post(tap: .cghidEventTap) },
                                                        onActivity: { Session.declareActivity() })
    @ObservationIgnored private var desktop = Session.desktop
    @ObservationIgnored private var status = ReceiverStatus(canInject: false, screenLocked: false)
    @ObservationIgnored private var keyPressesWhenLocked = 0
    @ObservationIgnored private var assembler = ClipboardAssembler()
    /// The clipboard version the main Mac already has.
    @ObservationIgnored private var clipboardVersion = SystemClipboard.changeCount
    /// Some apps finish copying only after the pointer has left, so keep checking until this time.
    @ObservationIgnored private var sharesClipboardUntil = Date.distantPast

    init(model: AppModel) {
        self.model = model
        announce()
    }

    func stop() {
        injector.releaseEverything()
        input?.stop()
        pairingOffer?.stop()
        pairingSession?.cancel()
        candidates.forEach { $0.cancel() }
        peer?.close()
        peer = nil
    }

    var isPairingOpen: Bool { pairingOffer != nil }

    func openPairing() {
        pairingOpenUntil = Date().addingTimeInterval(180)
        updatePairingOffer()
    }

    func closePairing() {
        pairingOpenUntil = nil
        updatePairingOffer()
    }

    func unpair(_ id: MacID) {
        if connected?.id == id { peer?.send(.unpaired) }
        forget(id)
    }

    func tick() {
        if Date() < sharesClipboardUntil { shareClipboard() }
        if let end = pairingOpenUntil, end < Date(), pairingSession == nil { closePairing() }

        let current = Session.desktop
        if !current.isEmpty, current != desktop {
            desktop = current
            sendHello()
        }

        let new = ReceiverStatus(canInject: model.hasAccessibility, screenLocked: Session.isScreenLocked)
        guard new != status else { return }
        if new.screenLocked != status.screenLocked {
            if new.screenLocked {
                keyPressesWhenLocked = injector.keyPresses
                model.note("Screen locked")
            } else {
                model.note("Screen unlocked after \(injector.keyPresses - keyPressesWhenLocked) key presses from the main Mac")
            }
        }
        status = new
        peer?.send(.status(status))
    }

    // MARK: Pairing

    func confirmPairing() {
        guard case .compare(let code) = pairing?.stage else { return }
        pairing?.stage = .waitingForOther(code: code)
        pairingSession?.confirm()
    }

    func cancelPairing() {
        pairingSession?.cancel()
        pairingSession = nil
        pairing = nil
    }

    private func updatePairingOffer() {
        let shouldOffer = model.pairings.isEmpty || pairingOpenUntil != nil
        if !shouldOffer {
            pairingOffer?.stop()
            pairingOffer = nil
        } else if pairingOffer == nil {
            pairingOffer = Announcement(KeydeckService.pairing, device: model.device, parameters: { .tcp },
                                        onConnection: { [weak self] in self?.startPairing($0) })
        }
    }

    private func startPairing(_ connection: NWConnection) {
        guard pairingSession == nil else { return connection.cancel() }
        let session = PairingSession(connection, device: model.device, isInitiator: false)
        pairingSession = session
        session.start { [weak self] event in
            guard let self else { return }
            switch event {
            case .showCode(let code, let device):
                pairing = PairingPrompt(name: device.name, stage: .compare(code: code))
                model.openWindow()
            case .paired(let result):
                pairing = nil
                pairingSession = nil
                pairingOpenUntil = nil
                model.add(result)
                announce()
            case .failed(let reason):
                pairing?.stage = .failed(reason)
                pairingSession = nil
            }
        }
    }

    private func forget(_ id: MacID) {
        if connected?.id == id { lostPeer() }
        model.removePairing(id)
        announce()
    }

    // MARK: Connection

    /// Restarts the announcement, which is how new or removed pairings take effect.
    private func announce() {
        input?.stop()
        input = nil
        let pairings = model.pairings
        if !pairings.isEmpty {
            input = Announcement(KeydeckService.input, device: model.device,
                                 parameters: { SecureTransport.parameters(accepting: pairings) },
                                 onConnection: { [weak self] in self?.accept($0) },
                                 onProblem: { [weak self] in self?.networkProblem = $0 })
        }
        updatePairingOffer()
    }

    private func accept(_ connection: NWConnection) {
        guard candidates.count < 8 else { return connection.cancel() }
        let candidate = Peer(connection)
        candidates.append(candidate)
        candidate.start(onState: { [weak self, weak candidate] state in
            onMain {
                guard let self, let candidate else { return }
                switch state {
                case .ready: self.adopt(candidate)
                case .closed: self.closed(candidate)
                }
            }
        }, onMessage: { [weak self, weak candidate, injector] message in
            // Input goes straight to the system, without waiting for the main thread.
            // Only a paired Mac gets past the handshake, so any message here can be trusted.
            injector.handle(message)
            guard !message.isFrequentInput else { return }
            onMain {
                guard let self, let candidate, self.peer === candidate else { return }
                self.receive(message)
            }
        })
        // A connection that never completes the handshake must not hold a place.
        Task { [weak self, weak candidate] in
            try? await Task.sleep(for: .seconds(10))
            if let self, let candidate, candidates.contains(where: { $0 === candidate }) { candidate.cancel() }
        }
    }

    private func adopt(_ new: Peer) {
        candidates.removeAll { $0 === new }
        let old = peer
        peer = new
        old?.cancel()
        injector.releaseEverything()
        connected = model.pairings.first
        clipboardVersion = SystemClipboard.changeCount
        model.note("Main Mac connected")
        sendHello()
        new.send(.status(status))
    }

    private func closed(_ old: Peer) {
        candidates.removeAll { $0 === old }
        guard peer === old else { return }
        lostPeer()
        model.note("Main Mac disconnected")
    }

    private func lostPeer() {
        let old = peer
        peer = nil
        connected = nil
        isControlled = false
        injector.releaseEverything()
        old?.close()
    }

    private func sendHello() {
        peer?.send(.hello(Hello(name: Session.computerName, desktop: desktop, hardwareAddresses: WakeOnLAN.ownAddresses())))
    }

    private func receive(_ message: Message) {
        switch message {
        case .ping: peer?.send(.pong)
        case .enter(let event):
            isControlled = true
            sharesClipboardUntil = .distantPast
            if event.announce { model.hud.show(Session.computerName, symbol: "cursorarrow.motionlines") }
        case .leave:
            isControlled = false
            sharesClipboardUntil = Date().addingTimeInterval(3)
            shareClipboard()
        case .pointerLock(let locked): model.hud.showPointerLock(locked)
        case .typingBlocked:
            model.hud.show("Typing is blocked by a password field on your main Mac", symbol: "keyboard.badge.ellipsis")
        case .lockScreen:
            model.note("Locking with the main Mac")
            Session.lockScreen()
        case .wakeScreen: Session.declareActivity()
        case .clipboardStart(let transfer):
            if model.settings.sharesClipboard { assembler.start(transfer) }
        case .clipboardChunk(let chunk):
            guard let content = assembler.add(chunk) else { break }
            model.clipboard.write(content) { [weak self] in self?.clipboardVersion = $0 }
        case .unpaired:
            guard let id = connected?.id else { break }
            model.note("The main Mac removed the pairing")
            forget(id)
        default: break
        }
    }

    /// Called when the pointer leaves this Mac, so what was copied here can be pasted there.
    private func shareClipboard() {
        let version = SystemClipboard.changeCount
        guard model.settings.sharesClipboard, version != clipboardVersion else { return }
        clipboardVersion = version
        let peer = peer
        model.clipboard.read { content in
            if let content { peer?.send(content) }
        }
    }
}

private extension Message {
    /// Handled entirely by the injector.
    var isFrequentInput: Bool {
        switch self {
        case .pointer, .scroll, .key, .media: true
        default: false
        }
    }
}
