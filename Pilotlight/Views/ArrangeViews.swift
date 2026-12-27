import SwiftUI

struct ServerSection: Identifiable {
    /// nil when there's only one, unnamed section.
    let title: String?
    var servers: [Server]
    /// Can be put in another place among the groups.
    var isMovable = false
    var id: String { title ?? "" }
}

extension MonitorService {
    func sections(sort: ServerSort, grouping: ServerGrouping) -> [ServerSection] {
        let sorted = sorted(by: sort)
        guard grouping != .none else { return [ServerSection(title: nil, servers: sorted)] }
        var sections: [(rank: Int, section: ServerSection)] = []
        for server in sorted {
            let (rank, title) = group(of: server, grouping)
            if let i = sections.firstIndex(where: { $0.section.title == title }) {
                sections[i].section.servers.append(server)
            } else {
                // Problems stay on top, and the leftovers at the bottom.
                let isMovable = grouping == .custom ? rank == 0 : grouping == .kind && title != "Other"
                sections.append((rank, ServerSection(title: title, servers: [server], isMovable: isMovable)))
            }
        }
        let position = arrangement.positions(arrangement.groupOrder ?? [])
        func place(_ entry: (rank: Int, section: ServerSection)) -> (Int, Int, Int) {
            guard entry.section.isMovable else { return (grouping == .status ? 0 : 1, 0, entry.rank) }
            return (0, position[entry.section.title ?? ""] ?? .max, entry.rank)
        }
        return sections.sorted {
            let (a, b) = (place($0), place($1))
            return a != b ? a < b
                : ($0.section.title ?? "").localizedStandardCompare($1.section.title ?? "") == .orderedAscending
        }.map(\.section)
    }

    /// Puts a machine where `target` is, joining its group if that's one of the user's own.
    /// With no target, it only joins the group.
    func move(_ server: Server, onto target: Server?, in section: ServerSection, of sections: [ServerSection],
              grouping: ServerGrouping) -> Bool {
        guard target !== server else { return false }
        let isElsewhere = !section.servers.contains { $0 === server }
        if isElsewhere, grouping != .custom { return false }
        guard target != nil || isElsewhere else { return false }
        let order = target.map { sections.flatMap(\.servers).map(\.id).moving(server.id, onto: $0.id) }
        place(server, inGroup: isElsewhere ? .some(section.isMovable ? section.title : nil) : nil, order: order)
        return true
    }

    @discardableResult
    func moveGroup(_ title: String, onto target: String, among sections: [ServerSection]) -> Bool {
        let titles = sections.filter(\.isMovable).compactMap(\.title)
        guard title != target, titles.contains(title), titles.contains(target) else { return false }
        setGroupOrder(titles.moving(title, onto: target))
        return true
    }

    func sorted(by sort: ServerSort) -> [Server] {
        let byName = servers.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        switch sort {
        case .name: return byName
        case .status: return Self.stable(byName) { Double(Self.statusRank($0)) }
        case .cpu: return Self.stable(byName) { $0.isOnline ? -$0.history.recentMean(\.cpuTotal) : 1 }
        case .memory: return Self.stable(byName) { $0.isOnline ? -($0.memoryFraction ?? 0) : 1 }
        case .uptime: return Self.stable(byName) { $0.isOnline ? $0.info?.bootTime.timeIntervalSince1970 ?? .infinity : .infinity }
        case .manual:
            let position = arrangement.positions(arrangement.order)
            return Self.stable(byName) { Double(position[$0.id] ?? .max) }
        }
    }

    /// Ties keep their alphabetical order.
    private static func stable(_ servers: [Server], _ key: (Server) -> Double) -> [Server] {
        servers.enumerated().map { (key($1), $0, $1) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    private static func statusRank(_ server: Server) -> Int {
        switch server.status {
        case .down: 0
        case .stressed, .unanswered: 1
        case .reconnecting: 2
        case .online: 3
        case .away: 4
        }
    }

    private func group(of server: Server, _ grouping: ServerGrouping) -> (Int, String) {
        switch grouping {
        case .none: return (0, "")
        case .custom: return arrangement.groups[server.id].map { (0, $0) } ?? (1, "Not in a Group")
        case .kind:
            guard let info = server.info else { return (6, "Other") }
            switch info.kind {
            case .raspberryPi: return (2, "Raspberry Pis")
            case .virtual, .container: return (5, "Virtual Machines")
            default: break
            }
            if info.isWindows { return (4, "Windows PCs") }
            return info.isLinux ? (3, "Linux") : info.isPortable ? (1, "Mac Laptops") : (0, "Mac Desktops")
        case .status:
            switch server.status {
            case .down, .stressed, .unanswered: return (0, "Needs Attention")
            case .online: return (1, "Online")
            case .reconnecting: return (2, "Connecting")
            case .away: return (3, "Asleep or Away")
            }
        }
    }
}

extension SampleHistory {
    /// The last minute, so a list sorted by it doesn't jump around.
    func recentMean(_ value: (Sample) -> Double) -> Double {
        let recent = fine.suffix(30)
        return recent.isEmpty ? 0 : recent.reduce(0) { $0 + value($1) } / Double(recent.count)
    }
}

/// Sort and group choices, remembered on this device.
struct ArrangeMenu: View {
    @AppStorage("serverSort") private var sort: ServerSort = .name
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    @State private var arranging = false

    var body: some View {
        Menu {
            Picker("Sort By", selection: $sort) { ForEach(ServerSort.allCases) { Text($0.label).tag($0) } }
            Picker("Group By", selection: $grouping) { ForEach(ServerGrouping.allCases) { Text($0.label).tag($0) } }
            Divider()
            Button("Edit Names, Groups and Order…") { arranging = true }
        } label: {
            Label("Sort and Group", systemImage: "line.3.horizontal.decrease")
        }
        .pickerStyle(.inline)
        .help("Sort and group the machines")
        .sheet(isPresented: $arranging) { ArrangeSheet() }
    }
}

/// A question about one machine: what to call it, or its new group.
struct MachinePrompt {
    enum Kind { case rename, newGroup }
    let kind: Kind
    let server: Server
}

/// What you can do with a machine, wherever it's shown.
struct MachineMenu: View {
    @Environment(AppModel.self) private var model
    @AppStorage("serverSort") private var sort: ServerSort = .name
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    let server: Server
    /// Where it's shown, and everything shown with it. Left out where there's no list to move it in.
    var section = ServerSection(title: nil, servers: [])
    var sections: [ServerSection] = []
    @Binding var prompt: MachinePrompt?

    private func move(by step: Int, from i: Int) {
        guard section.servers.indices.contains(i + step),
              model.monitor.move(server, onto: section.servers[i + step], in: section, of: sections, grouping: grouping) else { return }
        sort = .manual
    }

    var body: some View {
        if section.servers.count > 1, let i = section.servers.firstIndex(where: { $0 === server }) {
            Button("Move Up", systemImage: "arrow.up") { move(by: -1, from: i) }.disabled(i == 0)
            Button("Move Down", systemImage: "arrow.down") { move(by: 1, from: i) }.disabled(i == section.servers.count - 1)
            Divider()
        }
        let current = model.monitor.arrangement.groups[server.id]
        Button("Rename…", systemImage: "pencil") { prompt = MachinePrompt(kind: .rename, server: server) }
        Menu("Group", systemImage: "folder") {
            ForEach(model.monitor.arrangement.groupNames, id: \.self) { name in
                Toggle(name, isOn: Binding(get: { current == name }, set: { model.monitor.setGroup($0 ? name : nil, for: server) }))
            }
            if current != nil { Button("Remove from Group") { model.monitor.setGroup(nil, for: server) } }
            Divider()
            Button("New Group…") { prompt = MachinePrompt(kind: .newGroup, server: server) }
        }
        Toggle("Alert When Unreachable", isOn: Binding(
            get: { server.watchesOffline }, set: { model.monitor.setAlertsWhenOffline(server, $0) }))
    }
}

extension View {
    func machinePrompt(_ prompt: Binding<MachinePrompt?>) -> some View { modifier(MachinePromptAlert(prompt: prompt)) }
}

private struct MachinePromptAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    @Binding var prompt: MachinePrompt?
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: prompt?.server.id) { text = prompt?.kind == .rename ? prompt?.server.name ?? "" : "" }
            .alert(prompt?.kind == .newGroup ? "New Group" : "Rename", isPresented: .init(
                get: { prompt != nil }, set: { if !$0 { prompt = nil } }), presenting: prompt) { asked in
                TextField(asked.kind == .rename ? asked.server.ownName : "Name, such as Home", text: $text)
                Button(asked.kind == .rename ? "Rename" : "Create") {
                    switch asked.kind {
                    case .rename:
                        model.monitor.rename(asked.server, to: text)
                    case .newGroup:
                        guard let name = Arrangement.cleanName(text) else { return }
                        model.monitor.setGroup(name, for: asked.server)
                        grouping = .custom
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { asked in
                Text(asked.kind == .rename
                    ? "Only changes what Pilotlight calls it. Leave it empty to use its own name, \(asked.server.ownName)."
                    : "\(asked.server.name) will be the first machine in it.")
            }
    }
}

struct ArrangeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("serverSort") private var sort: ServerSort = .name
    @AppStorage("serverGrouping") private var grouping: ServerGrouping = .none
    @State private var prompt: MachinePrompt?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.monitor.sorted(by: .manual)) { server in
                        HStack(spacing: 10) {
                            DevicePictureView(server: server, size: 34)
                            Button { prompt = MachinePrompt(kind: .rename, server: server) } label: {
                                HStack(spacing: 6) {
                                    Text(server.name).lineLimit(1)
                                    Image(systemName: "pencil").font(.caption).foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Renames it")
                            Spacer()
                            groupPicker(server)
                        }
                    }
                    .onMove { offsets, target in
                        var ids = model.monitor.sorted(by: .manual).map(\.id)
                        ids.move(fromOffsets: offsets, toOffset: target)
                        model.monitor.setOrder(ids)
                        sort = .manual
                    }
                } header: {
                    Text("Machines")
                } footer: {
                    Text("Click a name to change it, or drag to set your own order. Changes made on a Mac reach your other Macs and your phone; changes made on a phone stay on that phone.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                let groups = model.monitor.arrangement.groupNames
                if groups.count > 1 {
                    Section("Groups") {
                        ForEach(groups, id: \.self) { Text($0) }
                            .onMove { offsets, target in
                                var names = groups
                                names.move(fromOffsets: offsets, toOffset: target)
                                model.monitor.setGroupOrder(names)
                                grouping = .custom
                            }
                    }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Edit Machines")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .machinePrompt($prompt)
        #if os(macOS)
        .frame(width: 440, height: 460)
        #endif
    }

    private func groupPicker(_ server: Server) -> some View {
        let current = model.monitor.arrangement.groups[server.id]
        return Menu(current ?? "No Group") {
            Button("No Group") { model.monitor.setGroup(nil, for: server) }
            ForEach(model.monitor.arrangement.groupNames, id: \.self) { name in
                Button(name) { model.monitor.setGroup(name, for: server); grouping = .custom }
            }
            Divider()
            Button("New Group…") { prompt = MachinePrompt(kind: .newGroup, server: server) }
        }
        .fixedSize()
    }
}

extension [String] {
    /// Takes the other one's place: after it when coming from above, before it when from below.
    func moving(_ item: String, onto target: String) -> [String] {
        guard let from = firstIndex(of: item), let to = firstIndex(of: target) else { return self }
        var list = self
        list.remove(at: from)
        list.insert(item, at: to)
        return list
    }
}

extension CollapsedGroups {
    func contains(_ section: ServerSection, _ grouping: ServerGrouping) -> Bool { contains(section.title, grouping) }

    mutating func toggle(_ section: ServerSection, _ grouping: ServerGrouping) {
        set(section.title, grouping, !contains(section, grouping))
    }

    mutating func set(_ sections: [ServerSection], _ grouping: ServerGrouping, _ collapsed: Bool) {
        for section in sections { set(section.title, grouping, collapsed) }
    }
}
