import SwiftUI

/// Everything media across all Macs: who's watching what, what's downloading,
/// recent plays, and the state of each media app.
struct MediaView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    private struct Tagged<T: Identifiable>: Identifiable {
        let server: Server
        let item: T
        var id: String { "\(server.id)/\(item.id)" }
    }

    private var mediaServers: [Server] {
        model.monitor.sortedServers.filter { $0.media.map { !$0.services.isEmpty } ?? false }
    }

    var body: some View {
        let servers = mediaServers
        Group {
            if servers.isEmpty {
                ContentUnavailableView {
                    Label("No Media Apps Found", systemImage: "play.tv")
                } description: {
                    Text("Pilotlight looks for Plex, Sonarr, Radarr, Transmission and NZBGet on every Mac running Pilotlight 1.1 or later, including apps in Docker. Update Pilotlight on the Macs that run them.")
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        nowPlaying(servers)
                        tiles(servers)
                        recentlyPlayed(servers)
                        downloads(servers)
                        services(servers)
                    }
                    .padding(20)
                    .frame(maxWidth: 1200, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pageBackground()
        .navigationTitle("Media")
    }

    // MARK: Tiles

    private func tiles(_ servers: [Server]) -> some View {
        let media = servers.compactMap(\.media)
        let sessions = media.flatMap(\.sessions)
        let transcodes = sessions.filter { $0.decision == "Transcode" }.count
        let remote = sessions.filter { !$0.isLocal }.count
        let active = media.flatMap(\.downloads).filter { $0.state == .downloading }.count
        let network = model.monitor.servers.values.filter(\.isOnline).compactMap(\.latest)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            StatTile(title: "Now Playing", value: "\(sessions.count)",
                     detail: sessions.isEmpty ? "Nobody's watching" : "\(transcodes) transcoding · \(remote) remote")
            StatTile(title: "Streaming", value: Format.rate(media.reduce(0) { $0 + $1.streamingRate }),
                     detail: "Plex to players")
            StatTile(title: "Downloading", value: Format.rate(media.reduce(0) { $0 + $1.downloadRate }),
                     detail: "\(active) active · ↑ \(Format.rate(media.reduce(0) { $0 + $1.uploadRate })) seeding")
            StatTile(title: "All Servers", value: "↓ " + Format.rate(network.reduce(0) { $0 + $1.netIn }),
                     detail: "↑ " + Format.rate(network.reduce(0) { $0 + $1.netOut }) + " total traffic")
        }
    }

    // MARK: Now playing

    @ViewBuilder
    private func nowPlaying(_ servers: [Server]) -> some View {
        let sessions = servers.flatMap { s in (s.media?.sessions ?? []).map { Tagged(server: s, item: $0) } }
        if !sessions.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Now Playing").font(.title3.weight(.semibold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 460), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(sessions) { SessionCard(session: $0.item, server: $0.server, showServer: servers.count > 1) }
                }
            }
        }
    }

    // MARK: Downloads

    @ViewBuilder
    private func downloads(_ servers: [Server]) -> some View {
        let items = servers.flatMap { s in (s.media?.downloads ?? []).map { Tagged(server: s, item: $0) } }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloads").font(.title3.weight(.semibold))
                    Text("\(items.count) in queue").font(.callout).foregroundStyle(.secondary)
                }
                VStack(spacing: 0) {
                    ForEach(items.prefix(40)) { tagged in
                        DownloadRow(item: tagged.item, server: tagged.server.id)
                        if tagged.id != items.prefix(40).last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .card()
            }
        }
    }

    // MARK: History

    /// Several episodes in a row by one person are one thing they watched.
    private struct Watched: Identifiable {
        let server: Server
        let latest: PlayHistoryItem
        var count = 1
        var id: String { "\(server.id)/\(latest.id)" }
    }

    private func watched(_ servers: [Server]) -> [Watched] {
        let plays = servers.flatMap { s in (s.media?.history ?? []).map { Tagged(server: s, item: $0) } }
            .sorted { $0.item.viewedAt > $1.item.viewedAt }
        var result: [Watched] = []
        var index: [String: Int] = [:]
        for play in plays {
            let key = "\(play.server.id)|\(play.item.user)|\(play.item.title)"
            if let i = index[key] { result[i].count += 1 } else {
                index[key] = result.count
                result.append(Watched(server: play.server, latest: play.item))
            }
        }
        return result
    }

    @ViewBuilder
    private func recentlyPlayed(_ servers: [Server]) -> some View {
        let items = watched(servers)
        let width: CGFloat = sizeClass == .compact ? 116 : 132
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recently Watched").font(.title3.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            let play = item.latest
                            VStack(alignment: .leading, spacing: 7) {
                                PosterView(artwork: play.poster, server: item.server.id, title: play.title,
                                           symbol: play.subtitle?.hasPrefix("S") == true ? "tv" : "film", width: width)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(play.title).font(.callout.weight(.medium)).lineLimit(1)
                                    Text(item.count > 1 ? "\(item.count) episodes" : play.subtitle ?? " ").lineLimit(1)
                                        .foregroundStyle(.secondary)
                                    Text(play.user).lineLimit(1).foregroundStyle(.secondary)
                                    Text(play.viewedAt.formatted(.relative(presentation: .named))).lineLimit(1).foregroundStyle(.tertiary)
                                }
                                .font(.caption)
                            }
                            .frame(width: width, alignment: .leading)
                            .accessibilityElement(children: .combine)
                            .help([play.title, play.subtitle, "\(play.user), \(Format.time(play.viewedAt))"].compactMap { $0 }.joined(separator: "\n"))
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.horizontal, -20)
            }
        }
    }

    // MARK: Services

    private func services(_ servers: [Server]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Media Apps").font(.title3.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                ForEach(servers) { server in
                    ForEach(server.media?.services ?? []) { service in
                        ServiceCard(service: service, serverName: server.name, stale: !server.isOnline)
                    }
                }
            }
        }
    }
}

struct SessionCard: View {
    let session: PlaybackSession
    let server: Server
    var showServer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let still = ArtworkStore.shared.image(session.still, from: server.id) {
                // The clear shape sets the size; a filled image would push the card wider.
                Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { still.resizable().interpolation(.high).scaledToFill() }
                    .clipped()
                    .saturation(session.state == "paused" ? 0.3 : 1)
                    .accessibilityHidden(true)
            }
            GeometryReader { geo in
                Rectangle().fill(.quaternary)
                Rectangle().fill(session.state == "playing" ? Color.accentColor : .gray)
                    .frame(width: geo.size.width * min(1, max(0, session.progress)))
            }
            .frame(height: 4)
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue(Format.percent(session.progress))

            HStack(alignment: .top, spacing: 12) {
                PosterView(artwork: session.poster, server: server.id, title: session.title, symbol: icon, width: 62)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(session.title).font(.headline).lineLimit(1)
                        Spacer(minLength: 6)
                        if session.state != "playing" {
                            Label(session.state.capitalized, systemImage: session.state == "paused" ? "pause.fill" : "hourglass")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if session.duration > 0 {
                            Text("\(Format.duration(session.duration * (1 - session.progress))) left")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    if let subtitle = session.subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    Text("\(session.user) on \(session.player)").font(.caption).lineLimit(1).padding(.top, 3)
                    Text(details).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(2)
                }
            }
            .padding(12)
        }
        .card()
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var details: String {
        [session.decision, session.quality, session.isLocal ? "Local" : "Remote", Format.rate(session.bandwidth), showServer ? server.name : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var icon: String {
        switch session.mediaType {
        case "episode": "tv"
        case "movie": "film"
        case "track": "music.note"
        default: "play.rectangle"
        }
    }
}

struct DownloadRow: View {
    let item: DownloadItem
    let server: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PosterView(artwork: item.poster, server: server, title: item.title,
                       symbol: item.requestedBy == .sonarr ? "tv" : item.requestedBy == .radarr ? "film" : "arrow.down.doc", width: 40)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: icon).foregroundStyle(color)
                    Text(item.title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: item.progress).tint(color)
                HStack(spacing: 4) {
                    Text(source)
                    if let message = item.message {
                        Text("·")
                        Text(message).foregroundStyle(item.state == .warning || item.state == .failed ? color : .secondary)
                    }
                    Spacer()
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 8)
        .help(item.releaseName ?? item.title)
    }

    private var source: String {
        if let by = item.requestedBy, by != item.client { return "\(by.displayName) → \(item.client.displayName)" }
        return item.client.displayName
    }

    private var detail: String {
        var parts = ["\(Int(item.progress * 100))% of \(Format.bytes(item.size))"]
        if item.rate > 0 { parts.append(Format.rate(item.rate)) }
        if let eta = item.eta, item.state == .downloading { parts.append("\(Format.duration(eta)) left") }
        if item.state != .downloading { parts.append(item.state.rawValue.capitalized) }
        return parts.joined(separator: " · ")
    }

    private var icon: String {
        switch item.state {
        case .downloading: "arrow.down.circle.fill"
        case .queued: "clock"
        case .paused: "pause.circle"
        case .stalled: "tortoise"
        case .importing: "tray.and.arrow.down"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch item.state {
        case .downloading: .accentColor
        case .importing: .green
        case .warning, .stalled: .orange
        case .failed: .red
        case .queued, .paused: .gray
        }
    }
}

struct ServiceCard: View {
    let service: ServiceStatus
    let serverName: String
    var stale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(service.kind.displayName).font(.callout.weight(.semibold))
                if let v = service.version { Text(v).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(serverName).font(.caption).foregroundStyle(.secondary)
            }
            if let message = service.message {
                Text(message).font(.caption).foregroundStyle(service.state == .ok ? .secondary : color)
            }
            ForEach(service.warnings.prefix(3), id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .lineLimit(2)
            }
            if service.state == .ok, service.warnings.isEmpty, service.message == nil {
                Text("Healthy").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .opacity(stale ? 0.55 : 1)
    }

    private var color: Color {
        switch service.state {
        case .ok: service.warnings.isEmpty ? .green : .orange
        case .needsCredentials: .orange
        case .unreachable, .error: .red
        }
    }
}
