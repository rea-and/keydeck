import AppKit
import Carbon.HIToolbox
import IOKit.pwr_mgt
import KeydeckCore
import SystemConfiguration

/// Facts about this Mac and the logged-in session.
enum Session {
    static var isScreenLocked: Bool {
        #if DEBUG
        if Rehearsal.isActive { return false }
        #endif
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Some password fields switch this on, which hides the keyboard from every other app.
    static var isSecureInputActive: Bool {
        #if DEBUG
        if Rehearsal.isActive { return false }
        #endif
        return IsSecureEventInputEnabled()
    }

    /// Replays an event from the main Mac on this one.
    static func post(_ event: CGEvent) {
        #if DEBUG
        if Rehearsal.isActive { return }
        #endif
        event.post(tap: .cghidEventTap)
    }

    static var hasAccessibility: Bool {
        #if DEBUG
        if Rehearsal.isActive { return true }
        #endif
        return AXIsProcessTrusted()
    }

    /// Shows the system prompt, which also adds Keydeck to the Accessibility list.
    static func requestAccessibility() {
        // The value of kAXTrustedCheckOptionPrompt, which Swift 6 cannot import safely.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static var computerName: String {
        #if DEBUG
        if let profile = Rehearsal.profile { return profile }
        #endif
        return SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
    }

    /// Online rather than active displays, so a Mac whose screen is asleep still has a layout.
    static var desktop: Desktop {
        #if DEBUG
        if let desktop = Rehearsal.desktop { return desktop }
        #endif
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return Desktop(displays: []) }
        return Desktop(displays: ids.prefix(Int(count))
            .filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay && !CGDisplayBounds($0).isEmpty }
            .map { Display(frame: CGDisplayBounds($0), millimeters: CGDisplayScreenSize($0)) })
    }

    /// Same effect as Lock Screen in the Apple menu. There is no public function for it, so this uses
    /// the one behind that menu item, and falls back to its keyboard shortcut.
    static func lockScreen() {
        #if DEBUG
        if Rehearsal.isActive { return }
        #endif
        guard !isScreenLocked else { return }
        typealias Lock = @convention(c) () -> Int32
        if let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(library, "SACLockScreenImmediate") {
            _ = unsafeBitCast(symbol, to: Lock.self)()
            return
        }
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: isDown)
            event?.flags = [.maskControl, .maskCommand]
            event?.post(tap: .cghidEventTap)
        }
    }

    static func wakeOverNetwork(_ hardwareAddresses: [String]) {
        #if DEBUG
        if Rehearsal.isActive { return }
        #endif
        WakeOnLAN.wake(hardwareAddresses)
    }

    /// Turns the screen on, or keeps it on, as if someone touched this Mac.
    static func declareActivity() {
        #if DEBUG
        if Rehearsal.isActive { return }
        #endif
        let assertion = activityAssertion
        assertion.withLock { id in
            _ = IOPMAssertionDeclareUserActivity("Keydeck input" as CFString, kIOPMUserActiveLocal, &id)
        }
    }

    private static let activityAssertion = Locked(IOPMAssertionID(0))
}

/// Shared access to the clipboard, always off the main thread: reading can block while macOS asks
/// the user for permission.
final class SystemClipboard: Sendable {
    private let queue = DispatchQueue(label: "keydeck.clipboard", qos: .userInitiated)

    private static var pasteboard: NSPasteboard {
        #if DEBUG
        if let profile = Rehearsal.profile { return NSPasteboard(name: .init("keydeck.rehearsal.\(profile)")) }
        #endif
        return .general
    }

    static var changeCount: Int { pasteboard.changeCount }

    /// False when macOS will ask or refuse. Before the first read it is not known yet.
    static var isAllowed: Bool? {
        guard #available(macOS 15.4, *) else { return true }
        return switch NSPasteboard.general.accessBehavior {
        case .alwaysAllow: true
        case .ask, .alwaysDeny: false
        default: nil
        }
    }

    func read(_ completion: @escaping @MainActor @Sendable (ClipboardContent?) -> Void) {
        queue.async {
            // Apps empty the clipboard first and fill it a moment later. Wait for the second step.
            var waited = 0
            while waited < 10, Self.pasteboard.types?.isEmpty != false {
                Thread.sleep(forTimeInterval: 0.05)
                waited += 1
            }
            if waited > 0 { Thread.sleep(forTimeInterval: 0.05) }
            let content = ClipboardContent.read(from: Self.pasteboard)
            onMain { completion(content) }
        }
    }

    func write(_ content: ClipboardContent, _ completion: @escaping @MainActor @Sendable (Int) -> Void) {
        queue.async {
            let changeCount = content.write(to: Self.pasteboard)
            onMain { completion(changeCount) }
        }
    }
}
