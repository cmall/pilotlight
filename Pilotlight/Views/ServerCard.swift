import SwiftUI

struct ServerCard: View {
    let server: Server
    let now: Date

    var body: some View {
        let range: TimeInterval = 900
        let domain = now.addingTimeInterval(-range)...now
        let points = server.history.plot(range: range, now: now, maxPoints: 60)
        let s = server.latest

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                DevicePictureView(server: server, size: 66)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(server.name).font(.title3.weight(.semibold)).lineLimit(1)
                        if server.muted { Image(systemName: "bell.slash").font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(hardware).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 12) {
                        Fact(text: statusText, symbol: "circle.fill", color: StatusDot(status: server.status).color)
                        if server.isOnline, let link = server.link, link.kind != .other {
                            Fact(text: link.label, symbol: link.symbol, color: .blue)
                        }
                        if server.isOnline, let t = server.tailscale, t.state != .notInstalled {
                            Fact(text: "Tailscale", symbol: t.symbol, color: t.color)
                                .accessibilityLabel("Tailscale: \(t.label)")
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 14) {
                metric("CPU", s.map { Format.percent($0.cpuTotal) }) {
                    Sparkline(points: points, domain: domain, value: { $0.cpuTotal }, maxValue: 1, color: ChartPalette.cpuUser)
                }
                metric("Memory", server.memoryFraction.map(Format.percent)) {
                    Sparkline(points: points, domain: domain, value: { Double($0.memUsed) },
                              maxValue: Double(server.info?.memoryTotal ?? 0).nonZero, color: ChartPalette.memApp)
                }
                metric("Network", s.map { Format.rate($0.netIn + $0.netOut) }) {
                    Sparkline(points: points, domain: domain, value: { $0.netIn + $0.netOut }, color: ChartPalette.netIn)
                }
            }
            .opacity(server.isOnline ? 1 : 0.4)

            // Always there, so cards in a row are the same height.
            Text(server.isOnline ? summary ?? " " : " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(16)
        .card(tint: server.status == .down ? .red : nil)
        .contentShape(Rectangle())
    }

    private var hardware: String {
        guard let info = server.info else { return " " }
        return [info.hardwareName, Format.ram(info.memoryTotal), info.osVersion].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// "Busiest: Plex Media Server 42% · 11 of 12 containers running"
    private var summary: String? {
        var parts: [String] = []
        if let top = server.processes?.groups.max(by: { $0.cpu < $1.cpu }), top.cpu >= 0.05 {
            parts.append("Busiest: \(top.name) \(Format.cores(top.cpu))")
        }
        if let docker = server.docker, docker.problem == nil, !docker.containers.isEmpty {
            let running = docker.containers.filter(\.isRunning).count
            parts.append("\(running) of \(docker.containers.count) containers running")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var statusText: String {
        switch server.status {
        case .online, .stressed:
            if let boot = server.info?.bootTime { return "Up \(Format.duration(now.timeIntervalSince(boot)))" }
            return "Online"
        case .reconnecting:
            return "Connecting…"
        case .away:
            return server.isAsleep ? "Asleep" : "Away"
        case .down:
            return "Down \(Format.duration(now.timeIntervalSince(server.offlineSince ?? now)))"
        }
    }

    private func metric<Chart: View>(_ title: String, _ value: String?, @ViewBuilder chart: () -> Chart) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            Text(value ?? "—").font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            chart().frame(height: 34)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension Double {
    var nonZero: Double? { self > 0 ? self : nil }
}
