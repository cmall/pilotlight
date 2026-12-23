import SwiftUI

extension EnvironmentValues {
    /// False while the window is covered or minimised, so nothing redraws for nobody.
    @Entry var isOnScreen = true
}

/// Redraws its content on a slow clock instead of with every sample.
struct LiveView<Content: View>: View {
    @Environment(\.isOnScreen) private var isOnScreen
    var every: TimeInterval = 5
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        let step = isOnScreen ? every : 3_600
        // All of them tick together, so the window is redrawn once, not once each.
        let start = (Date().timeIntervalSinceReferenceDate / step).rounded(.down) * step
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: start), by: step)) { content($0.date) }
    }
}

struct ChartSeries: Identifiable {
    let name: String
    let color: Color
    let value: (Sample) -> Double
    var id: String { name }
}

/// One metric over time. Drawn by hand in a Canvas: a fraction of the work of
/// Swift Charts, which matters for something that's open all day.
struct HistoryChart: View {
    let title: String
    let points: [PlotPoint]
    let domain: ClosedRange<Date>
    let series: [ChartSeries]
    /// Filled bands on top of each other, rather than separate lines.
    var stacked = false
    /// The top of the scale; nil fits the data.
    var ceiling: Double?
    let format: (Double) -> String

    @State private var cursor: Date?

    private static let axisHeight: CGFloat = 16

    var body: some View {
        let focus = cursor.flatMap(nearest) ?? points.last
        let top = ceiling ?? Self.niceCeiling(points.flatMap { p in series.map { $0.value(p.sample) } }.max() ?? 1)
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline)
                    Spacer(minLength: 16)
                    legend(focus)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline)
                    legend(focus)
                }
            }
            Canvas { context, size in draw(&context, size, top: top) }
                .overlay { crosshair(focus: cursor == nil ? nil : focus, top: top) }
                .overlay { GeometryReader { geo in tracker(width: geo.size.width) } }
                .frame(height: 150)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(summary)
    }

    private func legend(_ focus: PlotPoint?) -> some View {
        HStack(spacing: 12) {
            ForEach(series) { s in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1.5).fill(s.color).frame(width: 9, height: 3)
                    Text(s.name).foregroundStyle(.secondary)
                    if let focus { Text(format(s.value(focus.sample))).fontWeight(.semibold) }
                }
                .fixedSize()
            }
        }
        .font(.caption)
        .monospacedDigit()
    }

    // MARK: Drawing

    private func x(_ date: Date, _ width: CGFloat) -> CGFloat {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        return CGFloat(date.timeIntervalSince(domain.lowerBound) / span) * width
    }

    private func y(_ value: Double, _ size: CGSize, top: Double) -> CGFloat {
        let height = size.height - Self.axisHeight
        return height - CGFloat(min(1, max(0, value / top))) * (height - 6)
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, top: Double) {
        let base = size.height - Self.axisHeight
        for fraction in [0, 0.5, 1.0] {
            let line = y(top * fraction, size, top: top)
            context.stroke(Path { $0.move(to: .init(x: 0, y: line)); $0.addLine(to: .init(x: size.width, y: line)) },
                           with: .color(.secondary.opacity(fraction == 0 ? 0.35 : 0.14)), lineWidth: 1)
        }
        for tick in ticks(width: size.width) {
            context.draw(Text(tick.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.secondary),
                         at: .init(x: x(tick, size.width), y: size.height), anchor: .bottom)
        }

        for run in segments {
            var floor = run.map { _ in 0.0 }
            for s in series {
                let values = zip(run, floor).map { (stacked ? $1 : 0) + s.value($0.sample) }
                let line = zip(run, values).map { CGPoint(x: x($0.t, size.width), y: y($1, size, top: top)) }
                guard let first = line.first, let last = line.last else { continue }
                var area = Path()
                area.addLines(line)
                if stacked {
                    for (p, value) in zip(run, floor).reversed() { area.addLine(to: .init(x: x(p.t, size.width), y: y(value, size, top: top))) }
                    floor = values
                } else {
                    area.addLine(to: .init(x: last.x, y: base))
                    area.addLine(to: .init(x: first.x, y: base))
                }
                area.closeSubpath()
                context.fill(area, with: .color(s.color.opacity(stacked ? 0.3 : 0.1)))
                if run.count > 1 {
                    context.stroke(Path { $0.addLines(line) }, with: .color(s.color),
                                   style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
            }
        }

        // Last, so the data doesn't hide them.
        for fraction in [0.5, 1.0] {
            context.draw(Text(format(top * fraction)).font(.caption2).foregroundStyle(.secondary),
                         at: .init(x: 2, y: y(top * fraction, size, top: top) + 2), anchor: .topLeading)
        }
    }

    @ViewBuilder
    private func crosshair(focus: PlotPoint?, top: Double) -> some View {
        if let focus {
            GeometryReader { geo in
                let px = x(focus.t, geo.size.width)
                Rectangle().fill(.secondary.opacity(0.5)).frame(width: 1, height: geo.size.height - Self.axisHeight).position(x: px, y: (geo.size.height - Self.axisHeight) / 2)
                ForEach(Array(marks(focus.sample).enumerated()), id: \.offset) { _, mark in
                    Circle().fill(mark.0).frame(width: 8, height: 8)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .position(x: px, y: y(mark.1, geo.size, top: top))
                }
                Text(focus.t.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .fixedSize()
                    .position(x: min(max(px, 28), geo.size.width - 28), y: geo.size.height - 8)
            }
            .allowsHitTesting(false)
        }
    }

    private func marks(_ sample: Sample) -> [(Color, Double)] {
        var sum = 0.0
        return series.map { s in
            sum = (stacked ? sum : 0) + s.value(sample)
            return (s.color, sum)
        }
    }

    @ViewBuilder
    private func tracker(width: CGFloat) -> some View {
        let area = Color.clear.contentShape(Rectangle())
        #if os(macOS)
        area.onContinuousHover { phase in
            if case .active(let point) = phase { cursor = date(at: point.x, width) } else { cursor = nil }
        }
        #else
        // Press and hold, so scrolling the page still works.
        area.gesture(LongPressGesture(minimumDuration: 0.18).sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { if case .second(true, let drag?) = $0 { cursor = date(at: drag.location.x, width) } }
            .onEnded { _ in cursor = nil })
        #endif
    }

    // MARK: Data

    private func date(at px: CGFloat, _ width: CGFloat) -> Date {
        domain.lowerBound.addingTimeInterval(domain.upperBound.timeIntervalSince(domain.lowerBound) * Double(px / max(width, 1)))
    }

    private func nearest(_ date: Date) -> PlotPoint? {
        points.min { abs($0.t.timeIntervalSince(date)) < abs($1.t.timeIntervalSince(date)) }
    }

    private var segments: [ArraySlice<PlotPoint>] {
        points.chunked { $0.segment == $1.segment }
    }

    private func ticks(width: CGFloat) -> [Date] {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        let step = [300, 900, 1_800, 3_600, 7_200, 21_600].first { span / $0 <= Double(max(2, width / 90)) } ?? 21_600
        // Whole steps of local time, not UTC.
        let offset = Double(TimeZone.current.secondsFromGMT(for: domain.upperBound))
        var next = ((domain.lowerBound.timeIntervalSince1970 + offset) / step).rounded(.up) * step - offset
        var result: [Date] = []
        while next <= domain.upperBound.timeIntervalSince1970 {
            let date = Date(timeIntervalSince1970: next)
            let px = x(date, width)
            if px > 26, px < width - 26 { result.append(date) }
            next += step
        }
        return result
    }

    /// 1, 2 or 5 times a power of ten, so the labels are round.
    static func niceCeiling(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 1 }
        let power = pow(10, floor(log10(value)))
        return ([1, 2, 5, 10].first { $0 * power >= value } ?? 10) * power
    }

    private var summary: String {
        guard let last = points.last else { return "No data" }
        return series.map { s in
            let values = points.map { s.value($0.sample) }
            return "\(s.name) now \(format(s.value(last.sample))), highest \(format(values.max() ?? 0))"
        }.joined(separator: "; ")
    }
}

private extension Array {
    func chunked(_ together: (Element, Element) -> Bool) -> [ArraySlice<Element>] {
        guard !isEmpty else { return [] }
        var result: [ArraySlice<Element>] = [], start = 0
        for i in indices.dropFirst() where !together(self[i - 1], self[i]) {
            result.append(self[start..<i])
            start = i
        }
        result.append(self[start...])
        return result
    }
}

/// Compact line for overview cards.
struct Sparkline: View {
    let points: [PlotPoint]
    let domain: ClosedRange<Date>
    let value: (Sample) -> Double
    var maxValue: Double?
    var color: Color = .accentColor

    var body: some View {
        Canvas { context, size in
            let top = maxValue ?? max(points.map { value($0.sample) }.max() ?? 1, 1)
            let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
            for run in points.chunked({ $0.segment == $1.segment }) where run.count > 1 {
                let line = run.map {
                    CGPoint(x: $0.t.timeIntervalSince(domain.lowerBound) / span * size.width,
                            y: 2 + (size.height - 3) * (1 - min(1, value($0.sample) / top)))
                }
                var area = Path()
                area.addLines(line)
                area.addLine(to: .init(x: line.last!.x, y: size.height))
                area.addLine(to: .init(x: line[0].x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(color.opacity(0.14)))
                context.stroke(Path { $0.addLines(line) }, with: .color(color),
                               style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// How full something is.
struct RingGauge: View {
    let title: String
    let fraction: Double?
    let color: Color
    var detail: String?
    var size: CGFloat = 78

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle().stroke(color.opacity(0.16), lineWidth: size * 0.085)
                Circle().trim(from: 0, to: min(1, max(0.004, fraction ?? 0)))
                    .stroke(color, style: StrokeStyle(lineWidth: size * 0.085, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(fraction.map(Format.percent) ?? "—")
                    .font(.system(size: size * 0.24, weight: .semibold)).monospacedDigit()
            }
            .frame(width: size, height: size)
            VStack(spacing: 1) {
                Text(title).font(.caption.weight(.semibold))
                Text(detail ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
