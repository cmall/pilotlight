import Foundation

/// Detects restarts of this Mac and classifies them.
///
/// The app records the boot time it last ran under, a periodic "still alive"
/// timestamp, and whether it saw an orderly shutdown (NSWorkspace's
/// will-power-off notification) or was quit. When it launches under a new boot
/// time it can tell a normal restart from one where the Mac went down without
/// warning (kernel panic, power loss, watchdog reset, forced restart).
final class RestartTracker {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    private struct State: Codable {
        var bootTime: Date
        var lastAlive: Date
        var appQuit: Bool
        var poweringOff: Bool
        /// Missing in what versions before 1.8 saved.
        var bootID: String?
    }

    static let maxEvents = 50

    private(set) var events: [HostEvent] = []
    private var state: State
    private let stateURL: URL
    private let eventsURL: URL

    init(directory: URL = RestartTracker.defaultDirectory,
         currentBoot: Date = SystemInfo.bootTime(),
         bootID: String? = SystemInfo.bootID(),
         shutdownWasRecorded: (Date, Date) -> Bool = SystemInfo.shutdownWasRecorded,
         shutdownReason: @autoclosure () -> String? = SystemInfo.shutdownReason(),
         now: Date = Date()) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        stateURL = directory.appendingPathComponent("agent-state.json")
        eventsURL = directory.appendingPathComponent("restart-events.json")

        let decoder = JSONDecoder()
        events = (try? decoder.decode([HostEvent].self, from: Data(contentsOf: eventsURL))) ?? []
        let previous = try? decoder.decode(State.self, from: Data(contentsOf: stateURL))

        state = State(bootTime: currentBoot, lastAlive: now, appQuit: false, poweringOff: false, bootID: bootID)

        // The boot time moves when the clock is corrected; the ID doesn't.
        let restarted = previous.map { old in
            if let before = old.bootID, let bootID { return before != bootID }
            return abs(old.bootTime.timeIntervalSince(currentBoot)) > 30
        } ?? false
        if var previous, restarted {
            // Shut down from the login window or the command line, which apps aren't told about.
            if !previous.poweringOff, shutdownWasRecorded(previous.lastAlive.addingTimeInterval(-5), currentBoot) { previous.poweringOff = true }
            events.append(Self.classify(previous: previous, currentBoot: currentBoot, reason: shutdownReason()))
            if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
            saveEvents()
        }
        saveState()
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pilotlight", isDirectory: true)
    }

    /// Call periodically so a later crash report can say when the Mac was last seen alive.
    func heartbeat(now: Date = Date()) {
        state.lastAlive = now
        saveState()
    }

    func markPoweringOff() {
        state.poweringOff = true
        state.lastAlive = Date()
        saveState()
    }

    func markAppQuit() {
        state.appQuit = true
        state.lastAlive = Date()
        saveState()
    }

    private static func classify(previous: State, currentBoot: Date, reason: String?) -> HostEvent {
        let kind: HostEvent.Kind
        var detail: String
        if previous.poweringOff {
            kind = .cleanRestart
            detail = "Restarted or shut down normally."
        } else if previous.appQuit {
            kind = .restartUnknown
            detail = "Pilotlight wasn't running when this Mac went down, so it can't tell whether the shutdown was normal."
        } else {
            kind = .unexpectedRestart
            detail = "This Mac went down without a normal shutdown: a kernel panic, power loss, watchdog reset or forced restart."
        }
        if let reason, !reason.isEmpty {
            detail += " Hardware-reported cause: \(reason)."
        }
        return HostEvent(date: currentBoot, downSince: previous.lastAlive, kind: kind, detail: detail)
    }

    private func saveState() {
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    private func saveEvents() {
        if let data = try? JSONEncoder().encode(events) {
            try? data.write(to: eventsURL, options: .atomic)
        }
    }
}
