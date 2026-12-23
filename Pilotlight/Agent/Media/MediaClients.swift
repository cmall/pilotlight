import Foundation

nonisolated enum MediaHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = ["User-Agent": "Pilotlight"]
        return URLSession(configuration: config)
    }()

    enum Failure: Error, LocalizedError {
        case unauthorized
        case status(Int)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .unauthorized: "Wrong or missing credentials"
            case .status(let code): "HTTP \(code)"
            case .badResponse: "Unexpected response"
            }
        }
    }

    static func json(_ request: URLRequest) async throws -> Any {
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw Failure.unauthorized }
        guard (200..<300).contains(code) else { throw Failure.status(code) }
        return try JSONSerialization.jsonObject(with: data)
    }

    static func describe(_ error: Error) -> (ServiceStatus.State, String) {
        if case Failure.unauthorized = error { return (.needsCredentials, "Pilotlight needs the API key or password") }
        if let urlError = error as? URLError,
           [.cannotConnectToHost, .timedOut, .cannotFindHost, .networkConnectionLost].contains(urlError.code) {
            return (.unreachable, "Not responding")
        }
        return (.error, error.localizedDescription)
    }
}

/// Untyped JSON access without a dozen Codable structs per API.
nonisolated struct JSON {
    let value: Any?
    init(_ value: Any?) { self.value = value }
    subscript(key: String) -> JSON { JSON((value as? [String: Any])?[key]) }
    subscript(index: Int) -> JSON {
        guard let array = value as? [Any], array.indices.contains(index) else { return JSON(nil) }
        return JSON(array[index])
    }
    var array: [JSON] { (value as? [Any])?.map(JSON.init) ?? [] }
    var string: String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }
    var double: Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
    var int: Int? { double.map { Int($0) } }
    var bool: Bool? {
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return nil
    }
}

// MARK: - Plex

nonisolated enum PlexClient {
    static func request(_ endpoint: ServiceEndpoint, _ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: endpoint.url.absoluteString + path)!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = endpoint.apiKey { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
        request.setValue("Pilotlight", forHTTPHeaderField: "X-Plex-Product")
        request.setValue("pilotlight-monitor", forHTTPHeaderField: "X-Plex-Client-Identifier")
        return request
    }

    static func version(_ endpoint: ServiceEndpoint) async -> String? {
        guard let body = try? await MediaHTTP.json(request(endpoint, "/identity")) else { return nil }
        return JSON(body)["MediaContainer"]["version"].string.map { String($0.prefix(while: { $0 != "-" })) }
    }

    static func sessions(_ endpoint: ServiceEndpoint) async throws -> [PlaybackSession] {
        let body = JSON(try await MediaHTTP.json(request(endpoint, "/status/sessions")))
        return body["MediaContainer"]["Metadata"].array.map(session)
    }

    static func session(_ m: JSON) -> PlaybackSession {
        let type = m["type"].string ?? "video"
        let (title, subtitle) = describe(m)
        let transcode = m["TranscodeSession"]
        let decision: String
        if transcode.value == nil {
            decision = "Direct Play"
        } else if transcode["videoDecision"].string == "transcode" || transcode["audioDecision"].string == "transcode" {
            decision = "Transcode"
        } else {
            decision = "Direct Stream"
        }
        let media = m["Media"][0]
        let resolution = media["videoResolution"].string.map { $0.allSatisfy(\.isNumber) ? "\($0)p" : $0.uppercased() }
        let duration = (m["duration"].double ?? 0) / 1000
        let offset = (m["viewOffset"].double ?? 0) / 1000
        let player = m["Player"]
        return PlaybackSession(
            id: m["sessionKey"].string ?? m["Session"]["id"].string ?? UUID().uuidString,
            user: m["User"]["title"].string ?? "Someone",
            title: title,
            subtitle: subtitle,
            mediaType: type,
            player: [player["title"].string, player["product"].string].compactMap { $0 }.joined(separator: " · "),
            state: player["state"].string ?? "playing",
            progress: duration > 0 ? min(1, offset / duration) : 0,
            duration: duration,
            decision: decision,
            bandwidth: (m["Session"]["bandwidth"].double ?? 0) * 1000 / 8,
            isLocal: player["local"].bool ?? (m["Session"]["location"].string == "lan"),
            quality: resolution,
            poster: poster(m),
            still: (type == "episode" ? m["thumb"].string ?? m["art"].string : m["art"].string).map { Artwork.widePrefix + $0 })
    }

    /// The show's poster for an episode, the album's cover for a track.
    static func poster(_ m: JSON) -> String? {
        switch m["type"].string {
        case "episode": m["grandparentThumb"].string ?? m["parentThumb"].string
        case "track": m["parentThumb"].string ?? m["thumb"].string
        default: m["thumb"].string
        }
    }

    static func describe(_ m: JSON) -> (String, String?) {
        let title = m["title"].string ?? "Untitled"
        switch m["type"].string {
        case "episode":
            var parts: [String] = []
            if let s = m["parentIndex"].int { parts.append("S\(s)") }
            if let e = m["index"].int { parts.append("E\(e)") }
            parts.append(title)
            return (m["grandparentTitle"].string ?? title, parts.joined(separator: " · "))
        case "track":
            return (title, [m["grandparentTitle"].string, m["parentTitle"].string].compactMap { $0 }.joined(separator: " · "))
        default:
            return (title, m["year"].string)
        }
    }

    static func history(_ endpoint: ServiceEndpoint) async throws -> [PlayHistoryItem] {
        let body = JSON(try await MediaHTTP.json(request(endpoint,
            "/status/sessions/history/all?sort=viewedAt:desc&X-Plex-Container-Start=0&X-Plex-Container-Size=30")))
        var names: [Int: String] = [:]
        if let accounts = try? await MediaHTTP.json(request(endpoint, "/accounts")) {
            for a in JSON(accounts)["MediaContainer"]["Account"].array {
                if let id = a["id"].int, let name = a["name"].string, !name.isEmpty { names[id] = name }
            }
        }
        return body["MediaContainer"]["Metadata"].array.compactMap { m in
            guard let viewed = m["viewedAt"].double else { return nil }
            let (title, subtitle) = describe(m)
            let account = m["accountID"].int ?? 0
            return PlayHistoryItem(id: m["historyKey"].string ?? UUID().uuidString,
                                   user: names[account] ?? (account == 1 ? "Owner" : "User \(account)"),
                                   title: title, subtitle: subtitle, viewedAt: Date(timeIntervalSince1970: viewed),
                                   poster: poster(m))
        }
    }
}

// MARK: - Sonarr / Radarr

nonisolated enum ArrClient {
    struct QueueEntry: Sendable {
        var item: DownloadItem
        /// Torrent hash or NZBGet ID, to match the download client's entry.
        var downloadID: String?
        var clientName: String?
    }

    static func request(_ endpoint: ServiceEndpoint, _ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: endpoint.url.absoluteString + path)!)
        request.setValue(endpoint.apiKey, forHTTPHeaderField: "X-Api-Key")
        return request
    }

    static func status(_ endpoint: ServiceEndpoint) async throws -> (version: String?, warnings: [String]) {
        let status = JSON(try await MediaHTTP.json(request(endpoint, "/api/v3/system/status")))
        let health = (try? await MediaHTTP.json(request(endpoint, "/api/v3/health"))).map(JSON.init)
        let warnings = health?.array.compactMap { $0["message"].string } ?? []
        return (status["version"].string, warnings)
    }

    static func queue(_ endpoint: ServiceEndpoint) async throws -> [QueueEntry] {
        let include = endpoint.kind == .sonarr ? "includeSeries=true&includeEpisode=true" : "includeMovie=true"
        let body = JSON(try await MediaHTTP.json(request(endpoint, "/api/v3/queue?page=1&pageSize=100&\(include)")))
        return body["records"].array.map { entry(from: $0, kind: endpoint.kind) }
    }

    static func entry(from r: JSON, kind: ServiceKind) -> QueueEntry {
        var title = r["title"].string ?? "Unknown"
        if kind == .sonarr, let show = r["series"]["title"].string {
            var parts = [show]
            if let s = r["episode"]["seasonNumber"].int, let e = r["episode"]["episodeNumber"].int {
                parts.append(String(format: "S%02dE%02d", s, e))
            }
            if let name = r["episode"]["title"].string { parts.append(name) }
            title = parts.joined(separator: " · ")
        } else if kind == .radarr, let movie = r["movie"]["title"].string {
            title = r["movie"]["year"].int.map { "\(movie) (\($0))" } ?? movie
        }
        let size = r["size"].double ?? 0
        let left = r["sizeleft"].double ?? 0
        let messages = r["statusMessages"].array.flatMap { $0["messages"].array.compactMap(\.string) }
        let errorMessage = r["errorMessage"].string
        let state: DownloadItem.State
        switch (r["trackedDownloadState"].string, r["trackedDownloadStatus"].string, r["status"].string) {
        case (_, _, "failed"), ("failed", _, _), ("failedPending", _, _): state = .failed
        case ("importPending", _, _), ("importing", _, _), ("importBlocked", _, _): state = messages.isEmpty ? .importing : .warning
        case (_, "warning", _), (_, "error", _): state = .warning
        case (_, _, "paused"): state = .paused
        case (_, _, "queued"), (_, _, "delay"): state = .queued
        default: state = .downloading
        }
        return QueueEntry(
            item: DownloadItem(
                id: "\(kind.rawValue)-\(r["id"].string ?? UUID().uuidString)",
                title: title, releaseName: r["title"].string, client: kind, requestedBy: kind, state: state,
                progress: size > 0 ? max(0, min(1, 1 - left / size)) : 0,
                size: UInt64(max(0, size)), remaining: UInt64(max(0, left)), rate: 0,
                eta: parseTimeLeft(r["timeleft"].string),
                message: errorMessage ?? messages.first,
                poster: (r[kind == .sonarr ? "seriesId" : "movieId"].int).map { "\(kind.rawValue)/\($0)" }),
            downloadID: r["downloadId"].string?.lowercased(),
            clientName: r["downloadClient"].string)
    }

    /// "01:02:03" or "1.02:03:04" (days.hours:minutes:seconds)
    static func parseTimeLeft(_ text: String?) -> TimeInterval? {
        guard let text, !text.isEmpty else { return nil }
        var days = 0.0
        var rest = Substring(text)
        if let dot = rest.firstIndex(of: "."), let colon = rest.firstIndex(of: ":"), dot < colon {
            days = Double(rest[..<dot]) ?? 0
            rest = rest[rest.index(after: dot)...]
        }
        let parts = rest.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        return days * 86_400 + parts[0] * 3_600 + parts[1] * 60 + parts[2]
    }
}

// MARK: - Transmission

nonisolated final class TransmissionClient: @unchecked Sendable {
    private let lock = NSLock()
    private var sessionID: String?

    struct Result: Sendable {
        var items: [DownloadItem]
        var hashes: [String: String] // hash -> item id
        var stats: DownloadClientStats
        var version: String?
    }

    func fetch(_ endpoint: ServiceEndpoint) async throws -> Result {
        let fields = ["id", "name", "hashString", "status", "percentDone", "rateDownload", "rateUpload", "eta",
                      "totalSize", "leftUntilDone", "error", "errorString", "peersSendingToUs"]
        let torrents = try await call(endpoint, method: "torrent-get", arguments: ["fields": fields])
        let session = try? await call(endpoint, method: "session-get", arguments: ["fields": ["version"]])
        var items: [DownloadItem] = []
        var hashes: [String: String] = [:]
        var down = 0.0, up = 0.0, seeding = 0
        for t in torrents["torrents"].array {
            let status = t["status"].int ?? 0
            let rateDown = t["rateDownload"].double ?? 0
            down += rateDown
            up += t["rateUpload"].double ?? 0
            let left = t["leftUntilDone"].double ?? 0
            if status >= 5 || (left <= 0 && status == 0) { seeding += status >= 5 ? 1 : 0; continue }
            var state: DownloadItem.State
            switch status {
            case 0: state = .paused
            case 1, 3: state = .queued
            case 2: state = .importing // verifying local data
            default: state = rateDown == 0 && (t["peersSendingToUs"].int ?? 0) == 0 ? .stalled : .downloading
            }
            let errorText = t["errorString"].string.flatMap { $0.isEmpty ? nil : $0 }
            if (t["error"].int ?? 0) != 0 { state = .warning }
            let id = "transmission-\(t["id"].string ?? "?")"
            let eta = t["eta"].double ?? -1
            items.append(DownloadItem(
                id: id, title: t["name"].string ?? "Torrent", releaseName: t["name"].string, client: .transmission,
                requestedBy: nil, state: state, progress: t["percentDone"].double ?? 0,
                size: UInt64(max(0, t["totalSize"].double ?? 0)), remaining: UInt64(max(0, left)),
                rate: rateDown, eta: eta >= 0 ? eta : nil, message: errorText))
            if let hash = t["hashString"].string { hashes[hash.lowercased()] = id }
        }
        return Result(items: items, hashes: hashes,
                      stats: DownloadClientStats(kind: .transmission, downloadRate: down, uploadRate: up, seeding: seeding),
                      version: session?["version"].string.map { String($0.prefix(while: { $0 != " " })) })
    }

    private func call(_ endpoint: ServiceEndpoint, method: String, arguments: [String: Any]) async throws -> JSON {
        var url = endpoint.url
        if !url.path.hasSuffix("/rpc") { url.append(path: "transmission/rpc") }
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: ["method": method, "arguments": arguments])
            if let id = lock.withLock({ sessionID }) { request.setValue(id, forHTTPHeaderField: "X-Transmission-Session-Id") }
            if let user = endpoint.username, let pass = endpoint.password {
                request.setValue("Basic " + Data("\(user):\(pass)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await MediaHTTP.session.data(for: request)
            let http = response as? HTTPURLResponse
            // Transmission's CSRF guard: retry with the session ID it hands back.
            if http?.statusCode == 409, attempt == 0, let id = http?.value(forHTTPHeaderField: "X-Transmission-Session-Id") {
                lock.withLock { sessionID = id }
                continue
            }
            if http?.statusCode == 401 || http?.statusCode == 403 { throw MediaHTTP.Failure.unauthorized }
            guard http?.statusCode == 200 else { throw MediaHTTP.Failure.status(http?.statusCode ?? 0) }
            let body = JSON(try JSONSerialization.jsonObject(with: data))
            guard body["result"].string == "success" else { throw MediaHTTP.Failure.badResponse }
            return body["arguments"]
        }
        throw MediaHTTP.Failure.badResponse
    }
}

// MARK: - NZBGet

nonisolated enum NZBGetClient {
    struct Result: Sendable {
        var items: [DownloadItem]
        var ids: [String: String] // NZBID -> item id
        var stats: DownloadClientStats
        var version: String?
    }

    static func fetch(_ endpoint: ServiceEndpoint) async throws -> Result {
        let status = try await call(endpoint, "status")
        let groups = try await call(endpoint, "listgroups")
        let version = try? await call(endpoint, "version")
        let rate = status["DownloadRate"].double ?? 0
        let paused = status["DownloadPaused"].bool ?? false
        var items: [DownloadItem] = []
        var ids: [String: String] = [:]
        for g in groups.array {
            let total = (g["FileSizeMB"].double ?? 0) * 1_048_576
            let left = (g["RemainingSizeMB"].double ?? 0) * 1_048_576
            let raw = g["Status"].string ?? ""
            let state: DownloadItem.State
            switch raw {
            case "DOWNLOADING", "FETCHING": state = paused ? .paused : .downloading
            case "QUEUED": state = paused ? .paused : .queued
            case "PAUSED": state = .paused
            default: state = raw.hasPrefix("FAILURE") ? .failed : .importing
            }
            let id = "nzbget-\(g["NZBID"].string ?? "?")"
            let itemRate = state == .downloading ? rate : 0
            items.append(DownloadItem(
                id: id, title: g["NZBName"].string ?? "NZB", releaseName: g["NZBName"].string, client: .nzbget,
                requestedBy: nil, state: state, progress: total > 0 ? max(0, min(1, 1 - left / total)) : 0,
                size: UInt64(total), remaining: UInt64(left), rate: itemRate,
                eta: itemRate > 0 ? left / itemRate : nil,
                message: state == .importing ? raw.replacingOccurrences(of: "_", with: " ").capitalized : nil))
            if let nzbID = g["NZBID"].string { ids[nzbID] = id }
        }
        // NZBGet reports one overall rate; give it to the first active item only.
        var seen = false
        for i in items.indices where items[i].state == .downloading {
            if seen { items[i].rate = 0; items[i].eta = nil }
            seen = true
        }
        return Result(items: items, ids: ids,
                      stats: DownloadClientStats(kind: .nzbget, downloadRate: rate, uploadRate: 0),
                      version: version?.string)
    }

    private static func call(_ endpoint: ServiceEndpoint, _ method: String) async throws -> JSON {
        var request = URLRequest(url: endpoint.url.appending(path: "jsonrpc"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["method": method, "params": [Any](), "id": 1])
        if let user = endpoint.username, let pass = endpoint.password {
            request.setValue("Basic " + Data("\(user):\(pass)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        }
        let body = JSON(try await MediaHTTP.json(request))
        return body["result"]
    }
}
