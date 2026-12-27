import SwiftUI

enum TimeRange: String, CaseIterable, Identifiable {
    case m15 = "15m", h1 = "1h", h6 = "6h", h24 = "24h"
    var id: String { rawValue }
    var seconds: TimeInterval {
        switch self {
        case .m15: 900
        case .h1: 3_600
        case .h6: 21_600
        case .h24: 86_400
        }
    }
}

struct ServerDetailView: View {
    @Environment(AppModel.self) private var model
    let server: Server
    @AppStorage("detailRange") private var range: TimeRange = .h1
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var prompt: MachinePrompt?

    private var isCompact: Bool { sizeClass == .compact }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let issue = statusBanner { issue }
                statTiles
                charts
                insights
                downtimeHistory
                restartHistory
                serverAlerts
            }
            .padding(20)
            .frame(maxWidth: 1200, alignment: .leading)
        }
        .pageBackground()
        .machinePrompt($prompt)
        .navigationTitle(server.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Menu("Machine", systemImage: "ellipsis") { MachineMenu(server: server, prompt: $prompt) } }
        #else
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                Picker("Range", selection: $range) {
                    ForEach(TimeRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Chart time range")
            }
            ToolbarItem {
                Menu("Machine", systemImage: "ellipsis") { MachineMenu(server: server, prompt: $prompt) }
                    .help("Rename this machine or change its group")
            }
            ToolbarItem {
                Button {
                    model.monitor.setMuted(server, !server.muted)
                } label: {
                    Label(server.muted ? "Unmute Alerts" : "Mute Alerts",
                          systemImage: server.muted ? "bell.slash" : "bell")
                }
                .help(server.muted ? "Alerts for this server are muted" : "Mute alerts for this server")
            }
        }
        #endif
    }

    private var subtitle: String {
        switch server.status {
        case .online: "Online"
        case .stressed: "Under heavy load"
        case .reconnecting: "Connecting…"
        case .away: server.isAsleep ? "Asleep" : "Away"
        case .down: "Down"
        case .unanswered: "On, but Pilotlight isn't answering"
        }
    }

    // MARK: Header

    private var header: some View {
        let layout = isCompact ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 22))
        return layout {
            // The pictures have room around them; trim it on a phone.
            DevicePictureView(server: server, size: isCompact ? 168 : 132).padding(.vertical, isCompact ? -26 : 0)
            VStack(alignment: isCompact ? .center : .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(server.name).font(.title.weight(.bold)).foregroundStyle(Color.primary)
                    if server.isThisMac { Text("This Mac").font(.callout).foregroundStyle(.secondary) }
                }
                if let info = server.info {
                    Text([info.hardwareName, "\(info.cpuCount) cores", Format.ram(info.memoryTotal)]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    Text([info.isMac ? (isCompact ? "" : info.model) : info.modelDetail, info.osVersion, server.isRenamed ? server.ownName : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                }
                let pills = isCompact ? AnyLayout(VStackLayout(spacing: 7)) : AnyLayout(HStackLayout(spacing: 16))
                pills {
                    Fact(text: subtitle, symbol: "circle.fill", color: StatusDot(status: server.status).color)
                    HStack(spacing: 16) {
                        AddressLabel(name: "Local IP" + (server.link.map { " (\($0.detail))" } ?? ""), address: server.localAddress,
                                     prefix: server.link?.label, symbol: server.link?.symbol ?? "network", color: .blue)
                        AddressLabel(name: "Tailscale IP", address: server.tailscaleAddress,
                                     symbol: "point.3.connected.trianglepath.dotted", color: server.tailscale?.color ?? .green)
                    }
                }
                .padding(.top, 2)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if !isCompact { Spacer(minLength: 0) }
            HStack(spacing: isCompact ? 0 : 26) {
                rings.frame(maxWidth: isCompact ? .infinity : nil)
            }
            .padding(.top, isCompact ? 14 : 0)
            .opacity(server.isOnline ? 1 : 0.45)
        }
        .padding(isCompact ? 0 : 20)
        .frame(maxWidth: .infinity)
        .modifier(CardUnless(isCompact))
    }

    @ViewBuilder
    private var rings: some View {
        let s = server.latest
        RingGauge(title: "CPU", fraction: s?.cpuTotal, color: ChartPalette.cpuUser,
                  detail: s.map { String(format: "Load %.2f", $0.load1) })
        RingGauge(title: "Memory", fraction: server.memoryFraction, color: ChartPalette.memApp,
                  detail: s.map { Format.gigabytes($0.memUsed) })
        if let free = s?.diskFree, let total = server.info?.diskTotal, total > 0 {
            RingGauge(title: "Disk", fraction: 1 - min(1, Double(free) / Double(total)), color: ChartPalette.disk,
                      detail: "\(Format.bytes(free)) free")
        }
    }

    private var statusBanner: AnyView? {
        guard !server.isOnline else { return nil }
        let since = server.offlineSince.map { " for \(Format.duration(Date().timeIntervalSince($0)))" } ?? ""
        let away = server.status == .away
        let on = server.status == .unanswered
        let title = on ? "On, but Pilotlight isn't answering" + since : away ? (server.isAsleep ? "Asleep" : "Away") + since : server.status == .down ? "Unreachable\(since)" : "Connecting…"
        let detail = on ? "The machine answers a ping, so it's running and its network works. Open Pilotlight there, or restart it."
            : server.status == .down && server.reach == .silent ? "It doesn't answer a ping either, so it's off or its network is down. Pilotlight works out which when it's back."
            : away ? "Laptops don't raise an alert when they sleep or leave the network." : server.lastError ?? "Waiting for the first response."
        return AnyView(
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: server.status == .down ? "exclamationmark.octagon.fill" : on ? "exclamationmark.triangle.fill" : away ? "moon.zzz.fill" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(server.status == .down ? .red : on ? .orange : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                    if let seen = server.lastSeen {
                        Text("Last data \(Format.time(seen)). Charts show history up to then.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Retry Now") { model.monitor.retryAll() }
            }
            .padding(12)
            .card(cornerRadius: 14, tint: server.status == .down ? .red : nil)
        )
    }

    // MARK: Tiles

    private var statTiles: some View {
        let s = server.latest
        let online = server.isOnline
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            StatTile(title: "Network", value: s.map { "↓ " + Format.rate($0.netIn) } ?? "—",
                     detail: s.map { "↑ " + Format.rate($0.netOut) + (server.link?.speedMbps.map { $0 >= 1_000 ? String(format: " · %g Gbps", ($0 / 100).rounded() / 10) : " · \(Int($0)) Mbps" } ?? "") }, stale: !online)
            if let internet = server.internet {
                let test = internet.speedTests.last
                StatTile(title: "Internet Speed",
                         value: internet.speedTestRunning ? "Testing…" : test.map { "↓ \(InternetSummary.short($0.download)) Mbps" } ?? "—",
                         detail: test.map { "↑ \(InternetSummary.short($0.upload)) Mbps · \($0.t.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))" }
                             ?? "Not tested yet", stale: !online)
            }
            StatTile(title: "Memory Pressure", value: s.map { Format.pressure($0.pressure) } ?? "—",
                     detail: s.map { $0.swapUsed > 0 ? "Swap \(Format.bytes($0.swapUsed))" : "No swap in use" },
                     tint: s.map { $0.pressure >= 4 ? .red : $0.pressure >= 2 ? .orange : nil } ?? nil, stale: !online)
            StatTile(title: "Uptime",
                     value: server.info.map { online ? Format.duration(Date().timeIntervalSince($0.bootTime)) : "—" } ?? "—",
                     detail: server.info.map { "Booted \(Format.time($0.bootTime))" }, stale: !online)
            if let t = server.tailscale {
                StatTile(title: "Tailscale", value: t.label, detail: t.note ?? t.address,
                         tint: t.color == .orange ? .orange : nil, stale: !online)
                    .textSelection(.enabled)
                    .help([t.dnsName, t.address, t.version.map { "Version \($0)" }].compactMap { $0 }.joined(separator: "\n"))
            } else if online {
                StatTile(title: "Tailscale", value: "—", detail: "Needs Pilotlight 1.3 there")
            }
            if let thermal = s?.thermal, thermal > 0 {
                StatTile(title: "Thermal", value: Format.thermal(thermal), detail: "Throttling likely",
                         tint: thermal >= 2 ? .red : .orange, stale: !online)
            }
        }
    }

    // MARK: Charts

    private var charts: some View {
        let version = server.historyVersion
        return LiveView(every: range == .m15 ? 5 : range == .h1 ? 10 : 60) { now in
            let _ = version
            let domain = now.addingTimeInterval(-range.seconds)...now
            let points = server.history.plot(range: range.seconds, now: now, maxPoints: 150)
            let total = Double(server.info?.memoryTotal ?? 0)
            VStack(spacing: 14) {
                #if os(iOS)
                Picker("Range", selection: $range) {
                    ForEach(TimeRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                #endif
                chart("CPU", points, domain, [
                    ChartSeries(name: "User", color: ChartPalette.cpuUser) { $0.cpuUser },
                    ChartSeries(name: "System", color: ChartPalette.cpuSystem) { $0.cpuSystem },
                ], stacked: true, ceiling: 1, format: Format.percent)
                chart("Memory", points, domain, memorySeries, stacked: true, ceiling: total > 0 ? total : nil,
                      format: { Format.gigabytes(UInt64(max(0, $0))) })
                chart("Network", points, domain, [
                    ChartSeries(name: "In", color: ChartPalette.netIn) { $0.netIn },
                    ChartSeries(name: "Out", color: ChartPalette.netOut) { $0.netOut },
                ], format: Format.rate)
            }
        }
    }

    /// Only macOS divides memory this way.
    private var memorySeries: [ChartSeries] {
        if server.info?.isMac == false { return [ChartSeries(name: "In use", color: ChartPalette.memApp) { Double($0.memApp) }] }
        return [
            ChartSeries(name: "App", color: ChartPalette.memApp) { Double($0.memApp) },
            ChartSeries(name: "Wired", color: ChartPalette.memWired) { Double($0.memWired) },
            ChartSeries(name: "Compressed", color: ChartPalette.memCompressed) { Double($0.memCompressed) },
        ]
    }

    private func chart(_ title: String, _ points: [PlotPoint], _ domain: ClosedRange<Date>, _ series: [ChartSeries],
                       stacked: Bool = false, ceiling: Double? = nil, format: @escaping (Double) -> String) -> some View {
        HistoryChart(title: title, points: points, domain: domain, series: series, stacked: stacked, ceiling: ceiling, format: format)
            .overlay {
                if points.isEmpty {
                    Text(server.isOnline ? "Collecting data…" : "No data for this period").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .card()
    }

    // MARK: Processes & containers

    @ViewBuilder
    private var insights: some View {
        if let processes = server.processes, processes.processCount > 0 {
            TopProcessesCard(snapshot: processes, cpuCount: server.info?.cpuCount ?? 1,
                             memoryTotal: server.info?.memoryTotal ?? 0, stale: !server.isOnline)
        }
        if let docker = server.docker, docker.engine != nil || !docker.containers.isEmpty || runsDocker {
            ContainersCard(snapshot: docker, stale: !server.isOnline)
        }
    }

    /// An engine is running that Pilotlight can't read: say so instead of hiding the card.
    private var runsDocker: Bool {
        server.processes?.groups.contains { ["OrbStack", "Docker", "Docker Desktop", "Rancher Desktop"].contains($0.name) } ?? false
    }

    // MARK: History

    /// Only what this device saw for itself, so a phone usually has none.
    @ViewBuilder
    private var downtimeHistory: some View {
        if !server.downtimes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Downtime").font(.headline)
                ForEach(server.downtimes.reversed()) { downtime in
                    DowntimeRow(downtime: downtime)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    private var restartHistory: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Restarts").font(.headline)
            if server.events.isEmpty {
                Text("No restarts recorded since Pilotlight was installed there.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(server.events.reversed()) { event in
                    RestartRow(event: event)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    private var serverAlerts: some View {
        let alerts = model.alertLog.filter { $0.serverID == server.id }.prefix(20)
        if !alerts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent Alerts").font(.headline)
                ForEach(alerts) { alert in
                    AlertRow(alert: alert)
                    Divider()
                }
            }
        }
    }
}

struct StatTile: View {
    let title: String
    let value: String
    var detail: String?
    var tint: Color?
    var stale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(tint ?? .primary)
            // Always there, so tiles in a row are the same height.
            Text(detail ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .card(cornerRadius: 14)
        .opacity(stale ? 0.55 : 1)
    }
}

struct ChartCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content.frame(height: 170)
        }
        .padding(14)
        .card()
    }
}

struct DowntimeRow: View {
    let downtime: Downtime

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(downtime.title).font(.callout.weight(.medium))
                    Spacer()
                    Text(Format.duration(downtime.duration)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Text("\(Format.time(downtime.start)) – \(downtime.end.map(Format.time) ?? "now")")
                    .font(.caption).foregroundStyle(.secondary)
                if !downtime.detail.isEmpty {
                    Text(downtime.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var icon: String {
        switch downtime.cause {
        case .ongoing: "exclamationmark.octagon.fill"
        case .shutDown: "power.circle"
        case .crashed: "bolt.trianglebadge.exclamationmark.fill"
        case .restarted: "arrow.clockwise.circle"
        case .network: "network.slash"
        case .appStopped: "app.badge"
        case .asleep: "moon.zzz"
        case .stayedOn: "questionmark.circle"
        }
    }

    private var color: Color {
        switch downtime.cause {
        case .ongoing, .crashed: .red
        case .network, .appStopped: .orange
        case .shutDown, .restarted, .asleep, .stayedOn: .secondary
        }
    }
}

struct RestartRow: View {
    let event: HostEvent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.callout.weight(.medium))
                    Spacer()
                    Text(Format.time(event.date)).font(.caption).foregroundStyle(.secondary)
                }
                if let down = event.downSince {
                    Text("Last seen alive \(Format.time(down)) · back up \(Format.time(event.date)) (\(Format.duration(event.date.timeIntervalSince(down))) later)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(event.detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private var title: String {
        switch event.kind {
        case .cleanRestart: "Normal restart"
        case .unexpectedRestart: "Unexpected restart"
        case .restartUnknown: "Restart (cause unknown)"
        }
    }

    private var icon: String {
        switch event.kind {
        case .cleanRestart: "arrow.clockwise.circle"
        case .unexpectedRestart: "exclamationmark.triangle.fill"
        case .restartUnknown: "questionmark.circle"
        }
    }

    private var color: Color {
        switch event.kind {
        case .cleanRestart: .secondary
        case .unexpectedRestart: .red
        case .restartUnknown: .orange
        }
    }
}

/// On a phone the header sits on the page itself; elsewhere it's a card.
private struct CardUnless: ViewModifier {
    let plain: Bool
    init(_ plain: Bool) { self.plain = plain }
    func body(content: Content) -> some View {
        if plain { content } else { content.card() }
    }
}

/// An address you can copy with a click.
private struct AddressLabel: View {
    let name: String
    let address: String?
    var prefix: String?
    let symbol: String
    let color: Color
    @State private var copied = false

    var body: some View {
        if let address {
            Button {
                #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(address, forType: .string)
                #else
                UIPasteboard.general.string = address
                #endif
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Fact(text: copied ? "Copied" : [prefix, address].compactMap { $0 }.joined(separator: " · "), symbol: copied ? "checkmark" : symbol, color: color).monospacedDigit()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .help("\(name): \(address). Click to copy.")
            .accessibilityLabel("\(name) \(address), copy")
        }
    }
}
