import KeydeckCore
import SwiftUI

/// The receiver's main page.
struct ConnectionPage: View {
    let model: AppModel
    let receiver: ReceiverController
    @State private var confirmsUnpairing = false

    var body: some View {
        Form {
            AccessibilityNotice(model: model)
            if let pairing = model.pairings.first {
                Section("Main Mac") {
                    LabeledContent {
                        Button("Unpair…") { confirmsUnpairing = true }
                    } label: {
                        StatusLabel(title: pairing.name, detail: receiver.summary(pairedWith: pairing.name),
                                    color: receiver.connected == nil ? .secondary : .green)
                    }
                    .confirmationDialog("Unpair from \(pairing.name)?", isPresented: $confirmsUnpairing) {
                        Button("Unpair", role: .destructive) { receiver.unpair(pairing.id) }
                    } message: {
                        Text("It will no longer be able to control this Mac.")
                    }
                }
            }
            Section {
                if receiver.isPairingOpen {
                    LabeledContent {
                        if receiver.pairingOpenUntil != nil {
                            Button("Stop", action: receiver.closePairing)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    } label: {
                        Text("Ready to pair")
                        Text("On your main Mac, open Keydeck and click Pair next to “\(Session.computerName)”.")
                    }
                } else {
                    LabeledContent {
                        Button("Pair…", action: receiver.openPairing)
                    } label: {
                        Text("Use a different main Mac")
                        Text("Pairing a new one replaces the current one.")
                    }
                }
                if let problem = receiver.networkProblem {
                    Label("Can’t be found on the network: \(problem)", systemImage: "exclamationmark.triangle.fill")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Connection")
    }
}

struct GeneralPage: View {
    @Bindable var model: AppModel
    @State private var confirmsRoleChange = false

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: model.setOpensAtLogin))
            }
            Section("Clipboard") {
                Toggle(isOn: $model.settings.sharesClipboard) {
                    Text("Share the clipboard")
                    Text("Text and images follow the pointer to the next Mac. Passwords copied from password managers and files are never sent.")
                }
                if model.settings.sharesClipboard, model.clipboardAllowed == false {
                    LabeledContent {
                        Button("Open Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!)
                        }
                    } label: {
                        Text("macOS asks before each paste")
                        Text("To stop that, allow Keydeck under Privacy & Security > Paste from Other Apps.")
                    }
                }
            }
            if model.settings.role == .main {
                Section("Lock and wake") {
                    Toggle(isOn: $model.settings.locksTogether) {
                        Text("Lock the other Macs with this one")
                    }
                    Toggle(isOn: $model.settings.wakesTogether) {
                        Text("Wake the other Macs with this one")
                        Text("For a Mac that is fully asleep, turn on “Wake for network access” in its Battery or Energy settings.")
                    }
                }
            }
            Section {
                LabeledContent {
                    Button("Change…") { confirmsRoleChange = true }
                } label: {
                    Text("Role")
                    Text(model.settings.role == .main ? "Main Mac: controls the others" : "Receiver: controlled by the main Mac")
                }
                .confirmationDialog("Change this Mac’s role?", isPresented: $confirmsRoleChange) {
                    Button("Change Role", role: .destructive) { model.choose(nil) }
                } message: {
                    Text("This removes its pairings, so you’ll need to pair again.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("General")
    }
}

struct ActivityPage: View {
    let model: AppModel

    var body: some View {
        Form {
            if model.main?.isSecureInputActive == true {
                Section {
                    Label("An app on this Mac is blocking key capture, usually because a password field is active. Typing on other Macs works again once it closes.",
                          systemImage: "lock.fill")
                }
            }
            Section {
                ForEach(model.log.reversed()) { entry in
                    LabeledContent(entry.text) { Text(entry.time, format: .dateTime.hour().minute().second()) }
                }
                if model.log.isEmpty { Text("Nothing has happened yet.").foregroundStyle(.secondary) }
            } footer: {
                Text("What you type is never recorded.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Activity")
    }
}
