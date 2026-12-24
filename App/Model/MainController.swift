import AppKit
import KeydeckCore
import Network
import Observation

/// Runs on the Mac that owns the mouse and keyboard.
@MainActor @Observable
final class MainController {
    enum LinkState: Equatable {
        /// Not on the network right now.
        case away
        case connecting
        case failed(String)
        case needsAccessibility
        case ready(isLocked: Bool)
    }

    /// What the interface shows about each paired receiver.
    private(set) var links: [MacID: LinkState] = [:]
    /// Milliseconds, updated about once a second.
    private(set) var roundTrips: [MacID: Double] = [:]
    /// Receivers that accept pairing and are not paired yet.
    private(set) var nearby: [FoundMac] = []
    private(set) var active: MacID
    private(set) var isPointerLocked = false
    private(set) var isSecureInputActive = false
    private(set) var networkProblem: String?
    private(set) var arrangement = Arrangement()
    private(set) var pairing: PairingPrompt?

    /// The connection to one receiver.
    private final class Link {
        var peer: Peer?
        var isReady = false
        var status: ReceiverStatus?
        var lastPong = Date()
        var pingSent: Date?
        var retryAt = Date.distantPast
        var failures = 0
        var assembler = ClipboardAssembler()
        /// The clipboard version this receiver already has.
        var clipboardVersion: Int?
    }

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private var engine: InputEngine!
    @ObservationIgnored private var tap: EventTap?
    @ObservationIgnored private var receivers: Discovery?
    @ObservationIgnored private var pairable: Discovery?
    @ObservationIgnored private var endpoints: [MacID: NWEndpoint] = [:]
    @ObservationIgnored private var connections: [MacID: Link] = [:]
    @ObservationIgnored private var pairingSession: PairingSession?
    @ObservationIgnored private var desktop = Session.desktop
    @ObservationIgnored private var wasLocked = Session.isScreenLocked
    /// After this Mac wakes, receivers that reconnect are woken too, until this time.
    @ObservationIgnored private var wakesUntil = Date.distantPast
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    private var ownID: MacID { model.settings.deviceID }

    init(model: AppModel) {
        self.model = model
        active = model.settings.deviceID
        var pointer: any PointerHolder = ParkedPointer()
        #if DEBUG
        if Rehearsal.isActive { pointer = NoPointer() }
        #endif
        engine = InputEngine(main: model.settings.deviceID, pointer: pointer) { [weak self] notice in
            onMain { self?.handle(notice) }
        }
        engine.configure {
            $0.shortcuts = model.settings.shortcuts
            $0.doubleClickInterval = NSEvent.doubleClickInterval
            $0.isSuspended = wasLocked
        }
        restoreLayout()
        for mac in model.settings.macs { links[mac.id] = .away }

        receivers = Discovery(KeydeckService.input, onChange: { [weak self] in self?.found($0) },
                              onProblem: { [weak self] in self?.networkProblem = $0 })
        pairable = Discovery(KeydeckService.pairing, onChange: { [weak self] in self?.nearby = $0 })
        observePower()
    }

    func stop() {
        engine.reset()
        tap?.invalidate()
        tap = nil
        receivers?.stop()
        pairable?.stop()
        pairingSession?.cancel()
        for id in connections.keys { disconnect(id) }
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
    }

    var macs: [KnownMac] { model.settings.macs }
    var isControlling: Bool { active != ownID }

    func name(of id: MacID) -> String {
        id == ownID ? Session.computerName : macs.first { $0.id == id }?.name ?? "Mac"
    }

    // MARK: Actions

    func jump(to id: MacID) { engine.jump(to: id) }
    func returnHome() { engine.jump(to: ownID) }
    func setPointerLocked(_ locked: Bool) { engine.setPointerLocked(locked) }
    func setRecordingShortcut(_ recording: Bool) { engine.configure { $0.ignoresShortcuts = recording } }

    func move(_ id: MacID, to origin: CGPoint) {
        let snapped = arrangement.snappedOrigin(for: id, near: origin)
        guard let desktop = arrangement[id]?.desktop else { return }
        arrangement.set(id, desktop: desktop, origin: snapped)
        saveLayout()
    }

    func move(_ id: MacID, to side: Arrangement.Side) {
        arrangement.place(id, on: side)
        saveLayout()
    }

    func wake(_ id: MacID) {
        guard let mac = macs.first(where: { $0.id == id }) else { return }
        if let link = connections[id], link.isReady {
            link.peer?.send(.wakeScreen)
        } else {
            Session.wakeOverNetwork(mac.hardwareAddresses)
            wakesUntil = Date().addingTimeInterval(60)
        }
    }

    func unpair(_ id: MacID) {
        connections[id]?.peer?.send(.unpaired)
        forget(id)
    }

    func settingsChanged(from old: Settings) {
        let shortcuts = model.settings.shortcuts
        if shortcuts != old.shortcuts { engine.configure { $0.shortcuts = shortcuts } }
    }

    // MARK: Pairing

    func pair(with mac: FoundMac) {
        pairingSession?.cancel()
        pairing = PairingPrompt(name: mac.name, stage: .connecting)
        let session = PairingSession(NWConnection(to: mac.endpoint, using: .tcp), device: model.device, isInitiator: true)
        pairingSession = session
        session.start { [weak self] event in
            guard let self else { return }
            switch event {
            case .showCode(let code, let device):
                pairing = PairingPrompt(name: device.name, stage: .compare(code: code))
            case .paired(let result):
                pairing = nil
                pairingSession = nil
                finishPairing(result)
            case .failed(let reason):
                pairing?.stage = .failed(reason)
                pairingSession = nil
            }
        }
    }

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

    private func finishPairing(_ pairing: Pairing) {
        disconnect(pairing.id)
        model.add(pairing)
        if let index = macs.firstIndex(where: { $0.id == pairing.id }) {
            model.settings.macs[index].name = pairing.name
        } else {
            model.settings.macs.append(KnownMac(id: pairing.id, name: pairing.name))
            model.settings.shortcuts.assignDefault(to: pairing.id)
        }
        links[pairing.id] = .connecting
        connections[pairing.id] = Link()
    }

    private func forget(_ id: MacID) {
        disconnect(id)
        model.removePairing(id)
        model.settings.macs.removeAll { $0.id == id }
        model.settings.shortcuts.macs[id] = nil
        links[id] = nil
        arrangement.remove(id)
        saveLayout()
    }

    // MARK: Regular checks

    func tick() {
        updateTap()
        updateDesktop()
        let secure = Session.isSecureInputActive
        if secure != isSecureInputActive {
            isSecureInputActive = secure
            warnIfTypingIsBlocked()
        }
        updateLock()
        for pairing in model.pairings { check(pairing) }
        // Some apps finish copying only after the pointer has crossed.
        if isControlling { shareClipboard(with: active) }
    }

    private func updateTap() {
        if model.hasAccessibility, tap == nil {
            tap = EventTap(engine: engine)
        } else if !model.hasAccessibility, let tap {
            engine.reset()
            tap.invalidate()
            self.tap = nil
        }
    }

    private func updateDesktop() {
        let current = Session.desktop
        guard !current.isEmpty, current != desktop else { return }
        desktop = current
        restoreLayout()
    }

    private func check(_ pairing: Pairing) {
        let link = connections[pairing.id] ?? Link()
        connections[pairing.id] = link
        guard link.peer != nil else {
            if let endpoint = endpoints[pairing.id], Date() >= link.retryAt { connect(link, to: endpoint, pairing) }
            return
        }
        guard link.isReady else { return }
        let silence = Date().timeIntervalSince(link.lastPong)
        if silence > (active == pairing.id ? 2 : 6) {
            model.note("\(name(of: pairing.id)) stopped answering")
            disconnect(pairing.id)
        } else if link.pingSent == nil {
            link.pingSent = Date()
            link.peer?.send(.ping)
        }
    }

    // MARK: Connections

    private func found(_ macs: [FoundMac]) {
        endpoints = Dictionary(macs.map { ($0.id, $0.endpoint) }) { $1 }
        for (id, link) in connections where link.peer == nil {
            // Back on the network, so there is no reason to wait out an earlier failure.
            if endpoints[id] != nil { link.retryAt = .distantPast } else { links[id] = .away }
        }
    }

    private func connect(_ link: Link, to endpoint: NWEndpoint, _ pairing: Pairing) {
        let peer = Peer(NWConnection(to: endpoint, using: SecureTransport.parameters(from: ownID, to: pairing)))
        link.peer = peer
        if link.failures == 0 { links[pairing.id] = .connecting }
        peer.start(onState: { [weak self, weak peer] state in
            onMain {
                guard let self, let peer, let link = self.connections[pairing.id], link.peer === peer else { return }
                self.stateChanged(state, link, pairing)
            }
        }, onMessage: { [weak self, weak peer] message in
            onMain {
                guard let self, let peer, let link = self.connections[pairing.id], link.peer === peer else { return }
                self.receive(message, link, from: pairing.id)
            }
        })
    }

    private func stateChanged(_ state: Channel.State, _ link: Link, _ pairing: Pairing) {
        switch state {
        case .ready:
            link.isReady = true
            link.failures = 0
            link.lastPong = Date()
            link.pingSent = nil
            model.note("Connected to \(name(of: pairing.id))")
            if Date() < wakesUntil, model.settings.wakesTogether { link.peer?.send(.wakeScreen) }
        case .closed(let reason):
            let wasReady = link.isReady
            disconnect(pairing.id)
            guard let link = connections[pairing.id] else { return }
            link.failures = wasReady ? 0 : link.failures + 1
            link.retryAt = Date().addingTimeInterval(min(pow(2, Double(link.failures)), 30))
            if wasReady {
                model.note("Disconnected from \(name(of: pairing.id))")
            } else if link.failures == 2 {
                model.note("Cannot connect to \(name(of: pairing.id)): \(reason ?? "no answer")")
            }
            // A first failure is normal right after pairing or waking.
            if link.failures >= 2 { links[pairing.id] = .failed(reason ?? "No answer") }
        }
    }

    /// Drops the connection but keeps the pairing. `check` reconnects when it can.
    private func disconnect(_ id: MacID) {
        engine.setSender(nil, for: id)
        roundTrips[id] = nil
        let old = connections[id]
        connections[id] = old.map { old in
            let link = Link()
            link.failures = old.failures
            link.clipboardVersion = old.clipboardVersion
            return link
        }
        old?.peer?.close()
        if links[id] != nil { links[id] = endpoints[id] == nil ? .away : .connecting }
    }

    private func receive(_ message: Message, _ link: Link, from id: MacID) {
        switch message {
        case .hello(let hello):
            guard hello.version == Hello.currentVersion else {
                disconnect(id)
                connections[id]?.retryAt = Date().addingTimeInterval(30)
                links[id] = .failed("Runs a different version of Keydeck")
                return
            }
            update(id, with: hello)
        case .status(let status):
            link.status = status
            links[id] = status.canInject ? .ready(isLocked: status.screenLocked) : .needsAccessibility
            if status.canInject, let peer = link.peer {
                engine.setSender({ peer.send($0) }, for: id)
            } else {
                engine.setSender(nil, for: id)
            }
        case .pong:
            link.lastPong = Date()
            if let sent = link.pingSent { roundTrips[id] = link.lastPong.timeIntervalSince(sent) * 1000 }
            link.pingSent = nil
        case .clipboardStart(let transfer):
            if model.settings.sharesClipboard { link.assembler.start(transfer) }
        case .clipboardChunk(let chunk):
            guard let content = link.assembler.add(chunk) else { break }
            model.clipboard.write(content) { [weak self] version in
                guard let self else { return }
                connections[id]?.clipboardVersion = version
                // The pointer may already have moved on to another receiver.
                if active != id, isControlling { shareClipboard(with: active) }
            }
        case .unpaired:
            model.note("\(name(of: id)) removed the pairing")
            forget(id)
        default:
            break
        }
    }

    private func update(_ id: MacID, with hello: Hello) {
        guard let index = macs.firstIndex(where: { $0.id == id }) else { return }
        let old = macs[index].desktop
        model.settings.macs[index] = KnownMac(id: id, name: hello.name, desktop: hello.desktop,
                                              hardwareAddresses: hello.hardwareAddresses)
        guard !hello.desktop.isEmpty, hello.desktop != old || arrangement[id] == nil else { return }
        arrangement.place(id, desktop: hello.desktop)
        saveLayout()
    }

    // MARK: Layout

    /// Identifies an arrangement of this Mac's own displays.
    private var layoutKey: String {
        desktop.frames.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" }.sorted().joined(separator: " ")
    }

    private func restoreLayout() {
        let saved = model.settings.layouts[layoutKey] ?? [:]
        let previous = arrangement
        arrangement = Arrangement()
        arrangement.set(ownID, desktop: desktop, origin: .zero)
        for mac in macs where !mac.desktop.isEmpty {
            arrangement.place(mac.id, desktop: mac.desktop, near: saved[mac.id.uuidString] ?? previous[mac.id]?.origin)
        }
        let arrangement = arrangement
        engine.configure { $0.arrangement = arrangement }
    }

    private func saveLayout() {
        let arrangement = arrangement
        engine.configure { $0.arrangement = arrangement }
        model.settings.layouts[layoutKey] = Dictionary(uniqueKeysWithValues: arrangement.macs
            .filter { $0.key != ownID }.map { ($0.key.uuidString, $0.value.origin) })
    }

    // MARK: Control and clipboard

    private func handle(_ notice: InputEngine.Notice) {
        switch notice {
        case .activeChanged(_, let to):
            active = to
            if to != ownID { shareClipboard(with: to) }
            warnIfTypingIsBlocked()
        case .pointerLockChanged(let locked):
            isPointerLocked = locked
            if !isControlling { model.hud.showPointerLock(locked) }
        case .unreachable(let id):
            model.hud.show("\(name(of: id)) isn’t connected", symbol: "wifi.slash")
            if model.settings.wakesTogether { wake(id) }
        case .captureInterrupted:
            model.note("macOS paused input capture for a moment, so control returned to this Mac")
        }
    }

    /// Keys would silently go to this Mac instead, so say so on the screen people are looking at.
    private func warnIfTypingIsBlocked() {
        guard isSecureInputActive, isControlling else { return }
        connections[active]?.peer?.send(.typingBlocked)
        model.note("Typing stays on this Mac while one of its apps has a password field active")
    }

    private func shareClipboard(with id: MacID) {
        let version = SystemClipboard.changeCount
        guard model.settings.sharesClipboard, let link = connections[id], link.isReady,
              link.clipboardVersion != version else { return }
        link.clipboardVersion = version
        let peer = link.peer
        model.clipboard.read { content in
            if let content { peer?.send(content) }
        }
    }

    // MARK: Lock and wake

    private func updateLock() {
        let isLocked = Session.isScreenLocked
        guard isLocked != wasLocked else { return }
        wasLocked = isLocked
        engine.configure { $0.isSuspended = isLocked }
        if isLocked {
            engine.reset()
            if model.settings.locksTogether { sendToAll(.lockScreen) }
        } else {
            wakeAll()
        }
    }

    private func observePower() {
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Connections do not survive sleep. Closing them now makes reconnecting quick.
                    for id in self.connections.keys { self.disconnect(id) }
                }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wakeAll() }
            },
        ]
    }

    private func wakeAll() {
        guard model.settings.wakesTogether else { return }
        wakesUntil = Date().addingTimeInterval(60)
        sendToAll(.wakeScreen)
        let sleeping = macs.filter { connections[$0.id]?.isReady != true }.flatMap(\.hardwareAddresses)
        Session.wakeOverNetwork(sleeping)
    }

    #if DEBUG
    func rehearseLock() { sendToAll(.lockScreen) }
    #endif

    private func sendToAll(_ message: Message) {
        for link in connections.values where link.isReady { link.peer?.send(message) }
    }
}
