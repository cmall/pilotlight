import AppIntents
import SwiftUI
import WidgetKit

@main
struct PilotlightWidgetBundle: WidgetBundle {
    var body: some Widget {
        ServersWidget()
        ServerWidget()
        MediaWidget()
        InternetWidget()
    }
}

nonisolated struct FleetEntry: TimelineEntry {
    var date: Date
    var fleet: FleetSnapshot?
    var serverID: String?

    var server: ServerSnapshot? {
        fleet?.servers.first { $0.id == serverID } ?? fleet?.servers.first
    }
}

nonisolated enum Schedule {
    /// iOS decides the real pace (roughly 40–70 refreshes a day per widget).
    static func next(_ fleet: FleetSnapshot?) -> Date {
        Date().addingTimeInterval(fleet?.down.isEmpty == false ? 5 * 60 : 15 * 60)
    }

    /// With an iCloud push set up, the app handles notifications; otherwise a
    /// widget refresh is one more chance to notice a problem.
    static func load() async -> FleetSnapshot? {
        let canNotify = !SharedStore.preferences.cloudActive
        return await StatusRefresher.refresh(canNotify: canNotify)
    }
}

nonisolated struct FleetProvider: TimelineProvider {
    func placeholder(in context: Context) -> FleetEntry { FleetEntry(date: .now, fleet: .sample) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (FleetEntry) -> Void) {
        let stored = SharedStore.fleet
        completion(FleetEntry(date: .now, fleet: context.isPreview ? stored ?? .sample : stored))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<FleetEntry>) -> Void) {
        Task {
            let fleet = await Schedule.load()
            completion(Timeline(entries: [FleetEntry(date: .now, fleet: fleet)], policy: .after(Schedule.next(fleet))))
        }
    }
}

struct ServersWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "servers", provider: FleetProvider()) { entry in
            Sized { ServersWidgetView(fleet: entry.fleet, family: $0) }.widgetURL(URL(string: "pilotlight://servers"))
        }
        .configurationDisplayName("All Servers")
        .description("Which Macs are up, and how busy they are.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

struct MediaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "media", provider: FleetProvider()) { entry in
            Sized { MediaWidgetView(fleet: entry.fleet, family: $0) }.widgetURL(URL(string: "pilotlight://media"))
        }
        .configurationDisplayName("Media")
        .description("What's playing and what's downloading.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
    }
}

struct InternetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "internet", provider: FleetProvider()) { entry in
            Sized { InternetWidgetView(fleet: entry.fleet, family: $0) }.widgetURL(URL(string: "pilotlight://internet"))
        }
        .configurationDisplayName("Internet")
        .description("Your connection at home: up or down, latency and speed.")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}

struct ServerWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "server", intent: ChooseServer.self, provider: ServerProvider()) { entry in
            Sized { ServerWidgetView(fleet: entry.fleet, server: entry.server, family: $0) }
                .widgetURL(URL(string: "pilotlight://server/\(entry.server?.id ?? "")"))
        }
        .configurationDisplayName("One Server")
        .description("CPU, memory and network for a Mac you pick.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct Sized<Content: View>: View {
    @Environment(\.widgetFamily) private var family
    @ViewBuilder let content: (WidgetFamily) -> Content

    var body: some View {
        content(family).containerBackground(.background, for: .widget)
    }
}

// MARK: - Choosing a server

nonisolated struct ServerEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = ServerQuery()

    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

nonisolated struct ServerQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ServerEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ServerEntity] {
        SharedStore.servers.map { ServerEntity(id: $0.id, name: $0.name) }.sorted { $0.name < $1.name }
    }

    func defaultResult() async -> ServerEntity? { try? await suggestedEntities().first }
}

struct ChooseServer: WidgetConfigurationIntent {
    nonisolated static let title: LocalizedStringResource = "Choose a Mac"

    @Parameter(title: "Mac") var server: ServerEntity?
}

nonisolated struct ServerProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FleetEntry { FleetEntry(date: .now, fleet: .sample) }

    func snapshot(for configuration: ChooseServer, in context: Context) async -> FleetEntry {
        FleetEntry(date: .now, fleet: SharedStore.fleet ?? (context.isPreview ? .sample : nil), serverID: configuration.server?.id)
    }

    func timeline(for configuration: ChooseServer, in context: Context) async -> Timeline<FleetEntry> {
        let fleet = await Schedule.load()
        return Timeline(entries: [FleetEntry(date: .now, fleet: fleet, serverID: configuration.server?.id)],
                        policy: .after(Schedule.next(fleet)))
    }
}
