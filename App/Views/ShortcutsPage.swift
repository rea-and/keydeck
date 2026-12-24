import Carbon.HIToolbox
import KeydeckCore
import SwiftUI

struct ShortcutsPage: View {
    @Bindable var model: AppModel
    let main: MainController

    var body: some View {
        Form {
            Section {
                row("Return to this Mac", "Also works when another Mac has stopped responding.",
                    Binding(get: { model.settings.shortcuts.returnHome },
                            set: { if let new = $0 { model.settings.shortcuts.returnHome = new } }), canClear: false)
                row("Lock pointer to the current screen", "Keeps the pointer from crossing, for games and full-screen apps.",
                    $model.settings.shortcuts.togglePointerLock)
            }
            Section("Switch to") {
                ForEach(main.macs) { mac in
                    row(mac.name, nil, $model.settings.shortcuts.macs[mac.id])
                }
                if main.macs.isEmpty { Text("Each Mac you pair gets a shortcut here.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Shortcuts")
    }

    private func row(_ title: String, _ detail: String?, _ shortcut: Binding<Shortcut?>, canClear: Bool = true) -> some View {
        LabeledContent {
            ShortcutRecorder(shortcut: shortcut, others: model.settings.shortcuts.all, canClear: canClear,
                             onRecording: main.setRecordingShortcut)
        } label: {
            Text(title)
            if let detail { Text(detail) }
        }
    }
}

/// Click, then press the new shortcut. Escape cancels.
private struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    let others: [Shortcut]
    let canClear: Bool
    let onRecording: (Bool) -> Void
    @State private var monitor: Any?
    @State private var problem: String?

    var body: some View {
        HStack(spacing: 6) {
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            Button(monitor != nil ? "Type shortcut…" : shortcut?.displayText ?? "None") {
                monitor == nil ? start() : stop()
            }
            .monospacedDigit()
            if canClear, shortcut != nil, monitor == nil {
                Button { shortcut = nil } label: {
                    Image(systemName: "xmark.circle.fill").accessibilityLabel("Remove shortcut")
                }
                .buttonStyle(.borderless)
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        problem = nil
        onRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            guard event.type == .keyDown else {
                stop()
                return event
            }
            let new = Shortcut(keyCode: event.keyCode, modifiers: UInt64(event.modifierFlags.rawValue))
            if event.keyCode == kVK_Escape, new.modifiers == 0 {
                stop()
            } else if !new.isUsable {
                problem = "Add ⌃, ⌥ or ⌘"
            } else if new != shortcut, others.contains(new) {
                problem = "Already in use"
            } else {
                shortcut = new
                stop()
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        problem = nil
        onRecording(false)
    }
}

extension Shortcut {
    @MainActor var displayText: String {
        let symbols = [(Self.control, "⌃"), (Self.option, "⌥"), (Self.shift, "⇧"), (Self.command, "⌘")]
        return symbols.filter { modifiers & $0.0 != 0 }.map(\.1).joined() + Self.keyName(keyCode)
    }

    private static let specialKeys: [Int: String] = [
        kVK_Escape: "Esc", kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]

    /// The letter or symbol printed by this key in the current keyboard layout.
    @MainActor private static func keyName(_ keyCode: UInt16) -> String {
        if let special = specialKeys[Int(keyCode)] { return special }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(keyCode)" }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, keyCode, UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys,
                           characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return "Key \(keyCode)" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}
