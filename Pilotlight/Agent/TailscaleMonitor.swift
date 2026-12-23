import Foundation

/// Asks the Tailscale app's own command-line tool how it's doing.
nonisolated enum TailscaleMonitor {
    private static let tools = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale",
    ]

    static func read() async -> TailscaleStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: readNow()) }
        }
    }

    static func readNow() -> TailscaleStatus {
        #if !APPSTORE
        if let tool = tools.first(where: FileManager.default.isExecutableFile), let data = run(tool),
           let status = TailscaleStatus.parse(data) { return status }
        #endif
        // No tool, or the sandbox won't let us run it: go by the network interface.
        if let address = LocalAddresses.tailscale().first { return TailscaleStatus(state: .connected, address: address) }
        let installed = tools.contains { FileManager.default.fileExists(atPath: $0) }
        return TailscaleStatus(state: installed ? .stopped : .notInstalled)
    }

    /// Opens the app if it isn't running, then does what its Connect button does.
    static func restart() async {
        #if !APPSTORE
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                if FileManager.default.fileExists(atPath: "/Applications/Tailscale.app") {
                    _ = run("/usr/bin/open", ["-g", "-j", "-a", "/Applications/Tailscale.app"])
                    Thread.sleep(forTimeInterval: 10)
                }
                if let tool = tools.first(where: FileManager.default.isExecutableFile) { _ = run(tool, ["up"], timeout: 20) }
                continuation.resume()
            }
        }
        #endif
    }

    private static func run(_ tool: String, _ arguments: [String] = ["status", "--json", "--peers=false"], timeout: TimeInterval = 8) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        // The app's main binary doubles as the tool; make sure it doesn't open the app.
        process.environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let deadline = DispatchWorkItem { process.terminate() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return data
    }
}
