import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var key = Transport.generateNetworkKey()
    @State private var share = true
    @State private var monitor = true
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Welcome to Pilotlight").font(.title2.weight(.semibold))
                    Text("Watch CPU, memory and network on your Macs, and get alerted when one goes down.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Network key").font(.headline)
                Text("Use the same key on every Mac. Paste the key from your first Mac here, or keep this new one and copy it to the others.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Network key", text: $key)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(key, forType: .string)
                        copied = true
                    }
                    Button("New") { key = Transport.generateNetworkKey(); copied = false }
                }
                if keyTooShort {
                    Text("Use at least 8 characters.").font(.caption).foregroundStyle(.red)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("This Mac").font(.headline)
                Toggle("Share this Mac's stats (turn on for each Mac mini)", isOn: $share)
                Toggle("Monitor other Macs and alert me when one goes down", isOn: $monitor)
            }

            HStack {
                Spacer()
                Button("Get Started") {
                    model.settings.shareThisMac = share
                    model.settings.monitorOthers = monitor
                    model.settings.networkKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if monitor && model.settings.notificationsEnabled {
                        model.alerter.requestNotificationPermission()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(keyTooShort || (!share && !monitor))
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var keyTooShort: Bool {
        key.trimmingCharacters(in: .whitespacesAndNewlines).count < 8
    }
}
