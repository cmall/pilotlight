import SwiftUI

enum SidebarItem: Hashable {
    case overview
    case media
    case internet
    case server(String)
    case alerts
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .overview
    @State private var showingAddHost = false
    @State private var isOnScreen = true
    @State private var prompt: MachinePrompt?
    /// Moves on only while the order depends on live readings.
    @State private var clock = Date()
    @AppStorage("serverSort") private var sort: ServerSort = .name
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    @AppStorage("collapsedGroups") private var collapsed = CollapsedGroups()

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            detail
        }
        .environment(\.isOnScreen, isOnScreen)
        #if DEBUG
        .onAppear { DebugSnapshot.page = { selection = $0 } }
        #endif
        .background(WindowVisibility(isOnScreen: $isOnScreen))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddHost = true
                } label: {
                    Label("Add Server", systemImage: "plus")
                }
                .help("Connect to a Mac by address")
            }
        }
        .sheet(isPresented: $showingAddHost) {
            AddHostSheet()
        }
        .sheet(isPresented: .constant(model.needsSetup)) {
            OnboardingView()
                .interactiveDismissDisabled()
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Label("Overview", systemImage: "square.grid.2x2")
                .tag(SidebarItem.overview)
            Label {
                HStack {
                    Text("Media")
                    Spacer()
                    let playing = model.monitor.servers.values.reduce(0) { $0 + ($1.media?.sessions.count ?? 0) }
                    if playing > 0 {
                        Text("\(playing) playing").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "play.tv")
            }
            .tag(SidebarItem.media)
            Label {
                HStack {
                    Text("Internet")
                    Spacer()
                    if model.monitor.servers.values.first(where: \.isThisMac)?.internet?.isUp == false {
                        Text("Down").font(.caption.weight(.semibold)).foregroundStyle(.red)
                    }
                }
            } icon: {
                Image(systemName: "globe")
            }
            .tag(SidebarItem.internet)

            let _ = clock
            let sections = model.monitor.sections(sort: sort, grouping: grouping)
            ForEach(sections) { section in
                if section.title == nil {
                    Section("Servers") { rows(section, of: sections) }
                } else {
                    let isCollapsed = collapsed.contains(section, grouping)
                    Section(isExpanded: Binding(get: { !isCollapsed }, set: { collapsed.set(section.title, grouping, !$0) })) {
                        rows(section, of: sections)
                    } header: {
                        SidebarGroupTitle(section: section, isCollapsed: isCollapsed)
                            .contextMenu { GroupMenu(section: section, sections: sections) }
                    }
                }
            }
            if model.monitor.servers.isEmpty || !model.monitor.pendingManualLinks.isEmpty {
                Section(model.monitor.servers.isEmpty ? "Servers" : "Not Connected Yet") {
                    ForEach(model.monitor.pendingManualLinks) { link in
                        PendingHostRow(link: link)
                    }
                    if model.monitor.servers.isEmpty && model.monitor.pendingManualLinks.isEmpty {
                        Text(model.settings.monitorOthers ? "Searching…" : "Monitoring is off")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Label {
                    HStack {
                        Text("Alerts")
                        Spacer()
                        if model.monitor.downCount > 0 {
                            Text("\(model.monitor.downCount) down")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.red.opacity(0.2), in: Capsule())
                                .foregroundStyle(.red)
                        }
                    }
                } icon: {
                    Image(systemName: "bell")
                }
                .tag(SidebarItem.alerts)
            }
        }
        .safeAreaInset(edge: .bottom) {
            ThisMacFooter()
        }
        .machinePrompt($prompt)
        .task(id: sort.isLive && isOnScreen) {
            while sort.isLive, isOnScreen, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                clock = Date()
            }
        }
    }

    private func rows(_ section: ServerSection, of sections: [ServerSection]) -> some View {
        ForEach(section.servers) { server in
            ServerRow(server: server)
                .tag(SidebarItem.server(server.id))
                .contextMenu { serverMenu(server, section, sections) }
        }
        .onMove { offsets, target in
            var ids = section.servers.map(\.id)
            ids.move(fromOffsets: offsets, toOffset: target)
            // The other groups keep the order they're shown in.
            model.monitor.setOrder(sections.flatMap { $0.id == section.id ? ids : $0.servers.map(\.id) })
            sort = .manual
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .server(let id):
            if let server = model.monitor.servers[id] {
                ServerDetailView(server: server)
                    .id(id)
            } else {
                ContentUnavailableView("Server removed", systemImage: "server.rack")
            }
        case .alerts:
            AlertsView()
        case .media:
            MediaView()
        case .internet:
            InternetView()
        case .overview, nil:
            OverviewView(selection: $selection)
        }
    }

    @ViewBuilder
    private func serverMenu(_ server: Server, _ section: ServerSection, _ sections: [ServerSection]) -> some View {
        Button(server.muted ? "Unmute Alerts" : "Mute Alerts") {
            model.monitor.setMuted(server, !server.muted)
        }
        MachineMenu(server: server, section: section, sections: sections, prompt: $prompt)
        if !server.isOnline {
            Divider()
            Button("Remove “\(server.name)”", role: .destructive) {
                if selection == .server(server.id) { selection = .overview }
                model.monitor.forget(server)
            }
        }
    }
}

/// Says how its machines are doing while they're folded away.
private struct SidebarGroupTitle: View {
    let section: ServerSection
    let isCollapsed: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(section.title ?? "").lineLimit(1)
            if isCollapsed {
                let summary = GroupSummary(section.servers)
                Circle().fill(summary.color).frame(width: 6, height: 6)
                Text(summary.short).fontWeight(.regular).monospacedDigit().lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ServerRow: View {
    let server: Server

    var body: some View {
        HStack(spacing: 8) {
            DevicePictureView(server: server, size: 30)
                .overlay(alignment: .bottomTrailing) { StatusDot(status: server.status).offset(x: 1, y: -2) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(server.name).lineLimit(1)
                    if server.muted {
                        Image(systemName: "bell.slash").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Group {
                    if server.isOnline {
                        LiveView { _ in
                            Text(server.current.map { "CPU \(Format.percent($0.cpuTotal)) · Mem \(Format.percent(server.memoryFraction ?? 0))" } ?? "Online")
                        }
                    } else if server.status == .down, let since = server.offlineSince {
                        LiveView { _ in Text("Down for \(Format.duration(Date().timeIntervalSince(since)))") }
                    } else if server.status == .unanswered {
                        Text("On, but not answering")
                    } else if server.status == .away {
                        Text(server.isAsleep ? "Asleep" : "Away")
                    } else {
                        Text(server.isThisMac ? "This Mac" : "Connecting…")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
    }
}

struct PendingHostRow: View {
    let link: PeerLink

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: .reconnecting)
            VStack(alignment: .leading, spacing: 1) {
                Text(link.key.description).lineLimit(1)
                Group {
                    if case .failed(let reason) = link.state {
                        Text(reason)
                    } else {
                        Text("Connecting…")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Shows whether this Mac is being shared.
struct ThisMacFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .lineLimit(1)
            Spacer()
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var text: String {
        switch model.agent.serverState {
        case .stopped: return BackgroundService.isInstalled ? "Shared by the background service" : "Not sharing this Mac"
        case .starting: return "Starting…"
        case .ready:
            let n = model.agent.monitorCount
            return "Sharing · \(n) monitor\(n == 1 ? "" : "s")"
        case .failed(let error): return "Sharing failed: \(error)"
        }
    }

    private var icon: String {
        switch model.agent.serverState {
        case .ready: "dot.radiowaves.left.and.right"
        case .failed: "exclamationmark.triangle"
        case .stopped where BackgroundService.isInstalled: "dot.radiowaves.left.and.right"
        default: "antenna.radiowaves.left.and.right.slash"
        }
    }

    private var color: Color {
        switch model.agent.serverState {
        case .ready: .green
        case .failed: .orange
        default: .secondary
        }
    }
}

struct AddHostSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Server").font(.headline)
            Text("Macs on the same network appear automatically. Add one by address if it's on another subnet or reachable over a VPN such as Tailscale, or if it runs Linux or Windows.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Hostname or IP, e.g. mini-2.local or 10.0.0.12:\(Transport.defaultPort)", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func add() {
        if let message = model.monitor.addManualHost(text) {
            error = message
        } else {
            dismiss()
        }
    }
}

/// Reports whether any part of the window can be seen.
private struct WindowVisibility: NSViewRepresentable {
    @Binding var isOnScreen: Bool

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onChange = { isOnScreen = $0 }
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

        var onChange: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(changed),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }

        @objc private func changed() {
            onChange?(window?.occlusionState.contains(.visible) ?? false)
        }
    }
}
