import SwiftUI

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.monitor.servers.isEmpty {
                Text(model.settings.monitorOthers ? "No servers found yet" : "Monitoring is off")
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else {
                ForEach(model.monitor.sortedServers) { server in
                    MenuBarServerRow(server: server)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }

            Divider().padding(.vertical, 4)

            HStack {
                Button("Open Dashboard") {
                    openWindow(id: "dashboard")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .help("Settings")
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .help("Quit Pilotlight")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .padding(.top, 4)
        }
        .padding(.top, 6)
        .frame(width: 320)
    }
}

private struct MenuBarServerRow: View {
    let server: Server

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: server.status)
            Text(server.name).lineLimit(1)
            Spacer()
            if server.isOnline {
                LiveView { _ in
                    HStack(spacing: 8) {
                        Text("CPU \(server.current.map { Format.percent($0.cpuTotal) } ?? "—")")
                        Text("Mem \(server.memoryFraction.map(Format.percent) ?? "—")")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            } else if server.status == .down {
                Text("Down").font(.caption.weight(.semibold)).foregroundStyle(.red)
            } else if server.status == .unanswered {
                Text("Not answering").font(.caption).foregroundStyle(.orange)
            } else if server.status == .away {
                Text(server.isAsleep ? "Asleep" : "Away").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Connecting…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
