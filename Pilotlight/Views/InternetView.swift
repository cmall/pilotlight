import Charts
import SwiftUI

/// Internet uptime, latency and speed, as seen from one of the Macs.
struct InternetView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedID: String?

    private var candidates: [Server] {
        model.monitor.sortedServers.filter { $0.internet != nil }
    }

    /// This Mac's view on a Mac; on a phone, the Mac that also has speed tests.
    private func preferred(_ servers: [Server]) -> Server? {
        servers.first(where: \.isThisMac) ?? servers.first { $0.internet?.speedTests.isEmpty == false } ?? servers.first
    }

    var body: some View {
        let servers = candidates
        let server = servers.first { $0.id == selectedID } ?? preferred(servers)
        Group {
            if let server, let health = server.internet {
                LiveView(every: 30) { now in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            InternetSummary(health: health, now: now, stale: !server.isOnline)
                            latencyCard(health, now: now)
                            speedCard(health, server: server, servers: servers)
                            if servers.count > 1 { comparisonCard(servers, now: now) }
                            outagesCard(health)
                        }
                        .padding(20)
                        .frame(maxWidth: 1200, alignment: .leading)
                    }
                }
            } else {
                ContentUnavailableView("No Internet Data Yet", systemImage: "globe",
                                       description: Text("Macs running Pilotlight check the internet connection every 30 seconds."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pageBackground()
        .navigationTitle("Internet")
        .toolbar {
            if servers.count > 1 {
                ToolbarItem {
                    Picker("As seen from", selection: Binding(get: { server?.id ?? "" }, set: { selectedID = $0 })) {
                        ForEach(servers) { Text($0.name).tag($0.id) }
                    }
                    .help("Which Mac's view of the connection to show")
                    #if os(iOS)
                    .fixedSize()
                    #endif
                }
            }
        }
    }

    // MARK: Latency

    private func latencyCard(_ health: InternetHealth, now: Date) -> some View {
        let domain = now.addingTimeInterval(-86_400)...now
        let points = health.latency.filter { $0.t >= domain.lowerBound }
        let outages = health.outages.filter { ($0.end ?? now) >= domain.lowerBound }
        return ChartCard(title: "Latency, last 24 hours") {
            Chart {
                ForEach(outages) { o in
                    RectangleMark(xStart: .value("Start", max(o.start, domain.lowerBound)), xEnd: .value("End", o.end ?? now))
                        .foregroundStyle(.red.opacity(0.18))
                }
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    if let ms = p.ms {
                        LineMark(x: .value("Time", p.t), y: .value("ms", ms))
                            .foregroundStyle(ChartPalette.cpuUser)
                            .interpolationMethod(.monotone)
                    }
                }
            }
            .chartXScale(domain: domain)
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v)) ms") } }
                }
            }
            .overlay {
                if points.isEmpty { Text("Collecting…").foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Speed

    @ViewBuilder
    private func speedCard(_ health: InternetHealth, server: Server, servers: [Server]) -> some View {
        let tests = health.speedTests.filter { $0.t > Date().addingTimeInterval(-30 * 86_400) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Speed, last 30 days").font(.headline)
                Spacer()
                Text(speedStatus(health, server: server, servers: servers)).font(.caption).foregroundStyle(.secondary)
                #if os(macOS)
                if server.isThisMac {
                    Button(health.speedTestRunning ? "Testing…" : "Test Now") {
                        model.agent.internet.runSpeedTest(scheduled: false)
                    }
                    .disabled(health.speedTestRunning || health.isUp != true)
                }
                #endif
            }
            if tests.isEmpty {
                Text("No speed tests yet.").font(.callout).foregroundStyle(.secondary).frame(height: 60)
            } else {
                Chart {
                    ForEach(tests) { t in
                        LineMark(x: .value("Time", t.t), y: .value("Mbps", t.download / 1e6), series: .value("Dir", "Download"))
                            .foregroundStyle(by: .value("Direction", "Download"))
                        PointMark(x: .value("Time", t.t), y: .value("Mbps", t.download / 1e6))
                            .foregroundStyle(by: .value("Direction", "Download")).symbolSize(20)
                        LineMark(x: .value("Time", t.t), y: .value("Mbps", t.upload / 1e6), series: .value("Dir", "Upload"))
                            .foregroundStyle(by: .value("Direction", "Upload"))
                        PointMark(x: .value("Time", t.t), y: .value("Mbps", t.upload / 1e6))
                            .foregroundStyle(by: .value("Direction", "Upload")).symbolSize(20)
                    }
                }
                .chartForegroundStyleScale(["Download": ChartPalette.netIn, "Upload": ChartPalette.netOut])
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v)) Mbps") } }
                    }
                }
                .chartLegend(position: .top, alignment: .leading)
                .frame(height: 170)
            }
        }
        .padding(14)
        .card()
    }

    private func speedStatus(_ health: InternetHealth, server: Server, servers: [Server]) -> String {
        if health.speedTestRunning { return "Running a speed test…" }
        if !health.speedTestsEnabled { return "Speed tests are off on \(server.name)" }
        if let next = health.nextSpeedTest {
            return "Next test \(next.formatted(date: .omitted, time: .shortened))"
        }
        return ""
    }

    // MARK: Every machine

    private func comparisonCard(_ servers: [Server], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Every Machine").font(.headline)
            ForEach(servers) { server in
                let test = server.internet?.speedTests.last
                HStack(spacing: 12) {
                    DevicePictureView(server: server, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name).font(.callout.weight(.semibold)).lineLimit(1)
                        HStack(spacing: 4) {
                            if let link = server.link { Image(systemName: link.symbol) }
                            Text([server.link?.label, server.internet?.isUp == false ? "Internet down" : server.internet?.latencyMs.map { "\(Int($0.rounded())) ms" }]
                                .compactMap { $0 }.joined(separator: " · "))
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        if server.internet?.speedTestRunning == true {
                            Text("Testing…").font(.callout)
                        } else if let test {
                            Text("↓ \(InternetSummary.short(test.download))  ↑ \(InternetSummary.short(test.upload)) Mbps")
                                .font(.callout.weight(.semibold)).monospacedDigit()
                            Text(test.t.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Not tested yet").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .opacity(server.isOnline ? 1 : 0.55)
                .contentShape(Rectangle())
                .onTapGesture { selectedID = server.id }
                if server.id != servers.last?.id { Divider() }
            }
        }
        .padding(14)
        .card()
    }

    // MARK: Outages

    private func outagesCard(_ health: InternetHealth) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Outages").font(.headline)
            if health.outages.isEmpty {
                Text("No outages recorded.").font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(health.outages.reversed().prefix(20)) { o in
                        GridRow {
                            Image(systemName: o.end == nil ? "wifi.exclamationmark" : "checkmark.circle")
                                .foregroundStyle(o.end == nil ? .red : .secondary)
                            Text(o.start.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                            Text(o.end == nil ? "Ongoing · \(Format.duration(o.duration))" : Format.duration(o.duration))
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }
}

struct InternetSummary: View {
    let health: InternetHealth
    let now: Date
    var stale = false

    var body: some View {
        let last = health.speedTests.last
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            StatTile(title: "Internet", value: statusText,
                     detail: "since \(health.since.formatted(date: .omitted, time: .shortened))",
                     tint: health.isUp == false ? .red : nil, stale: stale)
            StatTile(title: "Latency", value: health.latencyMs.map { "\(Int($0.rounded())) ms" } ?? "—",
                     detail: "to Cloudflare, Google, Quad9", stale: stale)
            StatTile(title: "Download", value: last.map { Self.mbps($0.download) } ?? "—",
                     detail: last.map { "Tested \($0.t.formatted(.relative(presentation: .named)))" } ?? "Not tested yet", stale: stale)
            StatTile(title: "Upload", value: last.map { Self.mbps($0.upload) } ?? "—",
                     detail: last?.responsiveness.map { "Responsiveness \(Int($0)) RPM" }, stale: stale)
            StatTile(title: "Uptime, 24 hours", value: Self.uptime(health.outages, window: 86_400, now: now),
                     detail: "7 days: " + Self.uptime(health.outages, window: 7 * 86_400, now: now), stale: stale)
        }
    }

    private var statusText: String {
        switch health.isUp {
        case true?: "Up"
        case false?: health.hasLocalNetwork ? "Down" : "Mac offline"
        case nil: "Checking…"
        }
    }

    static func short(_ bitsPerSecond: Double) -> String {
        let m = bitsPerSecond / 1e6
        return m >= 10 ? "\(Int(m.rounded()))" : String(format: "%.1f", m)
    }

    static func mbps(_ bitsPerSecond: Double) -> String {
        let m = bitsPerSecond / 1e6
        return m >= 100 ? "\(Int(m.rounded())) Mbps" : String(format: "%.1f Mbps", m)
    }

    static func uptime(_ outages: [InternetOutage], window: TimeInterval, now: Date) -> String {
        let start = now.addingTimeInterval(-window)
        let down = outages.reduce(0.0) { total, o in
            let s = max(o.start, start), e = min(o.end ?? now, now)
            return total + max(0, e.timeIntervalSince(s))
        }
        let pct = max(0, 1 - down / window) * 100
        return pct >= 99.995 ? "100%" : String(format: "%.2f%%", pct)
    }
}
