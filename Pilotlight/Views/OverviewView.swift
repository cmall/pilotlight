import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?
    @State private var prompt: MachinePrompt?

    var body: some View {
        Group {
            if model.monitor.servers.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let issue = model.monitor.browserIssue {
                            Label(issue, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
                        }
                        MachineSections(prompt: $prompt, minimumWidth: 330) { selection = .server($0.id) }
                    }
                    .padding(20)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pageBackground()
        .navigationTitle("Overview")
        .toolbar { ToolbarItem { ArrangeMenu() } }
        .machinePrompt($prompt)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Servers Yet", systemImage: "server.rack")
        } description: {
            if !model.settings.monitorOthers {
                Text("Monitoring is turned off for this Mac. Turn on “Monitor other Macs” in Settings.")
            } else {
                Text("Install Pilotlight on each Mac mini, turn on “Share this Mac”, and use the same network key everywhere. They'll show up here automatically.")
            }
        } actions: {
            SettingsLink { Text("Open Settings") }
            if let issue = model.monitor.browserIssue {
                Text(issue).font(.caption).foregroundStyle(.orange)
            }
        }
    }
}
