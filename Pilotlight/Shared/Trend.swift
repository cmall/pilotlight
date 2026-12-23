import Foundation

/// The last hour in a few dozen points: enough for a widget's sparkline.
nonisolated struct Trend: Codable, Sendable, Equatable {
    var end: Date
    var interval: TimeInterval
    /// Fraction of CPU capacity; nil where there's no data.
    var cpu: [Double?]
    /// Bytes used.
    var memory: [Double?]
    /// Bytes per second, both directions.
    var network: [Double?]

    init(_ history: SampleHistory, now: Date = Date(), points: Int = 40) {
        let span: TimeInterval = 3_600
        let interval = span / Double(points)
        let start = now.addingTimeInterval(-span)
        var buckets = [[Sample]](repeating: [], count: points)
        for sample in history.fine where sample.t > start && sample.t <= now {
            buckets[min(points - 1, Int(sample.t.timeIntervalSince(start) / interval))].append(sample)
        }
        let means = buckets.map { $0.isEmpty ? nil : Sample.average($0) }
        end = now
        self.interval = interval
        // Rounded: a sparkline needs three digits, not seventeen.
        cpu = means.map { $0.map { ($0.cpuTotal * 1000).rounded() / 1000 } }
        memory = means.map { $0.map { Double($0.memUsed) } }
        network = means.map { $0.map { ($0.netIn + $0.netOut).rounded() } }
    }
}
