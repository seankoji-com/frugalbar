import SwiftUI
import QuotaBarCore

enum StrataUsageMetric: String, CaseIterable, Identifiable {
    case tokens = "Tokens"
    case requests = "Requests"
    case cacheRate = "Cache rate"

    var id: String { rawValue }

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
}

struct StrataUsageChart: View {
    let chart: StrataUsageReport.Chart
    let metric: StrataUsageMetric
    @State private var hoveredBucket: Int?

    private let plotHeight: CGFloat = 57
    private let peakWidth: CGFloat = 59
    private let timeStyle = Date.FormatStyle(date: .omitted, time: .shortened)

    var body: some View {
        let values = chart.buckets.map(metric.value(in:))
        if let peak = values.compactMap({ $0 }).max() {
            let scale = metric == .cacheRate ? 1 : max(1, peak * 1.14)
            VStack(spacing: 3) {
                HStack(spacing: 4) {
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
                    plot(values: values, peak: peak, scale: scale)
                        .frame(height: plotHeight)
                    Text("Peak \(metric.format(peak, compact: true))")
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(Theme.onSurfaceVariant)
                        .fixedSize()
                        .offset(y: ordinate(peak, scale: scale, height: plotHeight) - plotHeight / 2)
                        .frame(width: peakWidth, alignment: .leading)
                }
                timeAxis
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(metric.rawValue), 15-minute intervals from \(chart.start.formatted(timeStyle)) to \(chart.end.formatted(timeStyle))")
            .accessibilityValue("Peak \(metric.format(peak)). Latest interval \(intervalCaption(values.count - 1, value: values.last ?? nil))")
        } else {
            Text(chart.buckets.allSatisfy { $0.requests == 0 }
                 ? "No requests in these intervals"
                 : "\(metric.rawValue) unavailable for these intervals")
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
                .frame(height: plotHeight + 14, alignment: .center)
        }
    }

    private var timeAxis: some View {
        GeometryReader { geometry in
            let count = chart.buckets.count
            ForEach(0...3, id: \.self) { index in
                let boundary = index * count / 3
                let isEdge = boundary == 0 || boundary == count
                let alignment: Alignment = boundary == 0 ? .leading : boundary == count ? .trailing : .center
                let offset = isEdge ? 0 : (Double(boundary) / Double(count) - 0.5) * geometry.size.width
                Text(boundaryTime(boundary).formatted(timeStyle))
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: alignment)
                    .offset(x: offset)
            }
        }
        .frame(height: 12)
        .font(.system(size: 9).monospacedDigit())
        .foregroundStyle(Theme.outline)
        .padding(.leading, metric == .cacheRate ? 28 : 0)
        .padding(.trailing, peakWidth + 4)
    }

    private func plot(values: [Double?], peak: Double, scale: Double) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            Canvas { context, size in
                let base = size.height - 2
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
                let peakY = ordinate(peak, scale: scale, height: size.height)
                context.stroke(horizontal(at: peakY, width: size.width), with: .color(Theme.outline),
                               style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 4]))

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
        height - 2 - (height - 5) * value / scale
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

    private func boundaryTime(_ index: Int) -> Date {
        chart.start.addingTimeInterval(Double(index) * StrataUsageReport.Chart.bucketDuration)
    }

    private func intervalCaption(_ index: Int, value: Double?) -> String {
        let start = boundaryTime(index)
        let end = boundaryTime(index + 1)
        let unit = switch metric {
        case .tokens: " tokens"
        case .requests: value == 1 ? " request" : " requests"
        case .cacheRate: " cached"
        }
        let count = value.map { metric.format($0) + unit }
            ?? (chart.buckets[index].requests == 0 ? "No requests" : "Unavailable")
        return "\(start.formatted(timeStyle))–\(end.formatted(timeStyle)) · \(count)"
    }
}
