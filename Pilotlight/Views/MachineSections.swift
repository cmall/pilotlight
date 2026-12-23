import SwiftUI

/// Every machine as a card, in groups that fold away into a summary. Drag a card
/// or a group's title to move it.
struct MachineSections: View {
    @Environment(AppModel.self) private var model
    @AppStorage("serverSort") private var sort: ServerSort = .name
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    @AppStorage("collapsedGroups") private var collapsed = CollapsedGroups()
    @Binding var prompt: MachinePrompt?
    let minimumWidth: CGFloat
    let open: (Server) -> Void

    var body: some View {
        LiveView { now in
            let sections = model.monitor.sections(sort: sort, grouping: grouping)
            VStack(alignment: .leading, spacing: 24) {
                ForEach(sections) { section in
                    let isCollapsed = collapsed.contains(section, grouping)
                    VStack(alignment: .leading, spacing: 12) {
                        if let title = section.title {
                            GroupTitle(section: section, isCollapsed: isCollapsed) { toggle(section) }
                                .contextMenu { GroupMenu(section: section, sections: sections) }
                                .draggable(DragItem.group(title).text) { DragLabel(text: title) }
                        }
                        if isCollapsed {
                            Button { toggle(section) } label: { GroupSummaryCard(servers: section.servers) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Shows the machines in this group")
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: 16)], spacing: 16) {
                                ForEach(section.servers) { server in
                                    ServerCard(server: server, now: now)
                                        // Not a Button or a link: those keep the drag to themselves.
                                        .onTapGesture { open(server) }
                                        .accessibilityElement(children: .combine)
                                        .accessibilityAddTraits(.isButton)
                                        .accessibilityAction { open(server) }
                                        .contextMenu { MachineMenu(server: server, section: section, sections: sections, prompt: $prompt) }
                                        .draggable(DragItem.machine(server.id).text) { DragLabel(text: server.name) }
                                        .modifier(DropSpot { drop($0, on: server, in: section, of: sections) })
                                }
                            }
                        }
                    }
                    .modifier(DropSpot(outset: 6) { drop($0, on: nil, in: section, of: sections) })
                }
            }
        }
    }

    private func toggle(_ section: ServerSection) {
        withAnimation(.snappy(duration: 0.25)) { collapsed.toggle(section, grouping) }
    }

    /// Lets go of a card or a group's title. False when it can't go there.
    private func drop(_ item: DragItem, on target: Server?, in section: ServerSection, of sections: [ServerSection]) -> Bool {
        withAnimation(.snappy(duration: 0.3)) {
            switch item {
            case .group(let title):
                guard let target = section.title else { return false }
                return model.monitor.moveGroup(title, onto: target, among: sections)
            case .machine(let id):
                guard let server = model.monitor.servers[id],
                      model.monitor.move(server, onto: target, in: section, of: sections, grouping: grouping) else { return false }
                // Dropped on a group rather than on a card: only the group changed.
                if target != nil { sort = .manual }
                return true
            }
        }
    }
}

/// What's being dragged, as text so any drop target can carry it.
enum DragItem: Equatable {
    case machine(String), group(String)

    var text: String {
        switch self {
        case .machine(let id): "pilotlight-machine:" + id
        case .group(let title): "pilotlight-group:" + title
        }
    }

    init?(text: String) {
        if text.hasPrefix("pilotlight-machine:") {
            self = .machine(String(text.dropFirst("pilotlight-machine:".count)))
        } else if text.hasPrefix("pilotlight-group:") {
            self = .group(String(text.dropFirst("pilotlight-group:".count)))
        } else {
            return nil
        }
    }
}

private struct DragLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.callout.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.page, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Outlined while something is held over it.
private struct DropSpot: ViewModifier {
    var outset: CGFloat = 0
    let drop: (DragItem) -> Bool
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: String.self) { items, _ in
                items.first.flatMap(DragItem.init(text:)).map(drop) ?? false
            } isTargeted: { isTargeted = $0 }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 12 + outset, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(-outset)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct GroupTitle: View {
    let section: ServerSection
    let isCollapsed: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                .frame(width: 12)
            Text(section.title ?? "").font(.title3.weight(.semibold))
            Text("\(section.servers.count)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // Not a Button: on a Mac those keep the mouse to themselves and can't be dragged.
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityAction(.default, toggle)
    }
}

/// Moving and folding groups without dragging.
struct GroupMenu: View {
    @Environment(AppModel.self) private var model
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    @AppStorage("collapsedGroups") private var collapsed = CollapsedGroups()
    let section: ServerSection
    let sections: [ServerSection]

    var body: some View {
        let movable = sections.filter(\.isMovable).compactMap(\.title)
        if section.isMovable, let title = section.title, let i = movable.firstIndex(of: title) {
            Button("Move Group Up", systemImage: "arrow.up") { model.monitor.moveGroup(title, onto: movable[max(i - 1, 0)], among: sections) }
                .disabled(i == 0)
            Button("Move Group Down", systemImage: "arrow.down") { model.monitor.moveGroup(title, onto: movable[min(i + 1, movable.count - 1)], among: sections) }
                .disabled(i == movable.count - 1)
            Divider()
        }
        Button("Collapse All Groups") { collapsed.set(sections, grouping, true) }
        Button("Expand All Groups") { collapsed.set(sections, grouping, false) }
    }
}

/// A folded group at a glance. Read on a `LiveView` clock.
struct GroupSummary {
    let down: [String]
    let busy, online, total: Int
    /// Share of all their cores together.
    let cpu: Double?
    let memory: Double?
    let network: Double?

    init(_ servers: [Server]) {
        down = servers.filter(\.isDown).map(\.name)
        busy = servers.filter { $0.status == .stressed }.count
        total = servers.count
        let up = servers.filter(\.isOnline)
        online = up.count
        var cores = 0.0, busyCores = 0.0, used = 0.0, installed = 0.0, traffic = 0.0
        for server in up {
            guard let now = server.current, let info = server.info else { continue }
            cores += Double(info.cpuCount)
            busyCores += now.cpuTotal * Double(info.cpuCount)
            used += Double(now.memUsed)
            installed += Double(info.memoryTotal)
            traffic += now.netIn + now.netOut
        }
        cpu = cores > 0 ? busyCores / cores : nil
        memory = installed > 0 ? min(1, used / installed) : nil
        network = cores > 0 ? traffic : nil
    }

    /// "3 up", "1 down". The worst news comes first.
    var short: String {
        if !down.isEmpty { return "\(down.count) down" }
        if busy > 0 { return "\(busy) under load" }
        return online == total ? "\(online) up" : "\(online) of \(total) up"
    }

    var headline: String {
        if down.count == 1 { return "\(down[0]) is down" }
        if !down.isEmpty || busy > 0 { return short }
        if online == total { return total == 1 ? "Up" : "All \(total) up" }
        return short
    }

    var color: Color {
        !down.isEmpty ? .red : busy > 0 ? .orange : online > 0 ? .green : .gray
    }
}

private struct GroupSummaryCard: View {
    let servers: [Server]

    var body: some View {
        let summary = GroupSummary(servers)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                who(summary).frame(minWidth: 260, idealWidth: 260, maxWidth: .infinity, alignment: .leading)
                figures(summary).frame(width: 300)
            }
            VStack(alignment: .leading, spacing: 12) {
                who(summary)
                figures(summary)
            }
        }
        .padding(16)
        .card(tint: summary.down.isEmpty ? nil : .red)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func who(_ summary: GroupSummary) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                ForEach(servers.prefix(4)) { DevicePictureView(server: $0, size: 38) }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(summary.color).frame(width: 8, height: 8)
                    Text(summary.headline).font(.callout.weight(.semibold)).lineLimit(1)
                }
                Text(servers.map(\.name).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func figures(_ summary: GroupSummary) -> some View {
        HStack(spacing: 14) {
            figure("CPU", summary.cpu.map(Format.percent))
            figure("Memory", summary.memory.map(Format.percent))
            figure("Network", summary.network.map(Format.rate))
        }
    }

    private func figure(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            Text(value ?? "—").font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
