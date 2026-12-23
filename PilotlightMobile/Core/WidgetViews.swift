import SwiftUI
import WidgetKit

// The widgets' content. It lives with the shared code so the app's debug
// gallery can show the same views.

nonisolated enum WidgetColor {
    static let cpu = ChartPalette.cpuUser
    static let memory = ChartPalette.memApp
    static let network = ChartPalette.netIn
}

/// A tiny line chart; gaps in the data stay gaps.
struct TrendLine: View {
    let values: [Double?]
    var maximum: Double?
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let top = max(maximum ?? values.compactMap { $0 }.max() ?? 1, .leastNonzeroMagnitude)
            let step = geo.size.width / CGFloat(max(values.count - 1, 1))
            let runs = Self.runs(values).map { run in
                run.map { CGPoint(x: CGFloat($0.0) * step, y: geo.size.height * (1 - CGFloat(min(1, $0.1 / top)))) }
            }
            ForEach(Array(runs.enumerated()), id: \.offset) { _, points in
                Path { p in
                    p.addLines(points)
                    p.addLine(to: CGPoint(x: points.last!.x, y: geo.size.height))
                    p.addLine(to: CGPoint(x: points[0].x, y: geo.size.height))
                    p.closeSubpath()
                }
                .fill(color.opacity(0.14))
                Path { $0.addLines(points) }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }

    static func runs(_ values: [Double?]) -> [[(Int, Double)]] {
        var runs: [[(Int, Double)]] = [], current: [(Int, Double)] = []
        for (i, value) in values.enumerated() {
            if let value { current.append((i, value)) } else if !current.isEmpty { runs.append(current); current = [] }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }
}

struct Meter: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(color.opacity(0.2))
            Capsule().fill(value > 0.9 ? .red : color).frame(width: max(4, geo.size.width * min(1, value)))
        }
        .frame(height: 5)
    }
}

/// Says how old the data is, or why it is.
struct Freshness: View {
    let fleet: FleetSnapshot

    var body: some View {
        HStack(spacing: 3) {
            if !fleet.isReachable { Image(systemName: "wifi.slash") }
            Text(fleet.date, style: .time)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityLabel(fleet.isReachable ? "Updated \(Format.time(fleet.date))" : "Can't reach your Macs. Last updated \(Format.time(fleet.date))")
    }
}

struct WidgetDot: View {
    let server: ServerSnapshot
    let isReachable: Bool

    var body: some View {
        let down = isReachable && server.isDown
        Image(systemName: down ? "exclamationmark.circle.fill" : isReachable && server.isAway ? "moon.fill" : "circle.fill")
            .font(.system(size: down ? 11 : server.isAway ? 9 : 7))
            .foregroundStyle(!isReachable ? .gray : server.isOnline ? .green : down ? .red : .gray)
            .frame(width: 11)
            .accessibilityLabel(!isReachable ? "Unknown" : server.isOnline ? "Online" : down ? "Down" : "Away")
    }
}

struct WidgetMessage: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title2).foregroundStyle(.secondary)
            Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - All servers

struct ServersWidgetView: View {
    let fleet: FleetSnapshot?
    let family: WidgetFamily

    var body: some View {
        if let fleet, !fleet.servers.isEmpty {
            switch family {
            case .accessoryInline: Label(headline(fleet), systemImage: fleet.down.isEmpty ? "flame" : "exclamationmark.triangle.fill")
            case .accessoryCircular: circular(fleet)
            case .accessoryRectangular: rectangular(fleet)
            case .systemSmall: small(fleet)
            default: rows(fleet, tall: family != .systemMedium)
            }
        } else {
            WidgetMessage(icon: "flame", text: "Open Pilotlight to connect")
        }
    }

    private func headline(_ fleet: FleetSnapshot) -> String {
        if !fleet.isReachable { return "Can't reach your servers" }
        if let down = fleet.down.first {
            return fleet.down.count == 1 ? "\(down.name) is down" : "\(fleet.down.count) are down"
        }
        let away = fleet.servers.filter(\.isAway).count
        if away > 0 { return "\(fleet.servers.count - away) up, \(away) away" }
        return fleet.servers.count == 1 ? "\(fleet.servers[0].name) is up" : "All \(fleet.servers.count) up"
    }

    private func header(_ fleet: FleetSnapshot) -> some View {
        HStack(spacing: 5) {
            Image(systemName: fleet.down.isEmpty ? "flame.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(fleet.down.isEmpty ? .blue : .red)
            Text(headline(fleet)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .font(.caption.weight(.semibold))
    }

    private func circular(_ fleet: FleetSnapshot) -> some View {
        let up = fleet.servers.filter(\.isOnline).count
        return Gauge(value: fleet.isReachable ? Double(up) : 0, in: 0...Double(fleet.servers.count)) {
            Image(systemName: "flame.fill")
        } currentValueLabel: {
            Text(fleet.isReachable ? "\(up)/\(fleet.servers.count)" : "—")
        }
        .gaugeStyle(.accessoryCircular)
        .accessibilityLabel(headline(fleet))
    }

    private func rectangular(_ fleet: FleetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(headline(fleet), systemImage: fleet.down.isEmpty ? "flame.fill" : "exclamationmark.triangle.fill")
                .font(.headline).lineLimit(1)
            ForEach(fleet.servers.sorted { ($0.isOnline ? 1 : 0, $1.cpu) < ($1.isOnline ? 1 : 0, $0.cpu) }.prefix(2)) { s in
                Text(s.isOnline ? "\(s.name) \(Format.percent(s.cpu)) · \(Format.percent(s.memory))" : "\(s.name) \(s.isAway ? "away" : "down")")
                    .font(.caption).monospacedDigit().lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func small(_ fleet: FleetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            header(fleet)
            ForEach(fleet.servers.prefix(4)) { s in
                HStack(spacing: 5) {
                    WidgetDot(server: s, isReachable: fleet.isReachable)
                    Text(s.name).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(s.isOnline ? Format.percent(s.cpu) : s.isAway ? "Away" : "Down").foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.footnote)
            }
            Spacer(minLength: 0)
            HStack { Text("CPU").font(.caption2).foregroundStyle(.tertiary); Spacer(); Freshness(fleet: fleet) }
        }
        .opacity(fleet.isReachable ? 1 : 0.7)
    }

    private func rows(_ fleet: FleetSnapshot, tall: Bool) -> some View {
        VStack(alignment: .leading, spacing: tall ? 12 : 8) {
            HStack { header(fleet); Freshness(fleet: fleet) }
            ForEach(fleet.servers.prefix(tall ? 4 : 3)) { s in
                Link(destination: URL(string: "pilotlight://server/\(s.id)")!) {
                    HStack(spacing: 8) {
                        WidgetDot(server: s, isReachable: fleet.isReachable)
                        Text(s.name).font(.footnote.weight(.medium)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if s.isOnline {
                            metric("CPU", s.cpu, WidgetColor.cpu, trend: tall ? s.trend?.cpu : nil, maximum: 1)
                            metric("Mem", s.memory, WidgetColor.memory, trend: tall ? s.trend?.memory : nil, maximum: Double(s.memoryTotal))
                        } else {
                            let word = s.isAway ? "Away" : "Down"
                            Text(s.offlineSince.map { "\(word) since \(Format.time($0))" } ?? word)
                                .font(.caption).foregroundStyle(s.isAway ? Color.secondary : .red)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            if tall { footer(fleet) }
        }
        .opacity(fleet.isReachable ? 1 : 0.7)
    }

    private func metric(_ title: String, _ value: Double, _ color: Color, trend: [Double?]?, maximum: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(Format.percent(value)).monospacedDigit()
            }
            .font(.caption2)
            if let trend { TrendLine(values: trend, maximum: maximum, color: color).frame(height: 24) } else { Meter(value: value, color: color) }
        }
        .frame(width: 84)
    }

    private func footer(_ fleet: FleetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider()
            if fleet.hasMedia {
                Label(MediaWidgetView.summary(fleet), systemImage: "play.tv").lineLimit(1)
            }
            if let internet = fleet.internet {
                Label(InternetWidgetView.summary(internet), systemImage: "globe").lineLimit(1)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

// MARK: - One server

struct ServerWidgetView: View {
    let fleet: FleetSnapshot?
    let server: ServerSnapshot?
    let family: WidgetFamily

    var body: some View {
        if let fleet, let server {
            switch family {
            case .accessoryCircular:
                Gauge(value: server.isOnline ? server.cpu : 0) { Text(server.name.prefix(4)) } currentValueLabel: {
                    Text(server.isOnline ? Format.percent(server.cpu) : "!")
                }
                .gaugeStyle(.accessoryCircular)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name).font(.headline).lineLimit(1)
                    if server.isOnline {
                        Text("CPU \(Format.percent(server.cpu)) · Mem \(Format.percent(server.memory))").font(.caption).monospacedDigit()
                        TrendLine(values: server.trend?.cpu ?? [], maximum: 1, color: .primary)
                    } else {
                        Text(!fleet.isReachable ? "Can't reach it" : server.isAway ? "Away" : "Down").font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default: system(fleet, server)
            }
        } else {
            WidgetMessage(icon: "server.rack", text: "Open Pilotlight to connect")
        }
    }

    private func system(_ fleet: FleetSnapshot, _ server: ServerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                WidgetDot(server: server, isReachable: fleet.isReachable)
                Text(server.name).font(.footnote.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                Freshness(fleet: fleet)
            }
            if fleet.isReachable && !server.isOnline {
                Spacer()
                Text(server.isAway ? "Away" : "Down").font(.title2.bold()).foregroundStyle(server.isAway ? Color.secondary : .red)
                Text(server.offlineSince.map { "since \(Format.time($0))" } ?? "").font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else {
                let layout = family == .systemSmall ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    graph("CPU", Format.percent(server.cpu), server.trend?.cpu, 1, WidgetColor.cpu)
                    graph("Memory", Format.percent(server.memory), server.trend?.memory, Double(server.memoryTotal), WidgetColor.memory)
                    if family != .systemSmall {
                        graph("Network", Format.rate(server.network), server.trend?.network, nil, WidgetColor.network)
                    }
                }
                if family != .systemSmall { Text(details(server)).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .opacity(fleet.isReachable ? 1 : 0.7)
    }

    private func graph(_ title: String, _ value: String, _ trend: [Double?]?, _ maximum: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                if family == .systemSmall { Spacer() }
                if family == .systemSmall { Text(value).font(.footnote.weight(.semibold)).monospacedDigit() }
            }
            if family != .systemSmall { Text(value).font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7) }
            TrendLine(values: trend ?? [], maximum: maximum, color: color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ server: ServerSnapshot) -> String {
        var parts: [String] = []
        if let boot = server.bootTime { parts.append("Up \(Format.duration(server.updated.timeIntervalSince(boot)))") }
        if let free = server.sample?.diskFree { parts.append("\(Format.bytes(free)) free") }
        if server.totalContainers > 0 { parts.append("\(server.runningContainers)/\(server.totalContainers) containers") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Media

struct MediaWidgetView: View {
    let fleet: FleetSnapshot?
    let family: WidgetFamily

    static func summary(_ fleet: FleetSnapshot) -> String {
        let playing = fleet.sessions.count
        let active = fleet.downloads.filter { $0.state == .downloading }
        var parts = [playing == 0 ? "Nothing playing" : "\(playing) playing"]
        if !active.isEmpty {
            parts.append("\(active.count) downloading at \(Format.rate(active.reduce(0) { $0 + $1.rate }))")
        } else if !fleet.downloads.isEmpty {
            parts.append("\(fleet.downloads.count) in queue")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if let fleet, fleet.hasMedia {
            if family == .accessoryRectangular {
                VStack(alignment: .leading, spacing: 1) {
                    Label("Media", systemImage: "play.tv").font(.headline)
                    Text(fleet.sessions.first.map { "\($0.user): \($0.title)" } ?? "Nothing playing").font(.caption).lineLimit(1)
                    Text(fleet.downloads.isEmpty ? "No downloads" : "\(fleet.downloads.count) in queue").font(.caption).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                system(fleet)
            }
        } else {
            WidgetMessage(icon: "play.tv", text: fleet == nil ? "Open Pilotlight to connect" : "No media apps found")
        }
    }

    private func system(_ fleet: FleetSnapshot) -> some View {
        let limit = family == .systemLarge ? 8 : family == .systemMedium ? 3 : 2
        let sessions = Array(fleet.sessions.prefix(limit))
        let downloads = Array(fleet.downloads.prefix(limit - sessions.count))
        let history = Array(fleet.history.prefix(max(0, limit - sessions.count - downloads.count)))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "play.tv.fill").foregroundStyle(.blue)
                Text(family == .systemSmall ? (fleet.sessions.isEmpty ? "Media" : "\(fleet.sessions.count) playing") : Self.summary(fleet)).lineLimit(1)
                Spacer(minLength: 2)
                Freshness(fleet: fleet)
            }
            .font(.caption.weight(.semibold))
            ForEach(sessions) { s in
                item(s.title, [s.user, s.subtitle].compactMap { $0 }.joined(separator: " · "), s.progress,
                     icon: s.state == "paused" ? "pause.fill" : "play.fill", color: .blue)
            }
            ForEach(downloads) { d in
                item(d.title, d.rate > 0 ? "\(Format.percent(d.progress)) · \(Format.rate(d.rate))" : "\(Format.percent(d.progress)) · \(d.state.rawValue.capitalized)",
                     d.progress, icon: "arrow.down", color: d.state == .failed || d.state == .warning ? .orange : .teal)
            }
            ForEach(history) { h in
                item(h.title, "\(h.user) · \(Format.time(h.viewedAt))", nil, icon: "clock", color: .gray)
            }
            if sessions.isEmpty && downloads.isEmpty && history.isEmpty {
                Text("Nothing playing or downloading").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .opacity(fleet.isReachable ? 1 : 0.7)
    }

    private func item(_ title: String, _ detail: String, _ progress: Double?, icon: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.caption2).foregroundStyle(color).frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.footnote.weight(.medium)).lineLimit(1)
                if family != .systemMedium || progress == nil {
                    Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                }
                if let progress { Capsule().fill(color.opacity(0.2)).frame(height: 3).overlay(alignment: .leading) {
                    GeometryReader { geo in Capsule().fill(color).frame(width: max(3, geo.size.width * min(1, progress))) }
                } }
            }
            if family == .systemMedium, progress != nil {
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1).monospacedDigit().frame(maxWidth: 110, alignment: .trailing)
            }
        }
    }
}

// MARK: - Internet

struct InternetWidgetView: View {
    let fleet: FleetSnapshot?
    let family: WidgetFamily

    static func summary(_ health: InternetHealth) -> String {
        var parts = [status(health)]
        if let ms = health.latencyMs, health.isUp == true { parts.append("\(Int(ms.rounded())) ms") }
        if let test = health.speedTests.last { parts.append("↓ \(mbps(test.download)) ↑ \(mbps(test.upload))") }
        return parts.joined(separator: " · ")
    }

    static func status(_ health: InternetHealth) -> String {
        switch health.isUp {
        case true?: "Internet up"
        case false?: "Internet down"
        case nil: "Checking"
        }
    }

    static func mbps(_ bits: Double) -> String { "\(Int((bits / 1e6).rounded()))" + (bits < 1e6 ? "" : " Mbps") }

    var body: some View {
        if let fleet, let health = fleet.internet {
            if family == .accessoryRectangular {
                VStack(alignment: .leading, spacing: 1) {
                    Label(Self.status(health), systemImage: health.isUp == false ? "wifi.exclamationmark" : "globe").font(.headline)
                    if let ms = health.latencyMs { Text("\(Int(ms.rounded())) ms").font(.caption) }
                    if let t = health.speedTests.last { Text("↓ \(Self.mbps(t.download)) ↑ \(Self.mbps(t.upload))").font(.caption).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(systemName: health.isUp == false ? "wifi.exclamationmark" : "globe").foregroundStyle(health.isUp == false ? .red : .blue)
                        Text(Self.status(health)).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                    }
                    .font(.caption.weight(.semibold))
                    Text(health.latencyMs.map { "\(Int($0.rounded())) ms" } ?? "—").font(.title2.weight(.semibold)).monospacedDigit()
                    TrendLine(values: health.latency.map(\.ms), color: .blue)
                    if let t = health.speedTests.last {
                        Text("↓ \(Self.mbps(t.download))").font(.caption2).monospacedDigit()
                        Text("↑ \(Self.mbps(t.upload))").font(.caption2).monospacedDigit()
                    }
                    HStack { Spacer(); Freshness(fleet: fleet) }
                }
                .opacity(fleet.isReachable ? 1 : 0.7)
            }
        } else {
            WidgetMessage(icon: "globe", text: fleet == nil ? "Open Pilotlight to connect" : "No internet data yet")
        }
    }
}
