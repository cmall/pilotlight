import SwiftUI

struct AlertsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.monitor.alerts.isEmpty {
                ContentUnavailableView("No Alerts",
                                       systemImage: "bell",
                                       description: Text("You'll see an entry here when a server goes down, comes back, or restarts."))
            } else {
                List(model.monitor.alerts) { alert in
                    AlertRow(alert: alert)
                        .padding(.vertical, 3)
                }
            }
        }
        .navigationTitle("Alerts")
        .toolbar {
            ToolbarItem {
                Button("Clear", systemImage: "trash") { model.monitor.clearAlerts() }
                    .disabled(model.monitor.alerts.isEmpty)
                    .help("Clear alert history")
            }
        }
    }
}
