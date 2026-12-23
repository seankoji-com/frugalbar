import SwiftUI
import QuotaBarCore

/// Total tokens or requests per interval, as a stacked area: Qwen4 below,
/// what was offloaded to DSF (a context too large for Qwen4, or Qwen4 busy) above.
/// The top edge is the total, so the height reads against the peak line. An interval
/// whose figures are unknown leaves a gap rather than a zero.
struct QwenStackedAreaChart: View {
    let chart: StrataUsageReport.Chart
    let metric: StrataUsageMetric
    @State private var hoveredBucket: Int?

    /// Each side wears its vendor's brand colour: Qwen's purple (#615CED) and DeepSeek's
    /// blue (#4D6BFE, the same as its badge). Dark mode gets a lighter step of each hue so
    /// the lines keep 3:1 on the dark card. The two hues are close, so the colour is not
    /// what tells them apart: the vertical order, the logos in the legend, and the
    /// hover caption all do too.
    static let qwenTint = Theme.adaptive(light: 0x615ced, dark: 0x9692ff)
    static let offloadTint = Theme.adaptive(light: 0x4d6bfe, dark: 0x8aa0ff)

    private let plotHeight: CGFloat = 57
    private let axisHeight: CGFloat = 12
    private let axisSpacing: CGFloat = 3
    private let sideWidth: CGFloat = 66
    private let timeStyle = Date.FormatStyle(date: .omitted, time: .shortened)

    /// Whether this export can draw the split for the metric. Without it the
    /// caller draws the plain total. Every interval that measured a total must also
    /// say how it split: dropping one would hide a measured total and could understate
    /// the peak, so a mixed export draws the plain total line instead.
    static func canSplit(_ chart: StrataUsageReport.Chart, metric: StrataUsageMetric) -> Bool {
        switch metric {
        case .tokens:
            chart.hasTokenSplit && chart.buckets.allSatisfy { $0.tokens == nil || $0.localTokens != nil }
        case .requests:
            chart.hasRequestSplit && chart.buckets.allSatisfy { $0.localRequests != nil }
        case .cacheRate:
            false
        }
    }

    private struct Point {
        let local: Double
        let total: Double
    }

    private var points: [Point?] {
        chart.buckets.map { bucket in
            switch metric {
            case .tokens:
                guard let total = bucket.tokens, let local = bucket.localTokens else { return nil }
                return Point(local: Double(local), total: Double(total))
            case .requests:
                guard let local = bucket.localRequests else { return nil }
                return Point(local: Double(local), total: Double(bucket.requests))
            case .cacheRate:
                return nil
            }
        }
    }

    /// What the legend, its tooltip and the spoken summary say about the six hours.
    /// Pure, so the marker and the wording are asserted rather than only drawn.
    struct Legend: Equatable {
        /// "28%*" (an asterisk when intervals were left out), or "—" when nothing
        /// could be split.
        let qwenShare: String
        let offloadShare: String
        /// The tooltip: why the shares leave intervals out. Nil when none were.
        let help: String?
        /// The sentence that opens the spoken summary.
        let spoken: String
    }

    static func legend(_ chart: StrataUsageReport.Chart, metric: StrataUsageMetric) -> Legend {
        // A request splits in every interval, so the request totals never skip one. A
        // token interval that was not fully counted has no figure and is left out,
        // never counted as zero.
        let totals: (local: Int64, offloaded: Int64, skipped: Int)?
        if metric == .tokens {
            totals = chart.countedTokenTotals.map { ($0.local, $0.offloaded, $0.skippedIntervals) }
        } else {
            totals = chart.routingTotals.map { ($0.local, $0.offloaded, 0) }
        }
        guard let totals, totals.local + totals.offloaded > 0 else {
            return Legend(qwenShare: "—", offloadShare: "—", help: nil, spoken: "Six-hour split unavailable. ")
        }
        let all = totals.local + totals.offloaded
        func percent(_ side: Int64) -> String {
            (Double(side) / Double(all)).formatted(.percent.precision(.fractionLength(0)))
        }
        let mark = totals.skipped > 0 ? "*" : ""
        let unit = metric == .tokens ? "tokens" : "requests"
        let shares = "\(all.formatted()) \(unit): Qwen4 \(percent(totals.local)), DSF \(percent(totals.offloaded))."
        guard totals.skipped > 0 else {
            return Legend(qwenShare: percent(totals.local), offloadShare: percent(totals.offloaded),
                          help: nil, spoken: "Over six hours, \(shares) ")
        }
        let left = totals.skipped == 1
            ? "1 interval whose tokens were not all counted is left out"
            : "\(totals.skipped) intervals whose tokens were not all counted are left out"
        return Legend(qwenShare: percent(totals.local) + mark, offloadShare: percent(totals.offloaded) + mark,
                      help: "\(left) of these shares.",
                      // The counted sum is not a six-hour total, so it is not called one.
                      spoken: "Across the intervals whose tokens were all counted, \(shares) \(left), so these are not six-hour totals. ")
    }

    private var legend: Legend { Self.legend(chart, metric: metric) }

    static func coverageNote(_ chart: StrataUsageReport.Chart, metric: StrataUsageMetric) -> String? {
        guard metric == .tokens else { return nil }
        let missing = chart.buckets.filter { $0.tokens == nil }
        guard !missing.isEmpty else { return nil }
        let requests = missing.reduce(Decimal.zero) { $0 + Decimal($1.requests) }
        let count = requests == 1 ? "1 request" : "\(requests.formatted()) requests"
        let shaded = missing.count == 1 ? "Shaded interval omits" : "Shaded intervals omit"
        return "* Incomplete token counts. \(shaded) \(count)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            graph
            if let note = Self.coverageNote(chart, metric: metric),
               chart.buckets.contains(where: { ($0.tokens ?? 0) > 0 }) {
                Text(note)
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var graph: some View {
        let points = points
        if let peak = points.compactMap({ $0?.total }).max(), peak > 0 {
            let scale = max(1, peak * 1.14)
            HStack(alignment: .top, spacing: 4) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    VStack(spacing: axisSpacing) {
                        plot(points: points, peak: peak, scale: scale, width: width)
                            .frame(width: width, height: plotHeight)
                        timeAxis(width: width)
                    }
                }
                .frame(height: plotHeight + axisSpacing + axisHeight)
                side(peak: peak)
                    .frame(width: sideWidth, height: plotHeight, alignment: .topLeading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(metric.rawValue) served by Qwen4 and offloaded to DSF, \(Int(chart.bucketDuration / 60))-minute intervals from \(chart.start.formatted(timeStyle)) to \(chart.end.formatted(timeStyle))")
            .accessibilityValue(spokenSummary(peak: peak, latest: caption(points.count - 1, points: points)))
        } else {
            Text(chart.buckets.allSatisfy { $0.requests == 0 }
                 ? "No requests in these intervals"
                 : "\(metric.rawValue) unavailable for these intervals")
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
                .frame(height: plotHeight + 14, alignment: .center)
        }
    }

    private func side(peak: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Peak \(metric.format(peak, compact: true))")
            VStack(alignment: .leading, spacing: 2) {
                legendRow(name: "Qwen4", share: legend.qwenShare) {
                    QwenLogo().foregroundStyle(Self.qwenTint)
                }
                legendRow(name: "DSF", share: legend.offloadShare) {
                    DeepSeekLogo()
                }
            }
        }
        .font(.system(size: 9).monospacedDigit())
        .foregroundStyle(Theme.onSurfaceVariant)
        .fixedSize()
        .help(legend.help ?? "")
    }

    private func legendRow<Logo: View>(name: String, share: String, @ViewBuilder logo: () -> Logo) -> some View {
        HStack(spacing: 3) {
            logo().frame(width: 10, height: 10).accessibilityHidden(true)
            Text("\(name) \(share)")
        }
    }

    private func plot(points: [Point?], peak: Double, scale: Double, width: CGFloat) -> some View {
        Canvas { context, size in
            let base = size.height - 2
            let slot = size.width / Double(points.count)
            if metric == .tokens {
                for index in points.indices where points[index] == nil {
                    let rect = CGRect(x: CGFloat(index) * slot, y: 0, width: slot, height: base)
                    context.fill(Path(rect), with: .color(Theme.outline.opacity(0.15)))
                }
            }
            drawHalfHourMarkers(in: context, chart: chart, size: size, base: base)
            var runs: [[(x: CGFloat, local: CGFloat, total: CGFloat)]] = []
            for (index, point) in points.enumerated() {
                guard let point else { continue }
                if index == 0 || points[index - 1] == nil { runs.append([]) }
                runs[runs.count - 1].append((
                    x: (Double(index) + 0.5) * slot,
                    local: ordinate(point.local, scale: scale, height: size.height),
                    total: ordinate(point.total, scale: scale, height: size.height)
                ))
            }
            for run in runs {
                guard let first = run.first, let last = run.last else { continue }
                if run.count == 1 {
                    // A lone interval has no neighbour to join, so it is a narrow column.
                    let half = max(1, slot * 0.3)
                    let local = CGRect(x: first.x - half, y: first.local, width: half * 2, height: base - first.local)
                    let offload = CGRect(x: first.x - half, y: first.total, width: half * 2, height: first.local - first.total)
                    context.fill(Path(offload), with: .color(Self.offloadTint.opacity(0.2)))
                    context.fill(Path(local), with: .color(Self.qwenTint.opacity(0.6)))
                    // A pale fill alone is under 3:1 on the card, so each side also gets the
                    // solid edge the joined chart draws, and only when that side served
                    // something: the two ordinates differ exactly when the interval has
                    // offloaded work, and Qwen4's differs from the baseline exactly when
                    // it has local work, however thin the column.
                    if first.total < first.local {
                        var top = Path()
                        top.move(to: CGPoint(x: first.x - half, y: first.total))
                        top.addLine(to: CGPoint(x: first.x + half, y: first.total))
                        context.stroke(top, with: .color(Self.offloadTint),
                                       style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
                    }
                    if first.local < base {
                        var edge = Path()
                        edge.move(to: CGPoint(x: first.x - half, y: first.local))
                        edge.addLine(to: CGPoint(x: first.x + half, y: first.local))
                        context.stroke(edge, with: .color(Self.qwenTint),
                                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                    continue
                }
                // One closed ring: along the total, back along the Qwen4 edge. `addLines`
                // would start a second subpath and fill a diagonal sliver.
                var offload = Path()
                offload.move(to: CGPoint(x: first.x, y: first.total))
                for point in run.dropFirst() { offload.addLine(to: CGPoint(x: point.x, y: point.total)) }
                for point in run.reversed() { offload.addLine(to: CGPoint(x: point.x, y: point.local)) }
                offload.closeSubpath()
                context.fill(offload, with: .color(Self.offloadTint.opacity(0.12)))

                var local = Path()
                local.addLines(run.map { CGPoint(x: $0.x, y: $0.local) })
                local.addLine(to: CGPoint(x: last.x, y: base))
                local.addLine(to: CGPoint(x: first.x, y: base))
                local.closeSubpath()
                context.fill(local, with: .color(Self.qwenTint.opacity(0.5)))

                var totalLine = Path()
                totalLine.addLines(run.map { CGPoint(x: $0.x, y: $0.total) })
                context.stroke(totalLine, with: .color(Self.offloadTint),
                               style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                var localLine = Path()
                localLine.addLines(run.map { CGPoint(x: $0.x, y: $0.local) })
                context.stroke(localLine, with: .color(Self.qwenTint),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            context.stroke(horizontal(at: base, width: size.width), with: .color(Theme.outlineVariant), lineWidth: 0.6)
            context.stroke(horizontal(at: ordinate(peak, scale: scale, height: size.height), width: size.width),
                           with: .color(Theme.outline), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 4]))

            if let index = hoveredBucket {
                let x = (Double(index) + 0.5) * slot
                var guide = Path()
                guide.move(to: CGPoint(x: x, y: 2))
                guide.addLine(to: CGPoint(x: x, y: base))
                context.stroke(guide, with: .color(Theme.outlineVariant), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                hoveredBucket = min(points.count - 1, max(0, Int(location.x / max(1, width) * Double(points.count))))
            case .ended:
                hoveredBucket = nil
            }
        }
        .overlay(alignment: .topLeading) {
            if let index = hoveredBucket {
                Text(caption(index, points: points))
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(Theme.onSurface)
                    .lineLimit(2)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Theme.surfaceContainerHighest, in: RoundedRectangle(cornerRadius: 4))
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: metric) { hoveredBucket = nil }
    }

    private func timeAxis(width: CGFloat) -> some View {
        ZStack {
            let count = chart.buckets.count
            // Two 9pt time labels need about 67pt between thirds: a narrower plot keeps
            // the first and last, and drops the two between them.
            ForEach(width >= 200 ? [0, 1, 2, 3] : [0, 3], id: \.self) { index in
                let boundary = index * count / 3
                let label = Text(boundaryTime(boundary).formatted(timeStyle)).fixedSize()
                if boundary == 0 || boundary == count {
                    label.frame(width: width, alignment: boundary == 0 ? .leading : .trailing)
                } else {
                    label.position(x: Double(boundary) / Double(count) * width, y: axisHeight / 2)
                }
            }
        }
        .frame(width: width, height: axisHeight)
        .font(.system(size: 9).monospacedDigit())
        .foregroundStyle(Theme.outline)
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

    private func boundaryTime(_ index: Int) -> Date {
        chart.start.addingTimeInterval(Double(index) * chart.bucketDuration)
    }

    private func caption(_ index: Int, points: [Point?]) -> String {
        let span = "\(boundaryTime(index).formatted(timeStyle))–\(boundaryTime(index + 1).formatted(timeStyle))"
        guard let point = points[index] else {
            return "\(span) · \(chart.buckets[index].requests == 0 ? "No requests" : "Unavailable")"
        }
        let unit = metric == .tokens ? "tokens" : (point.total == 1 ? "request" : "requests")
        let number: (Double) -> String = { metric.format($0, compact: metric == .tokens) }
        return "\(span) · \(number(point.total)) \(unit) · Qwen4 \(number(point.local)) · DSF \(number(point.total - point.local))"
    }

    private func spokenSummary(peak: Double, latest: String) -> String {
        "\(legend.spoken)Peak \(metric.format(peak)). Latest interval \(latest)"
    }
}
