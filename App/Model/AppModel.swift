import AppKit
import KeydeckCore
import Observation
import os
import ServiceManagement

struct LogEntry: Identifiable {
    let id = UUID()
    let time = Date()
    let text: String
}

/// A pairing in progress, on either Mac.
struct PairingPrompt: Equatable {
    enum Stage: Equatable {
        case connecting
        case compare(code: String)
        case waitingForOther(code: String)
        case failed(String)
    }
    var name: String
    var stage: Stage
}

@MainActor @Observable
final class AppModel {
    private(set) var hasAccessibility = Session.hasAccessibility
    private(set) var log: [LogEntry] = []
    private(set) var main: MainController?
    private(set) var receiver: ReceiverController?
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var clipboardAllowed = SystemClipboard.isAllowed

    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            store.save(settings)
            main?.settingsChanged(from: oldValue)
        }
    }
    private(set) var pairings: [Pairing]

    @ObservationIgnored let clipboard = SystemClipboard()
    @ObservationIgnored let hud = HUD()
    @ObservationIgnored var openWindow: () -> Void = {}
    @ObservationIgnored private let store = Store()
    @ObservationIgnored private let logger = Logger(subsystem: "com.rea-and.keydeck", category: "app")
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    init() {
        settings = store.loadSettings()
        pairings = store.loadPairings()
    }

    var device: PairingHandshake.Device { .init(id: settings.deviceID, name: Session.computerName) }

    var needsSetup: Bool { settings.role == nil || !hasAccessibility || pairings.isEmpty }

    func start() {
        // Without this, App Nap slows the app down whenever its window is hidden.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Forwarding mouse and keyboard input")
        startController()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Common modes, so it keeps running while a menu is open or a window is dragged.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func stop() {
        main?.stop()
        receiver?.stop()
        main = nil
        receiver = nil
    }

    /// Pairings belong to a role: a main Mac's receivers mean nothing once it becomes a receiver.
    func choose(_ role: Role?) {
        guard role != settings.role else { return }
        stop()
        settings.role = role
        settings.macs = []
        settings.layouts = [:]
        settings.shortcuts.macs = [:]
        setPairings([])
        startController()
    }

    /// A main Mac can have many receivers. A receiver follows one main Mac, so a new one replaces the old.
    func add(_ pairing: Pairing) {
        setPairings(settings.role == .receiver ? [pairing] : pairings.filter { $0.id != pairing.id } + [pairing])
        note("Paired with \(pairing.name)")
    }

    func removePairing(_ id: MacID) {
        guard let pairing = pairings.first(where: { $0.id == id }) else { return }
        setPairings(pairings.filter { $0.id != id })
        note("Unpaired from \(pairing.name)")
    }

    func note(_ text: String) {
        logger.notice("\(text, privacy: .public)")
        #if DEBUG
        if Rehearsal.isActive { fputs(text + "\n", stderr) }
        #endif
        log.append(LogEntry(text: text))
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            note("Could not change the login item: \(error.localizedDescription)")
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if enabled, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    private func setPairings(_ new: [Pairing]) {
        pairings = new
        if !store.save(new) { note("Could not save the pairing in the keychain") }
    }

    private func startController() {
        switch settings.role {
        case .main: main = MainController(model: self)
        case .receiver: receiver = ReceiverController(model: self)
        case nil: break
        }
    }

    private func tick() {
        let accessibility = Session.hasAccessibility
        if accessibility != hasAccessibility {
            hasAccessibility = accessibility
            note(accessibility ? "Accessibility permission granted" : "Accessibility permission removed")
        }
        let allowed = SystemClipboard.isAllowed
        if allowed != clipboardAllowed { clipboardAllowed = allowed }
        main?.tick()
        receiver?.tick()
    }
}
