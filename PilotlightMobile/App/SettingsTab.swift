import SwiftUI
import UIKit

struct SettingsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var newHost = ""
    @State private var problem: String?
    @State private var confirmingUnpair = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Notifications", isOn: $settings.notifications.enabled)
                Picker("Notify about", selection: $settings.notifications.problemsOnly) {
                    Text("Everything").tag(false)
                    Text("Problems only").tag(true)
                }
                .disabled(!settings.notifications.enabled)
                LabeledContent("Delivery", value: delivery)
                if model.notificationsDenied {
                    Button("Allow Notifications in Settings…") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                }
            } header: {
                Text("Alerts")
            } footer: {
                Text(deliveryDetail)
            }

            Section {
                ForEach(model.settings.manualHosts, id: \.self) { host in
                    LabeledContent(host, value: status(host))
                }
                .onDelete { offsets in
                    for host in offsets.map({ model.settings.manualHosts[$0] }) { model.monitor.removeManualHost(host) }
                }
                HStack {
                    TextField("Add an address", text: $newHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onSubmit(add)
                    Button("Add", action: add).disabled(newHost.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            } header: {
                Text("Addresses")
            } footer: {
                Text("Macs on your Wi-Fi are found automatically. These are used everywhere else, over Tailscale or a VPN.")
            }

            Section {
                Button("Disconnect from These Macs", role: .destructive) { confirmingUnpair = true }
            } footer: {
                Text("Pilotlight \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            }
        }
        .scrollContentBackground(.hidden)
        .pageBackground()
        .navigationTitle("Settings")
        .onChange(of: settings.notifications.enabled) { _, on in
            Task { if on { await model.requestNotifications() } else { await model.syncCloud() } }
        }
        .onChange(of: settings.notifications.problemsOnly) { Task { await model.syncCloud() } }
        .confirmationDialog("Disconnect?", isPresented: $confirmingUnpair) {
            Button("Disconnect", role: .destructive) { model.unpair() }
        } message: {
            Text("Removes the network key and everything Pilotlight remembers on this device. Your Macs aren't affected.")
        }
    }

    private var delivery: String {
        switch model.cloud.status {
        case .active: "Instant (iCloud)"
        case .problem: "iCloud problem"
        default: "Periodic checks"
        }
    }

    private var deliveryDetail: String {
        switch model.cloud.status {
        case .active:
            "Your Macs send alerts through your private iCloud account, so they arrive within seconds wherever you are."
        case .problem(let message):
            "\(message). Until that's fixed, Pilotlight checks your Macs from time to time in the background."
        default:
            "Pilotlight checks your Macs when iOS lets it run in the background, so alerts can be late by an hour or more."
        }
    }

    private func add() {
        problem = model.monitor.addManualHost(newHost)
        if problem == nil { newHost = "" }
    }

    private func status(_ host: String) -> String {
        guard let key = EndpointKey.parse(host), let link = model.monitor.links[key] else { return "" }
        if let id = link.agentID, let server = model.monitor.servers[id] { return server.isOnline ? server.name : "Offline" }
        switch link.state {
        case .idle: return ""
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .failed(let reason): return reason
        }
    }
}
