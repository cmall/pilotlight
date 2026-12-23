import Foundation

/// How to reach one media app and authenticate to it.
nonisolated struct ServiceEndpoint: Sendable, Equatable {
    var kind: ServiceKind
    var url: URL
    var apiKey: String?
    var username: String?
    var password: String?
    /// Where the credentials came from, for the settings screen.
    var source: String
}

/// What the user typed in Settings for a service on this Mac.
nonisolated struct ServiceOverride: Codable, Sendable, Equatable {
    var url: String = ""
    var username: String = ""
    var disabled = false
}

/// Finds media apps on this Mac and, where possible, their credentials, so
/// most setups need no typing at all:
/// - Plex: the server's own token from its preferences file.
/// - Sonarr/Radarr: the API key from config.xml, either in ~/.config or in
///   the folder a Docker container mounts as /config.
/// - Transmission/NZBGet: Docker env vars or nzbget.conf, else Settings.
nonisolated enum ServiceDiscovery {
    struct ContainerHints: Sendable {
        var port: Int?
        var configDir: String?
        var env: [String: String] = [:]
    }

    static func discover(overrides: [ServiceKind: ServiceOverride], secrets: [ServiceKind: String]) async -> [ServiceEndpoint] {
        let hints = dockerHints()
        var found: [ServiceEndpoint] = []
        for kind in ServiceKind.allCases {
            let override = overrides[kind] ?? ServiceOverride()
            if override.disabled { continue }
            let hint = hints[kind]
            var candidates: [URL] = []
            if let url = URL(string: override.url.trimmingCharacters(in: .whitespaces)), url.host != nil {
                candidates.append(url)
            }
            let port = hint?.port ?? kind.defaultPort
            candidates.append(URL(string: "http://127.0.0.1:\(port)")!)
            if hint?.port != nil, port != kind.defaultPort {
                candidates.append(URL(string: "http://127.0.0.1:\(kind.defaultPort)")!)
            }

            var reachable: URL?
            for url in candidates where await isListening(url) { reachable = url; break }
            guard let url = reachable else {
                if !override.url.isEmpty {
                    found.append(ServiceEndpoint(kind: kind, url: candidates[0], source: "Settings"))
                }
                continue
            }

            var endpoint = ServiceEndpoint(kind: kind, url: url, source: "Not found")
            if let secret = secrets[kind], !secret.isEmpty {
                endpoint.source = "Settings"
                switch kind.credential {
                case .password:
                    endpoint.username = override.username
                    endpoint.password = secret
                case .apiKey, .token:
                    endpoint.apiKey = secret
                }
            } else {
                autoCredentials(kind: kind, hint: hint, into: &endpoint)
            }
            found.append(endpoint)
        }
        return found
    }

    private static func autoCredentials(kind: ServiceKind, hint: ContainerHints?, into endpoint: inout ServiceEndpoint) {
        let home = realHome()
        switch kind {
        case .plex:
            let plist = "\(home)/Library/Preferences/com.plexapp.plexmediaserver.plist"
            if let prefs = NSDictionary(contentsOfFile: plist), let token = prefs["PlexOnlineToken"] as? String {
                endpoint.apiKey = token
                endpoint.source = "Plex Media Server's preferences"
            } else if let dir = hint?.configDir,
                      let xml = try? String(contentsOfFile: "\(dir)/Library/Application Support/Plex Media Server/Preferences.xml", encoding: .utf8),
                      let token = attribute("PlexOnlineToken", in: xml) {
                endpoint.apiKey = token
                endpoint.source = "Plex container's Preferences.xml"
            }
        case .sonarr, .radarr:
            let folder = kind == .sonarr ? "Sonarr" : "Radarr"
            let paths = [hint?.configDir.map { "\($0)/config.xml" }, "\(home)/.config/\(folder)/config.xml"].compactMap { $0 }
            for path in paths {
                guard let xml = try? String(contentsOfFile: path, encoding: .utf8), let key = element("ApiKey", in: xml) else { continue }
                endpoint.apiKey = key
                endpoint.source = path.hasPrefix(home + "/.config") ? "~/.config/\(folder)/config.xml" : "Docker container config"
                // Sonarr/Radarr may live under a URL base like /sonarr.
                if let base = element("UrlBase", in: xml), !base.isEmpty, endpoint.url.path.isEmpty || endpoint.url.path == "/" {
                    endpoint.url.append(path: base)
                }
                break
            }
        case .transmission:
            let env = hint?.env ?? [:]
            if let user = env["USER"] ?? env["TRANSMISSION_RPC_USERNAME"],
               let pass = env["PASS"] ?? env["TRANSMISSION_RPC_PASSWORD"] {
                endpoint.username = user
                endpoint.password = pass
                endpoint.source = "Docker container environment"
            } else {
                endpoint.source = "No password"
            }
        case .nzbget:
            let env = hint?.env ?? [:]
            if let user = env["NZBGET_USER"], let pass = env["NZBGET_PASS"] {
                endpoint.username = user
                endpoint.password = pass
                endpoint.source = "Docker container environment"
            } else if let dir = hint?.configDir,
                      let conf = try? String(contentsOfFile: "\(dir)/nzbget.conf", encoding: .utf8),
                      let user = confValue("ControlUsername", in: conf), let pass = confValue("ControlPassword", in: conf) {
                endpoint.username = user
                endpoint.password = pass
                endpoint.source = "nzbget.conf"
            } else if let conf = try? String(contentsOfFile: "\(home)/Library/Application Support/NZBGet/nzbget.conf", encoding: .utf8),
                      let user = confValue("ControlUsername", in: conf), let pass = confValue("ControlPassword", in: conf) {
                endpoint.username = user
                endpoint.password = pass
                endpoint.source = "nzbget.conf"
            } else {
                endpoint.username = "nzbget"
                endpoint.password = "tegbzn6789" // NZBGet's out-of-the-box login
                endpoint.source = "NZBGet's default login"
            }
        }
    }

    // MARK: Docker

    /// Container port mappings, config folders and environment for media apps
    /// running in Docker, matched by image name.
    static func dockerHints() -> [ServiceKind: ContainerHints] {
        #if APPSTORE
        return [:]
        #else
        guard let socket = DockerMonitor.findSocket(),
              let list = try? DockerMonitor.get("/containers/json", socket: socket) as? [[String: Any]] else { return [:] }
        var hints: [ServiceKind: ContainerHints] = [:]
        for item in list {
            let image = (item["Image"] as? String ?? "").lowercased()
            guard let kind = ServiceKind.allCases.first(where: { image.contains($0.rawValue) }), hints[kind] == nil,
                  let id = item["Id"] as? String else { continue }
            var hint = ContainerHints()
            for case let port as [String: Any] in (item["Ports"] as? [Any]) ?? [] {
                if (port["PrivatePort"] as? Int) == kind.defaultPort, let published = port["PublicPort"] as? Int {
                    hint.port = published
                }
            }
            if let detail = try? DockerMonitor.get("/containers/\(id)/json", socket: socket) as? [String: Any] {
                for case let mount as [String: Any] in (detail["Mounts"] as? [Any]) ?? [] {
                    if (mount["Destination"] as? String) == "/config", let source = mount["Source"] as? String,
                       FileManager.default.fileExists(atPath: source) {
                        hint.configDir = source
                    }
                }
                let env = ((detail["Config"] as? [String: Any])?["Env"] as? [String]) ?? []
                for entry in env {
                    let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2 { hint.env[parts[0]] = parts[1] }
                }
                // Host networking: the app answers on its own port.
                if hint.port == nil, ((detail["HostConfig"] as? [String: Any])?["NetworkMode"] as? String) == "host" {
                    hint.port = kind.defaultPort
                }
            }
            hints[kind] = hint
        }
        return hints
        #endif
    }

    // MARK: Helpers

    static func isListening(_ url: URL) async -> Bool {
        // GET, not HEAD: Transmission's web server never answers HEAD.
        let request = URLRequest(url: url, timeoutInterval: 3)
        do {
            _ = try await MediaHTTP.session.data(for: request)
            return true // any HTTP answer, even 401/404, means something's there
        } catch {
            return false
        }
    }

    static func element(_ name: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(name)>"), let end = xml.range(of: "</\(name)>", range: start.upperBound..<xml.endIndex) else { return nil }
        let value = xml[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func attribute(_ name: String, in xml: String) -> String? {
        guard let start = xml.range(of: "\(name)=\"") else { return nil }
        guard let end = xml[start.upperBound...].firstIndex(of: "\"") else { return nil }
        let value = String(xml[start.upperBound..<end])
        return value.isEmpty ? nil : value
    }

    static func confValue(_ name: String, in conf: String) -> String? {
        for line in conf.split(whereSeparator: \.isNewline) where line.hasPrefix("\(name)=") {
            let value = String(line.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func realHome() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }
}
