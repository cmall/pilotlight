import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            #if DEBUG
            if DebugLaunch.showsWidgets { WidgetGallery() } else { content }
            #else
            content
            #endif
        }
        .alert("Connect to These Macs?", isPresented: .init(
            get: { model.pendingPairing != nil }, set: { if !$0 { model.pendingPairing = nil } }),
               presenting: model.pendingPairing) { link in
            Button("Connect") { model.pair(link) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(model.needsSetup ? "Pilotlight will use the network key from this pairing code."
                                  : "This replaces the network key and addresses you're using now.")
        }
    }

    @ViewBuilder
    private var content: some View {
        @Bindable var model = model
        if model.needsSetup {
            PairingView()
        } else {
            TabView(selection: $model.tab) {
                Tab("Servers", systemImage: "server.rack", value: .servers) { ServersTab() }
                Tab("Media", systemImage: "play.tv", value: .media) { NavigationStack { MediaView() } }
                Tab("Internet", systemImage: "globe", value: .internet) { NavigationStack { InternetView() } }
                Tab("Alerts", systemImage: "bell", value: .alerts) { NavigationStack { AlertsTab() } }
                    .badge(model.monitor.downCount)
                Tab("Settings", systemImage: "gearshape", value: .settings) { NavigationStack { SettingsTab() } }
            }
            .tabViewStyle(.sidebarAdaptable)
        }
    }
}

struct ServersTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage("serverSort") private var sort: ServerSort = .name
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    @State private var prompt: MachinePrompt?

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.serverPath) {
            Group {
                if model.monitor.servers.isEmpty { empty } else { list }
            }
            .navigationTitle("Servers")
            .navigationDestination(for: String.self) { id in
                if let server = model.monitor.servers[id] {
                    ServerDetailView(server: server)
                } else {
                    ContentUnavailableView("Server Removed", systemImage: "server.rack")
                }
            }
        }
        #if DEBUG
        .task {
            guard let name = DebugLaunch.server else { return }
            try? await Task.sleep(for: .seconds(4))
            if let match = model.monitor.servers.values.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
                model.serverPath = [match.id]
            }
        }
        #endif
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 16) {
                FleetSummary(unreachable: nothingReachable)
                LiveView { now in
                    VStack(spacing: 26) {
                        ForEach(model.monitor.sections(sort: sort, grouping: grouping)) { section in
                            VStack(spacing: 12) {
                                SectionTitle(section: section)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16)], spacing: 16) {
                                    ForEach(section.servers) { server in
                                        NavigationLink(value: server.id) { ServerCard(server: server, now: now) }
                                            .buttonStyle(PressableStyle())
                                            .contextMenu { MachineMenu(server: server, prompt: $prompt) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .machinePrompt($prompt)
        .pageBackground()
        .refreshable {
            model.monitor.retryAll()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Everything down at once is almost always the phone's connection.
    private var nothingReachable: Bool {
        let servers = model.monitor.servers.values
        return servers.allSatisfy { !$0.isOnline } && servers.contains { $0.isDown || $0.isAway }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Looking for Your Servers", systemImage: "server.rack")
        } description: {
            Text(model.monitor.browserIssue ?? pendingText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pageBackground()
    }

    private var pendingText: String {
        let failures = model.monitor.pendingManualLinks.compactMap { link -> String? in
            if case .failed(let reason) = link.state { return "\(link.key.description): \(reason)" }
            return nil
        }
        return failures.isEmpty ? "They appear here within a few seconds." : failures.joined(separator: "\n")
    }
}

struct AlertsTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.alertLog.isEmpty {
                ContentUnavailableView("No Alerts", systemImage: "bell",
                                       description: Text("When one of your Macs goes down, restarts or loses its internet connection, it shows up here."))
            } else {
                List(model.alertLog) {
                    AlertRow(alert: $0).padding(.vertical, 4).listRowBackground(Color.primary.opacity(0.05))
                }
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pageBackground()
        .navigationTitle("Alerts")
        .toolbar {
            Button("Clear", systemImage: "trash") { model.clearAlerts() }.disabled(model.alertLog.isEmpty)
        }
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// One look says whether everything's fine.
private struct FleetSummary: View {
    @Environment(AppModel.self) private var model
    let unreachable: Bool

    var body: some View {
        let servers = model.monitor.sortedServers
        let down = servers.filter(\.isDown)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: unreachable ? "wifi.slash" : "flame.fill")
                    .font(.title2)
                    .foregroundStyle(unreachable ? Color.secondary : down.isEmpty ? .blue : .red)
                    .accessibilityHidden(true)
                Text(headline(servers, down)).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                ArrangeMenu().labelStyle(.iconOnly).font(.title3)
            }
            Text(unreachable ? "Away from home, turn on Tailscale or your VPN." : facts(servers))
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    private func headline(_ servers: [Server], _ down: [Server]) -> String {
        if unreachable { return "Can't reach your servers" }
        if down.count == 1 { return "\(down[0].name) is down" }
        if down.count > 1 { return "\(down.count) servers down" }
        let online = servers.filter(\.isOnline).count
        if online == servers.count { return servers.count == 1 ? "\(servers[0].name) is up" : "All \(online) up" }
        return online == 0 ? "Connecting…" : "\(online) of \(servers.count) up"
    }

    private func facts(_ servers: [Server]) -> String {
        let internet = servers.compactMap(\.internet).first
        let playing = servers.reduce(0) { $0 + ($1.media?.sessions.count ?? 0) }
        let downloading = servers.reduce(0.0) { $0 + ($1.media?.downloadRate ?? 0) }
        var parts: [String] = []
        if let up = internet?.isUp { parts.append(up ? "Internet up" + (internet?.latencyMs.map { ", \(Int($0.rounded())) ms" } ?? "") : "Internet down") }
        if playing > 0 { parts.append("\(playing) playing") }
        if downloading > 1_000 { parts.append("Downloading \(Format.rate(downloading))") }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}
