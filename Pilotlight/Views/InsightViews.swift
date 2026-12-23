import SwiftUI

/// "What's using it": the top apps by CPU and by memory on one Mac.
struct TopProcessesCard: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let snapshot: ProcessSnapshot
    let cpuCount: Int
    let memoryTotal: UInt64
    var stale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("What's Using It").font(.headline)
                Spacer()
                Text("\(snapshot.processCount) processes · updated \(Format.time(snapshot.t))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let layout = sizeClass == .compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                                               : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            layout {
                column(title: "CPU", rows: cpuRows)
                column(title: "Memory", rows: memoryRows)
            }
            if snapshot.hiddenCount > 0 {
                Text("“macOS & background services” is \(snapshot.hiddenCount) processes owned by the system, which macOS doesn't let apps break down further.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .card()
        .opacity(stale ? 0.55 : 1)
    }

    private struct Row: Identifiable {
        var id: String { name }
        let name: String
        let count: Int
        let detail: String
        let value: String
        let fraction: Double
        var muted = false
    }

    private var cpuRows: [Row] {
        let cores = Double(max(cpuCount, 1))
        var rows = snapshot.groups.sorted { $0.cpu > $1.cpu }.prefix(8).filter { $0.cpu >= 0.005 }.map {
            Row(name: $0.name, count: $0.count, detail: $0.detail, value: Format.cores($0.cpu), fraction: $0.cpu / cores)
        }
        if snapshot.hiddenCPU >= 0.05 {
            rows.append(Row(name: "macOS & background services", count: 0, detail: "Processes owned by root and other users",
                            value: Format.cores(snapshot.hiddenCPU), fraction: snapshot.hiddenCPU / cores, muted: true))
            rows.sort { $0.fraction > $1.fraction }
        }
        return rows
    }

    private var memoryRows: [Row] {
        let total = Double(max(memoryTotal, 1))
        return snapshot.groups.sorted { $0.memory > $1.memory }.prefix(8).map {
            Row(name: $0.name, count: $0.count, detail: $0.detail, value: Format.bytes($0.memory),
                fraction: Double($0.memory) / total)
        }
    }

    private func column(title: String, rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if rows.isEmpty {
                Text("Idle").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(row.name).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(row.muted ? .secondary : .primary)
                        if row.count > 1 {
                            Text("\(row.count)").font(.caption2.monospacedDigit())
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                                .help("\(row.count) processes")
                        }
                        Spacer(minLength: 8)
                        Text(row.value).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    GeometryReader { geo in
                        Capsule().fill(.quaternary)
                            .overlay(alignment: .leading) {
                                Capsule().fill(row.muted ? AnyShapeStyle(.gray) : AnyShapeStyle(.tint))
                                    .frame(width: max(2, geo.size.width * min(1, row.fraction)))
                            }
                    }
                    .frame(height: 3)
                }
                .help(row.detail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Docker containers on one Mac with live resource use.
struct ContainersCard: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let snapshot: DockerSnapshot
    var stale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Containers").font(.headline)
                if !snapshot.containers.isEmpty {
                    Text("\(running) of \(snapshot.containers.count) running")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let engine = snapshot.engine {
                    Text(engine).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let problem = snapshot.problem {
                Text(problem).font(.callout).foregroundStyle(.secondary)
            } else if snapshot.containers.isEmpty {
                Text("No containers.").font(.callout).foregroundStyle(.secondary)
            } else if sizeClass == .compact {
                ForEach(snapshot.containers) { c in
                    HStack(spacing: 9) {
                        Circle().fill(color(c)).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.name).lineLimit(1)
                            Text(c.status).font(.caption).foregroundStyle(c.isRunning ? .secondary : color(c)).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(c.cpu.map(Format.cores) ?? "—")
                            Text(c.memory.map(Format.bytes) ?? "—").font(.caption).foregroundStyle(.secondary)
                        }
                        .monospacedDigit()
                    }
                    .font(.callout)
                    .opacity(c.isRunning ? 1 : 0.7)
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                    GridRow {
                        Text("Name"); Text("CPU"); Text("Memory"); Text("Network ↓ / ↑"); Text("Status")
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    ForEach(snapshot.containers) { c in
                        GridRow {
                            HStack(spacing: 7) {
                                Circle().fill(color(c)).frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(c.name).lineLimit(1)
                                    Text(c.image).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .help(c.image)
                            Text(c.cpu.map(Format.cores) ?? "—").monospacedDigit()
                            Text(c.memory.map(Format.bytes) ?? "—").monospacedDigit()
                            Text(c.netIn.map { "\(Format.rate($0)) / \(Format.rate(c.netOut ?? 0))" } ?? "—")
                                .monospacedDigit()
                            Text(c.status).foregroundStyle(c.isRunning ? .secondary : color(c)).lineLimit(1)
                        }
                        .font(.callout)
                        .opacity(c.isRunning ? 1 : 0.7)
                    }
                }
            }
        }
        .padding(14)
        .card()
        .opacity(stale ? 0.55 : 1)
    }

    private var running: Int { snapshot.containers.filter(\.isRunning).count }

    private func color(_ c: ContainerInfo) -> Color {
        if c.health == "unhealthy" || c.state == "restarting" || c.state == "dead" { return .red }
        if c.isRunning { return c.health == "health: starting" ? .orange : .green }
        if let code = c.exitCode, code != 0, code != 143 { return .red }
        return .gray
    }
}
