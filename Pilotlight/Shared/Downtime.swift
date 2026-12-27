import Foundation

/// A stretch when a machine couldn't be reached, and what turned out to be
/// behind it. Nobody can tell a dead machine from a dead network while it
/// lasts; once the machine is back, its own records settle it.
nonisolated struct Downtime: Codable, Sendable, Equatable, Identifiable {
    enum Cause: String, Codable, Sendable {
        /// It hasn't come back yet.
        case ongoing
        case shutDown, crashed
        /// It restarted, but nobody saw how.
        case restarted
        /// It was on and working all along.
        case network
        /// It was on, but Pilotlight wasn't running there.
        case appStopped
        /// It didn't restart, yet recorded nothing: asleep or frozen.
        case asleep
        /// It didn't restart; that's all we know.
        case stayedOn
    }

    var id = UUID()
    /// When we last heard from it.
    var start: Date
    var end: Date?
    var cause = Cause.ongoing
    var detail = ""

    var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }

    var title: String {
        switch cause {
        case .ongoing: "Can't be reached"
        case .shutDown: "Shut down or restarted normally"
        case .crashed: "Crashed or lost power"
        case .restarted: "Restarted"
        case .network: "Network problem"
        case .appStopped: "Pilotlight wasn't running"
        case .asleep: "Asleep or frozen"
        case .stayedOn: "Unreachable, but stayed on"
        }
    }

    /// What a machine that's back can tell about the time it was gone.
    struct Evidence {
        /// It restarted meanwhile: when it started again, by its own clock.
        var newBoot: Date?
        /// Its own account of that restart.
        var event: HostEvent?
        /// It said it was going to sleep.
        var saidAsleep = false
        var history = SampleHistory()
        var internet: InternetHealth?
    }

    mutating func resolve(end: Date, evidence: Evidence) {
        self.end = end
        if let boot = evidence.newBoot {
            resolve(boot: boot, end: end, event: evidence.event)
        } else if evidence.saidAsleep {
            cause = .asleep
            detail = "It went to sleep."
        } else {
            resolveWithoutRestart(end: end, evidence)
        }
    }

    private mutating func resolve(boot: Date, end: Date, event: HostEvent?) {
        switch event?.kind {
        case .cleanRestart: cause = .shutDown
        case .unexpectedRestart: cause = .crashed
        case .restartUnknown, nil: cause = .restarted
        }
        let off = event?.downSince ?? start
        // A Raspberry Pi has no clock of its own; older agents report nonsense until it's set.
        if boot >= off, boot <= end.addingTimeInterval(60) {
            detail = "It was off for \(Format.duration(boot.timeIntervalSince(off))), from \(Format.time(off)) to \(Format.time(boot))."
            if off.timeIntervalSince(start) > 180 {
                detail += " It was still running for \(Format.duration(off.timeIntervalSince(start))) after we lost touch, so its network went first."
            }
            if end.timeIntervalSince(boot) > 300 { detail += " It couldn't be reached until \(Format.time(end))." }
        }
        if let more = event?.detail, !more.isEmpty { detail += (detail.isEmpty ? "" : " ") + more }
        if detail.isEmpty { detail = "It restarted while it was out of reach." }
    }

    private mutating func resolveWithoutRestart(end: Date, _ evidence: Evidence) {
        let times = (evidence.history.coarse + evidence.history.fine).map(\.t).sorted()
        guard let oldest = times.first else {
            cause = .stayedOn
            detail = "It didn't restart. The network, or sleep, is the likely reason."
            return
        }
        // History goes back a day; judge by the part it covers.
        let from = max(start, end.addingTimeInterval(-86_000))
        let recorded = Set(times.filter { $0 > from && $0 < end }.map { Int($0.timeIntervalSince1970 / 60) })
        let minutes = Set(stride(from: from.timeIntervalSince1970, to: end.timeIntervalSince1970, by: 30).map { Int($0 / 60) })
        let coverage = minutes.isEmpty ? 1 : Double(recorded.count) / Double(minutes.count)

        if coverage >= 0.7 {
            cause = .network
            detail = "It stayed on and kept recording the whole time. " + Self.networkSide(from, end, evidence.internet)
        } else if oldest > from.addingTimeInterval(60) {
            cause = .appStopped
            detail = "The machine didn't restart, but Pilotlight only started there again at \(Format.time(oldest))."
        } else {
            cause = .asleep
            detail = "It didn't restart, but it recorded nothing for \(Format.duration((1 - coverage) * end.timeIntervalSince(from))): it was asleep or frozen."
        }
    }

    /// Whose network? Its own checks of the internet say.
    private static func networkSide(_ start: Date, _ end: Date, _ internet: InternetHealth?) -> String {
        guard let internet else { return "The network between you was the problem." }
        if let outage = internet.outages.last(where: { $0.start < end && ($0.end ?? end) > start }) {
            return "Its internet connection was down from \(Format.time(outage.start)) to \(Format.time(outage.end ?? end))."
        }
        let checks = internet.latency.filter { $0.t > start && $0.t < end }
        if checks.isEmpty { return "The network between you was the problem." }
        if checks.contains(where: { $0.ms == nil }) { return "It lost its own network connection for a while (Wi-Fi, cable or router)." }
        return "Its internet kept working, so the break was in between: this device's own network, or Tailscale."
    }
}
