#if DEBUG
import AppKit
import KeydeckCore

/// Lets several development copies act as different Macs on one machine. While active, nothing may
/// capture or post input, or touch the real clipboard, lock screen or network: every function that
/// does so checks `isActive` itself. See scripts/rehearse.sh. Not part of release builds.
enum Rehearsal {
    static let profile = ProcessInfo.processInfo.environment["KEYDECK_PROFILE"]
    static var isActive: Bool { profile != nil }

    /// A made-up display, given as "width height widthInMillimetres heightInMillimetres".
    static let desktop: Desktop? = {
        let numbers = (ProcessInfo.processInfo.environment["KEYDECK_DISPLAY"] ?? "").split(separator: " ").compactMap { Double($0) }
        guard isActive, numbers.count == 4 else { return nil }
        return Desktop(displays: [Display(frame: CGRect(x: 0, y: 0, width: numbers[0], height: numbers[1]),
                                          millimeters: CGSize(width: numbers[2], height: numbers[3]))])
    }()

    static func start(_ model: AppModel, setPage: @escaping @MainActor (String) -> Void) {
        guard let profile else { return }
        DistributedNotificationCenter.default().addObserver(
            forName: .init("keydeck.rehearsal.\(profile)"), object: nil, queue: .main) { note in
            let words = (note.object as? String ?? "").split(separator: " ", maxSplits: 1).map(String.init)
            MainActor.assumeIsolated { run(words, model, setPage) }
        }
    }

    @MainActor private static func run(_ words: [String], _ model: AppModel, _ setPage: (String) -> Void) {
        let main = model.main
        func mac(_ name: String?) -> MacID? { main?.macs.first { $0.name == name }?.id }
        switch words.first {
        case "role": model.choose(words.last == "main" ? .main : .receiver)
        case "pair": main?.nearby.first { $0.name == words.last }.map { main?.pair(with: $0) }
        case "confirm":
            main?.confirmPairing()
            model.receiver?.confirmPairing()
        case "cancel":
            main?.cancelPairing()
            model.receiver?.cancelPairing()
        case "jump": mac(words.last).map { main?.jump(to: $0) }
        case "home": main?.returnHome()
        case "above": mac(words.last).map { main?.move($0, to: .above) }
        case "left": mac(words.last).map { main?.move($0, to: .left) }
        case "unpair": mac(words.last).map { main?.unpair($0) }
        case "lock": main?.rehearseLock()
        case "window": model.openWindow()
        case "notice": model.hud.showPointerLock(true)
        case "page": setPage(words.last ?? "")
        default: break
        }
    }
}

struct NoPointer: PointerHolder {
    func park(at point: CGPoint) {}
    func hold(against location: CGPoint) {}
    func release(at point: CGPoint?) {}
}
#endif
