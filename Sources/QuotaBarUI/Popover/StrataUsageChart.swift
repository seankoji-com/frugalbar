import SwiftUI
import QuotaBarCore

enum StrataUsageMetric: String, CaseIterable, Identifiable {
    case tokens = "Tokens"
    case requests = "Requests"
    case cacheRate = "Cache rate"

    var id: String { rawValue }

    /// Tokens and requests are drawn as a stacked area of Qwen4 and DSF
    /// (`QwenStackedAreaChart`) when the export carries the split. This line
    /// chart draws what is left: cache rate, and totals from an older export.
    var tint: Color {
        switch self {
        case .tokens: Theme.primary
        case .requests: Theme.adaptive(light: 0x7741a3, dark: 0xd5a8ff)
        case .cacheRate: Theme.adaptive(light: 0x08766a, dark: 0x73dec9)
        }
    }

    func value(in bucket: StrataUsageReport.Chart.Bucket) -> Double? {
        switch self {
        case .tokens: bucket.tokens.map(Double.init)
        case .requests: Double(bucket.requests)
        case .cacheRate: bucket.cacheRate
        }
    }

    func format(_ value: Double, compact: Bool = false) -> String {
        if self == .cacheRate { return value.formatted(.percent.precision(.fractionLength(0...1))) }
        if compact { return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) }
        return value.formatted(.number.precision(.fractionLength(0)))
    }

    /// "35.9M peak", and "137M peak" from a hundred up: the decimal would push the label
    /// past the card's right-hand column.
    func peakLabel(_ value: Double) -> String {
        guard self != .cacheRate else { return "\(format(value)) peak" }
        var lead = value
        while lead >= 1_000 { lead /= 1_000 }
        let places = lead >= 100 ? 0...0 : 0...1
        return "\(value.formatted(.number.notation(.compactName).precision(.fractionLength(places)))) peak"
    }
}

extension StrataUsageRange {
    /// As drawn in the 25pt rail.
    var shortLabel: String {
        switch self {
        case .hour: "60m"
        case .sixHours: "6h"
        case .day: "24h"
        case .week: "1wk"
        }
    }

    var spoken: String {
        switch self {
        case .hour: "60 minutes"
        case .sixHours: "6 hours"
        case .day: "24 hours"
        case .week: "7 days"
        }
    }
}

extension StrataUsageReport.Chart {
    /// A faint rule at a round clock time, with the time's name when it earns a label.
    struct TimeMark: Equatable {
        /// Share of the chart's width, from its start.
        let position: Double
        let label: String?
    }

    /// Rules and labels sit on the clock, not on the chart's own edges, which fall wherever
    /// the export ended. They read the local time, so a zone at a quarter-hour offset moves
    /// both. The edges themselves carry no rule.
    func timeMarks(calendar: Calendar = .current, locale: Locale = .current) -> [TimeMark] {
        let quarterHour: TimeInterval = 900
        var marks: [TimeMark] = []
        var time = Date(timeIntervalSince1970:
            (start.timeIntervalSince1970 / quarterHour).rounded(.down) * quarterHour + quarterHour)
        while time < end {
            let hour = calendar.component(.hour, from: time)
            let minute = calendar.component(.minute, from: time)
            let (ruled, labelled) = switch range {
            case .hour: (true, minute % 30 == 0)
            case .sixHours: (minute % 30 == 0, minute == 0)
            case .day: (hour % 3 == 0 && minute == 0, true)
            case .week: (hour == 0 && minute == 0, true)
            }
            if ruled {
                marks.append(TimeMark(
                    position: time.timeIntervalSince(start) / range.span,
                    label: labelled ? Self.markLabel(time, range: range, calendar: calendar, locale: locale) : nil
                ))
            }
            time += quarterHour
        }
        return marks
    }

    /// "11:30pm", "12am", "23:30" where the locale has no am and pm, or "Fri". Seven days
    /// never repeat a weekday, so the week needs no dates (owner, 24 Dec 2026).
    private static func markLabel(_ time: Date, range: StrataUsageRange, calendar: Calendar, locale: Locale) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if range == .week { return time.formatted(style.weekday(.abbreviated)) }
        let twelveHour = [.oneToTwelve, .zeroToEleven].contains(locale.hourCycle)
        let onTheHour = calendar.component(.minute, from: time) == 0
        let text = time.formatted(twelveHour && onTheHour ? style.hour() : style.hour().minute())
        return text.filter { !$0.isWhitespace }.lowercased()
    }

    /// "11:30 pm–11:32 pm", with the day once the chart covers more than one.
    func intervalText(_ index: Int) -> String {
        let from = start.addingTimeInterval(Double(index) * bucketDuration)
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        let day = range.span >= StrataUsageRange.day.span ? "\(from.formatted(.dateTime.weekday(.abbreviated))) " : ""
        return "\(day)\(from.formatted(time))–\(from.addingTimeInterval(bucketDuration).formatted(time))"
    }

    /// Opens the spoken summary: what is charted, over what.
    func spokenSpan(_ subject: String) -> String {
        let minutes = Int(bucketDuration / 60)
        let interval = minutes == 60 ? "hourly" : "\(minutes)-minute"
        return "\(subject), \(range.spoken) in \(interval) intervals ending \(end.formatted(date: .omitted, time: .shortened))"
    }
}

/// The frame both Qwen4 charts share, so switching metric or range leaves the plot and rail in place.
enum StrataChartLayout {
    static let plotHeight: CGFloat = 57
    static let axisSpacing: CGFloat = 3
    static let axisHeight: CGFloat = 12
    /// The range rail left of the plot, and the gap after it.
    static let railWidth: CGFloat = 25
    static let railGap: CGFloat = 4
    /// Between the plot and the column beside it, which holds the peak figures.
    static let sideGap: CGFloat = 4
    static let sideWidth: CGFloat = 55
    static var height: CGFloat { plotHeight + axisSpacing + axisHeight }

    static func ordinate(_ value: Double, scale: Double, height: CGFloat = plotHeight) -> CGFloat {
        height - 2 - (height - 5) * value / scale
    }

    /// Where each axis label is centred: under its own rule. One that would run off the
    /// left edge or touch its neighbour is dropped; its rule stays. The right edge has the
    /// empty foot of the side column to run into.
    static func placedLabels(_ marks: [StrataUsageReport.Chart.TimeMark], width: CGFloat) -> [(text: String, x: CGFloat)] {
        var placed: [(text: String, x: CGFloat)] = []
        var lastEdge = -sideGap
        for mark in marks {
            guard let text = mark.label else { continue }
            let half = CGFloat(text.count) * 2.6
            let x = mark.position * width
            guard x - half >= lastEdge else { continue }
            placed.append((text, x))
            lastEdge = x + half + 3
        }
        return placed
    }

    /// Dotted, at a peak. `phase` lets two peaks at one height alternate their dots
    /// rather than hide each other.
    static func strokePeak(at y: CGFloat, width: CGFloat, color: Color, phase: CGFloat = 0, in context: GraphicsContext) {
        var line = Path()
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: width, y: y))
        context.stroke(line, with: .color(color),
                       style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 4], dashPhase: phase))
    }

    static func strokeRules(_ marks: [StrataUsageReport.Chart.TimeMark], in context: GraphicsContext, width: CGFloat, base: CGFloat) {
        var rules = Path()
        for mark in marks {
            rules.move(to: CGPoint(x: mark.position * width, y: 0))
            rules.addLine(to: CGPoint(x: mark.position * width, y: base))
        }
        context.stroke(rules, with: .color(Theme.outlineVariant.opacity(0.5)), lineWidth: 0.5)
    }
}

struct StrataTimeAxis: View {
    let marks: [StrataUsageReport.Chart.TimeMark]
    let width: CGFloat

    var body: some View {
        ZStack {
            ForEach(StrataChartLayout.placedLabels(marks, width: width), id: \.x) { label in
                Text(label.text)
                    .fixedSize()
                    .position(x: label.x, y: StrataChartLayout.axisHeight / 2)
            }
        }
        .frame(width: width, height: StrataChartLayout.axisHeight)
        .font(.system(size: 9).monospacedDigit())
        .foregroundStyle(Theme.outline)
    }
}

/// Peak figures in the side column, each level with its own dotted line.
struct StrataPeakLabels: View {
    struct Peak {
        let text: String
        /// Its line's height in the plot.
        let y: CGFloat
        var color: Color = Theme.onSurfaceVariant
        var weight: Font.Weight = .regular
    }

    static let lineHeight: CGFloat = 11
    let peaks: [Peak]

    /// Highest first. Two peaks closer than a line of text push the lower label down.
    static func offsets(_ heights: [CGFloat]) -> [CGFloat] {
        var last = -CGFloat.infinity
        return heights.map { y in
            last = max(y, last + lineHeight)
            return last - lineHeight / 2
        }
    }

    var body: some View {
        let offsets = Self.offsets(peaks.map(\.y))
        ZStack(alignment: .topLeading) {
            ForEach(peaks.indices, id: \.self) { index in
                Text(peaks[index].text)
                    .fontWeight(peaks[index].weight)
                    .foregroundStyle(peaks[index].color)
                    .fixedSize()
                    .frame(height: Self.lineHeight)
                    .offset(y: offsets[index])
            }
        }
        .font(.system(size: 9).monospacedDigit())
        .frame(width: StrataChartLayout.sideWidth, height: StrataChartLayout.plotHeight, alignment: .topLeading)
    }
}

struct StrataUsageChart: View {
    let chart: StrataUsageReport.Chart
    let metric: StrataUsageMetric
    @State private var hoveredBucket: Int?

    private let plotHeight = StrataChartLayout.plotHeight

    var body: some View {
        let values = chart.buckets.map(metric.value(in:))
        if let peak = values.compactMap({ $0 }).max() {
            let scale = metric == .cacheRate ? 1 : max(1, peak * 1.14)
            let marks = chart.timeMarks()
            HStack(alignment: .top, spacing: StrataChartLayout.sideGap) {
                if metric == .cacheRate {
                    VStack(alignment: .trailing) {
                        Text("100%")
                        Spacer(minLength: 0)
                        Text("0%")
                    }
                    .font(.system(size: 8.5))
                    .foregroundStyle(Theme.outline)
                    .frame(width: 24, height: plotHeight, alignment: .trailing)
                }
                GeometryReader { geometry in
                    let width = geometry.size.width
                    VStack(spacing: StrataChartLayout.axisSpacing) {
                        plot(values: values, peak: peak, scale: scale, width: width, marks: marks)
                            .frame(width: width, height: plotHeight)
                        StrataTimeAxis(marks: marks, width: width)
                    }
                }
                .frame(height: StrataChartLayout.height)
                StrataPeakLabels(peaks: [.init(text: metric.peakLabel(peak),
                                               y: ordinate(peak, scale: scale, height: plotHeight))])
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chart.spokenSpan(metric.rawValue))
            .accessibilityValue("Peak \(metric.format(peak)). Latest interval \(intervalCaption(values.count - 1, value: values.last ?? nil))")
        } else {
            Text(Self.emptyText(chart, metric: metric))
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
                .frame(height: plotHeight + 14, alignment: .center)
        }
    }

    /// Why there is nothing to draw. The exporter leaves cache rate out of the week because
    /// reading seven days of it is slow, so that is not said as if the figures were lost.
    static func emptyText(_ chart: StrataUsageReport.Chart, metric: StrataUsageMetric) -> String {
        if chart.buckets.allSatisfy({ $0.requests == 0 }) { return "No requests in these intervals" }
        if metric == .cacheRate && chart.range == .week { return "Cache rate covers up to 24 hours" }
        return "\(metric.rawValue) unavailable for these intervals"
    }

    private func plot(values: [Double?], peak: Double, scale: Double, width: CGFloat,
                      marks: [StrataUsageReport.Chart.TimeMark]) -> some View {
        Canvas { context, size in
            let base = size.height - 2
            StrataChartLayout.strokeRules(marks, in: context, width: size.width, base: base)
            let groups = segments(values: values, scale: scale, size: size)
            for group in groups {
                guard let first = group.first, let last = group.last else { continue }
                if group.count > 1 {
                    var line = Path()
                    line.addLines(group)
                    var fill = line
                    fill.addLine(to: CGPoint(x: last.x, y: base))
                    fill.addLine(to: CGPoint(x: first.x, y: base))
                    fill.closeSubpath()
                    context.fill(fill, with: .color(metric.tint.opacity(0.1)))
                    context.stroke(line, with: .color(metric.tint), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                } else {
                    drawDot(first, in: context, diameter: 3)
                }
            }
            context.stroke(horizontal(at: base, width: size.width), with: .color(Theme.outlineVariant), lineWidth: 0.6)
            StrataChartLayout.strokePeak(at: ordinate(peak, scale: scale, height: size.height), width: size.width,
                                         color: Theme.outline, in: context)

            if let index = hoveredBucket, let value = values[index] {
                let position = point(at: index, value: value, scale: scale, size: size)
                let guide = Path { path in
                    path.move(to: CGPoint(x: position.x, y: 2))
                    path.addLine(to: CGPoint(x: position.x, y: base))
                }
                context.stroke(guide, with: .color(Theme.outlineVariant), lineWidth: 1)
                drawDot(position, in: context, diameter: 5)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                hoveredBucket = min(values.count - 1, max(0, Int(location.x / max(1, width) * Double(values.count))))
            case .ended:
                hoveredBucket = nil
            }
        }
        .overlay(alignment: .topLeading) {
            if let index = hoveredBucket {
                Text(intervalCaption(index, value: values[index]))
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(Theme.onSurface)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Theme.surfaceContainerHighest, in: RoundedRectangle(cornerRadius: 4))
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: metric) { hoveredBucket = nil }
    }

    private func segments(values: [Double?], scale: Double, size: CGSize) -> [[CGPoint]] {
        var runs: [[CGPoint]] = []
        for (index, value) in values.enumerated() {
            guard let value else { continue }
            if index == 0 || values[index - 1] == nil { runs.append([]) }
            runs[runs.count - 1].append(point(at: index, value: value, scale: scale, size: size))
        }
        return runs
    }

    private func point(at index: Int, value: Double, scale: Double, size: CGSize) -> CGPoint {
        CGPoint(x: (Double(index) + 0.5) * size.width / Double(chart.buckets.count),
                y: ordinate(value, scale: scale, height: size.height))
    }

    private func ordinate(_ value: Double, scale: Double, height: CGFloat) -> CGFloat {
        StrataChartLayout.ordinate(value, scale: scale, height: height)
    }

    private func horizontal(at y: CGFloat, width: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: width, y: y))
        }
    }

    private func drawDot(_ point: CGPoint, in context: GraphicsContext, diameter: CGFloat) {
        let dot = CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2, width: diameter, height: diameter)
        context.fill(Path(ellipseIn: dot), with: .color(metric.tint))
    }

    private func intervalCaption(_ index: Int, value: Double?) -> String {
        let unit = switch metric {
        case .tokens: " tokens"
        case .requests: value == 1 ? " request" : " requests"
        case .cacheRate: " cached"
        }
        let count = value.map { metric.format($0) + unit }
            ?? (chart.buckets[index].requests == 0 ? "No requests" : "Unavailable")
        return "\(chart.intervalText(index)) · \(count)"
    }
}
