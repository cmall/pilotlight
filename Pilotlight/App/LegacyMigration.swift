import Foundation

/// Pilotlight used to be called Pulsewatch (bundle ID com.example.pulsewatch),
/// and its first builds were sandboxed. On first launch, import the old
/// settings and restart history so this Mac keeps its identity: with a new
/// agent ID, other monitors would see a new Mac and report the old one down.
nonisolated enum LegacyMigration {
    static let doneKey = "migratedFromPulsewatch"
    static let legacyBundleID = "com.example.pulsewatch"

    static func runIfNeeded(defaults: UserDefaults = .standard, fileManager: FileManager = .default) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }

        let library = realHome().appending(path: "Library")
        let container = library.appending(path: "Containers/\(legacyBundleID)/Data/Library")
        // Newest first: the unsandboxed build, then the sandboxed one.
        let roots: [URL]
        #if APPSTORE
        roots = [container]
        #else
        roots = [library, container]
        #endif

        if defaults.string(forKey: "networkKey") == nil {
            for root in roots {
                let plist = root.appending(path: "Preferences/\(legacyBundleID).plist")
                guard let old = NSDictionary(contentsOf: plist) as? [String: Any], old["networkKey"] != nil else { continue }
                for (key, value) in old where !key.hasPrefix("NS") && !key.hasPrefix("SU") && key != "migratedFromSandboxContainer" {
                    defaults.set(value, forKey: key)
                }
                NSLog("Pilotlight: imported \(old.count) settings from Pulsewatch")
                break
            }
        }

        let newSupport = (try? fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true))?
            .appending(path: "Pilotlight")
        guard let newSupport else { return }
        try? fileManager.createDirectory(at: newSupport, withIntermediateDirectories: true)
        for root in roots {
            let oldSupport = root.appending(path: "Application Support/Pulsewatch")
            guard let files = try? fileManager.contentsOfDirectory(atPath: oldSupport.path) else { continue }
            for file in files where !fileManager.fileExists(atPath: newSupport.appending(path: file).path) {
                try? fileManager.copyItem(at: oldSupport.appending(path: file), to: newSupport.appending(path: file))
            }
        }
    }

    private static func realHome() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
}
