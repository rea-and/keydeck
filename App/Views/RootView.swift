import KeydeckCore
import SwiftUI

struct RootView: View {
    private enum Page: String, Hashable { case screens, connection, shortcuts, general, activity }

    let model: AppModel
    @State private var page = Page.screens

    var body: some View {
        Group {
            if let role = model.settings.role {
                NavigationSplitView {
                    List(selection: $page) {
                        if role == .main {
                            Label("Screens", systemImage: "display.2").tag(Page.screens)
                            Label("Shortcuts", systemImage: "command").tag(Page.shortcuts)
                        } else {
                            Label("Connection", systemImage: "display").tag(Page.connection)
                        }
                        Label("General", systemImage: "gearshape").tag(Page.general)
                        Label("Activity", systemImage: "list.bullet").tag(Page.activity)
                    }
                    .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
                } detail: {
                    detail
                }
                .onAppear { page = role == .main ? .screens : .connection }
            } else {
                WelcomeView(model: model)
            }
        }
        .frame(minWidth: 720, minHeight: 520)
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .init("rehearsal.page"))) { note in
            page = (note.object as? String).flatMap(Page.init) ?? page
        }
        #endif
        .sheet(isPresented: Binding(get: { prompt != nil }, set: { if !$0 { cancelPairing() } })) {
            if let prompt { PairingView(prompt: prompt, confirm: confirmPairing, cancel: cancelPairing) }
        }
    }

    @ViewBuilder private var detail: some View {
        switch page {
        case .screens: if let main = model.main { ScreensPage(model: model, main: main) }
        case .connection: if let receiver = model.receiver { ConnectionPage(model: model, receiver: receiver) }
        case .shortcuts: if let main = model.main { ShortcutsPage(model: model, main: main) }
        case .general: GeneralPage(model: model)
        case .activity: ActivityPage(model: model)
        }
    }

    private var prompt: PairingPrompt? { model.main?.pairing ?? model.receiver?.pairing }

    private func confirmPairing() {
        model.main?.confirmPairing()
        model.receiver?.confirmPairing()
    }

    private func cancelPairing() {
        model.main?.cancelPairing()
        model.receiver?.cancelPairing()
    }
}

private struct WelcomeView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 28) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            VStack(spacing: 8) {
                Text("One mouse and keyboard for all your Macs").font(.title.weight(.semibold))
                Text("Open Keydeck on each Mac. Which one is this?").foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                choice(.main, "Main Mac", "Its mouse and keyboard control the others.", "keyboard")
                choice(.receiver, "Receiver", "It is controlled from the main Mac.", "display")
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func choice(_ role: Role, _ title: String, _ detail: String, _ symbol: String) -> some View {
        Button { model.choose(role) } label: {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.tint).frame(height: 44)
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(width: 230, height: 170)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct PairingView: View {
    let prompt: PairingPrompt
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            switch prompt.stage {
            case .connecting:
                ProgressView()
                Text("Connecting to \(prompt.name)…").font(.headline)
            case .compare(let code), .waitingForOther(let code):
                Text("Pair with \(prompt.name)?").font(.headline)
                Text("\(code.prefix(3)) \(code.suffix(3))")
                    .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                Text(isWaiting ? "Now confirm on \(prompt.name)." : "Continue only if \(prompt.name) shows the same code.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .failed(let reason):
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                Text("Pairing didn’t finish").font(.headline)
                Text(reason).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack {
                Button(isFailed ? "Close" : "Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                if case .compare = prompt.stage {
                    Button("Codes Match", action: confirm).keyboardShortcut(.defaultAction)
                }
                if isWaiting { ProgressView().controlSize(.small) }
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 360)
    }

    private var isWaiting: Bool {
        if case .waitingForOther = prompt.stage { true } else { false }
    }
    private var isFailed: Bool {
        if case .failed = prompt.stage { true } else { false }
    }
}

/// Shown on every page that depends on it, until the permission is granted.
struct AccessibilityNotice: View {
    let model: AppModel

    var body: some View {
        if !model.hasAccessibility {
            Section {
                LabeledContent {
                    Button("Allow…", action: Session.requestAccessibility)
                } label: {
                    Label("Keydeck needs Accessibility permission", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                    Text(model.settings.role == .main
                         ? "macOS requires it to pass your mouse and keyboard on to other Macs."
                         : "macOS requires it to accept the mouse and keyboard of your main Mac.")
                }
            }
        }
    }
}
