import SwiftUI

@main
struct KeydeckApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: delegate.model)
        } label: {
            Image(systemName: menuSymbol)
                .accessibilityLabel("Keydeck")
        }
    }

    private var menuSymbol: String {
        if delegate.model.main?.isPointerLocked == true { return "lock.display" }
        let isRemote = delegate.model.main?.isControlling == true || delegate.model.receiver?.isControlled == true
        return isRemote ? "keyboard.fill" : "keyboard"
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.openWindow = { [weak self] in self?.showWindow() }
        #if DEBUG
        Rehearsal.start(model) { page in NotificationCenter.default.post(name: .init("rehearsal.page"), object: page) }
        #endif
        model.start()
        if model.needsSetup { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }

    /// Keydeck lives in the menu bar and shows a Dock icon only while its window is open.
    private func showWindow() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: RootView(model: model)))
            window.title = "Keydeck"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 820, height: 720))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("Main")
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
