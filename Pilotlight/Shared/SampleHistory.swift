import Foundation

/// Two-tier ring buffer: full-resolution samples for the last hour and
/// one-minute averages for the last day.
nonisolated struct SampleHistory: Sendable {
    static let fineCapacity = 1_800      // 1 h at 2 s
    static let coarseCapacity = 1_440    // 24 h at 1 min

    private(set) var fine: [Sample] = []
    private(set) var coarse: [Sample] = []
    private var bucket: [Sample] = []
    private var bucketMinute: Int?

    var isEmpty: Bool { fine.isEmpty && coarse.isEmpty }

    mutating func append(_ sample: Sample) {
        fine.append(sample)
        if fine.count > Self.fineCapacity { fine.removeFirst(fine.count - Self.fineCapacity) }

        let minute = Int(sample.t.timeIntervalSince1970 / 60)
        if let current = bucketMinute, current != minute, !bucket.isEmpty {
            coarse.append(Sample.average(bucket))
            if coarse.count > Self.coarseCapacity { coarse.removeFirst(coarse.count - Self.coarseCapacity) }
            bucket.removeAll(keepingCapacity: true)
        }
        bucketMinute = minute
        bucket.append(sample)
    }

    mutating func replace(fine: [Sample], coarse: [Sample]) {
        self.fine = Array(fine.suffix(Self.fineCapacity))
        self.coarse = Array(coarse.suffix(Self.coarseCapacity))
        bucket = []
        bucketMinute = nil
    }

    /// Samples covering the last `range` seconds, split into contiguous
    /// segments (so charts don't draw lines across outages) and averaged down
    /// to roughly `maxPoints`.
    func plot(range: TimeInterval, now: Date, maxPoints: Int = 300) -> [PlotPoint] {
        let start = now.addingTimeInterval(-range)
        var points: [Sample]
        if range <= 3_600 {
            points = fine.filter { $0.t >= start }
        } else {
            let fineStart = fine.first?.t ?? now
            points = coarse.filter { $0.t >= start && $0.t < fineStart } + fine.filter { $0.t >= start }
        }
        guard !points.isEmpty else { return [] }

        let gapThreshold: TimeInterval = range <= 3_600 ? 15 : 180
        let bucketWidth = max(range / Double(maxPoints), 1)

        var result: [PlotPoint] = []
        result.reserveCapacity(min(points.count, maxPoints + 16))
        var segment = 0
        var pending: [Sample] = []
        var pendingBucket = Int.min
        var previous: Date?

        func flush() {
            guard !pending.isEmpty else { return }
            result.append(PlotPoint(sample: Sample.average(pending), segment: segment))
            pending.removeAll(keepingCapacity: true)
        }

        for s in points {
            if let previous, s.t.timeIntervalSince(previous) > gapThreshold {
                flush()
                segment += 1
            }
            let b = Int(s.t.timeIntervalSince1970 / bucketWidth)
            if b != pendingBucket { flush(); pendingBucket = b }
            pending.append(s)
            previous = s.t
        }
        flush()
        return result
    }
}

nonisolated struct PlotPoint: Sendable, Identifiable {
    let sample: Sample
    let segment: Int
    var id: Date { sample.t }
    var t: Date { sample.t }
}
