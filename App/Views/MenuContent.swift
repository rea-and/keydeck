import KeydeckCore
import SwiftUI

struct MenuContent: View {
    let model: AppModel

    var body: some View {
        if let main = model.main {
            MainMenu(model: model, main: main)
        } else if let receiver = model.receiver {
            Text(receiver.summary(pairedWith: model.pairings.first?.name))
        } else {
            Text("Not set up yet")
        }
        Divider()
        Button("Open Keydeck…", action: model.openWindow)
        Button("Quit Keydeck") { NSApp.terminate(nil) }
    }
}

private struct MainMenu: View {
    let model: AppModel
    let main: MainController

    var body: some View {
        if !model.hasAccessibility { Text("Accessibility permission needed") }
        if main.macs.isEmpty { Text("No Macs paired yet") }
        ForEach(main.macs) { mac in
            let state = main.links[mac.id] ?? .away
            Toggle(isOn: Binding(get: { main.active == mac.id },
                                 set: { _ in main.active == mac.id ? main.returnHome() : main.jump(to: mac.id) })) {
                Label(state.isUsable ? mac.name : "\(mac.name) (\(state.label.lowercased()))", systemImage: "display")
            }
            .disabled(!state.isUsable)
        }
        if !main.macs.isEmpty {
            Divider()
            Toggle("Lock Pointer to Current Screen", isOn: Binding(get: { main.isPointerLocked },
                                                                    set: main.setPointerLocked))
        }
    }
}

extension ReceiverController {
    func summary(pairedWith name: String?) -> String {
        guard let name else { return "Waiting to be paired" }
        if isControlled { return "Controlled by \(name)" }
        return connected == nil ? "Looking for \(name)" : "Connected to \(name)"
    }
}

extension MainController.LinkState {
    var isUsable: Bool {
        if case .ready = self { true } else { false }
    }

    var label: String {
        switch self {
        case .away: "Not found"
        case .connecting: "Connecting"
        case .failed: "Can’t connect"
        case .needsAccessibility: "Needs permission"
        case .ready(let isLocked): isLocked ? "Locked" : "Connected"
        }
    }

    var color: Color {
        switch self {
        case .away, .connecting: .secondary
        case .failed, .needsAccessibility: .orange
        case .ready: .green
        }
    }
}
