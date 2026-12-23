import SwiftUI
import QuotaBarCore

/// Total tokens or requests per interval, as a stacked area: Qwen4 below,
/// what was offloaded to DSF (a context too large for Qwen4, or Qwen4 busy) above.
/// The top edge is the total. Two dotted lines mark the total's peak and Qwen4's own, each
/// with its figure level beside it. The shares are a bar underneath, so a peak and a share
/// never sit in one list. An interval whose figures are unknown leaves a gap rather than
/// a zero.
struct QwenStackedAreaChart: View {
    let chart: StrataUsageReport.Chart
    let metric: StrataUsageMetric
    /// How far left of the plot the share row starts, to run under the range rail.
    var shareOutdent: CGFloat = 0
    @State private var hoveredBucket: Int?

    /// Each side wears its vendor's brand colour: Qwen's purple (#615CED) and DeepSeek's
    /// blue (#4D6BFE, the same as its badge). Dark mode gets a lighter step of each hue so
    /// the lines keep 3:1 on the dark card. The two hues are close, so the colour is not
    /// what tells them apart: the vertical order, the logos beside the share bar, and the
    /// hover caption all do too.
    static let qwenTint = Theme.adaptive(light: 0x615ced, dark: 0x9692ff)
    static let offloadTint = Theme.adaptive(light: 0x4d6bfe, dark: 0x8aa0ff)

    private let plotHeight = StrataChartLayout.plotHeight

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

    /// What the share bar, its tooltip and the spoken summary say about the range.
    /// Pure, so the wording is asserted rather than only drawn.
    struct Legend: Equatable {
        /// "28%", or "—" when nothing could be split.
        let qwenShare: String
        let offloadShare: String
        /// Qwen4's part of the bar. Nil when nothing could be split: no bar is drawn.
        let qwenFraction: Double?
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
            return Legend(qwenShare: "—", offloadShare: "—", qwenFraction: nil, help: nil,
                          spoken: "Split unavailable for these \(chart.range.spoken). ")
        }
        let all = totals.local + totals.offloaded
        func percent(_ side: Int64) -> String {
            (Double(side) / Double(all)).formatted(.percent.precision(.fractionLength(0)))
        }
        let fraction = Double(totals.local) / Double(all)
        let unit = metric == .tokens ? "tokens" : "requests"
        let shares = "\(all.formatted()) \(unit): Qwen4 \(percent(totals.local)), DSF \(percent(totals.offloaded))."
        guard totals.skipped > 0 else {
            return Legend(qwenShare: percent(totals.local), offloadShare: percent(totals.offloaded),
                          qwenFraction: fraction, help: nil, spoken: "Over \(chart.range.spoken), \(shares) ")
        }
        let left = totals.skipped == 1
            ? "1 interval whose tokens were not all counted is left out"
            : "\(totals.skipped) intervals whose tokens were not all counted are left out"
        // The gap is shaded on the chart and said here. It earns no footnote of its own
        // (owner, 24 Dec 2026).
        return Legend(qwenShare: percent(totals.local), offloadShare: percent(totals.offloaded),
                      qwenFraction: fraction, help: "\(left) of these shares.",
                      // The counted sum is not the range's total, so it is not called one.
                      spoken: "Across the intervals whose tokens were all counted, \(shares) \(left), so these are not totals for all \(chart.range.spoken). ")
    }

    private var legend: Legend { Self.legend(chart, metric: metric) }

    @ViewBuilder var body: some View {
        let points = points
        if let peak = points.compactMap({ $0?.total }).max(), peak > 0 {
            let qwenPeak = points.compactMap { $0?.local }.max() ?? 0
            let scale = max(1, peak * 1.14)
            let marks = chart.timeMarks()
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: StrataChartLayout.sideGap) {
                    GeometryReader { geometry in
                        let width = geometry.size.width
                        VStack(spacing: StrataChartLayout.axisSpacing) {
                            plot(points: points, peak: peak, qwenPeak: qwenPeak, scale: scale, width: width, marks: marks)
                                .frame(width: width, height: plotHeight)
                            StrataTimeAxis(marks: marks, width: width)
                        }
                    }
                    .frame(height: StrataChartLayout.height)
                    StrataPeakLabels(peaks: peakLabels(peak: peak, qwenPeak: qwenPeak, scale: scale))
                }
                shareRow.padding(.leading, -shareOutdent)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chart.spokenSpan("\(metric.rawValue) served by Qwen4 and offloaded to DSF"))
            .accessibilityValue(spokenSummary(peak: peak, qwenPeak: qwenPeak,
                                              latest: caption(points.count - 1, points: points)))
        } else {
            Text(chart.buckets.allSatisfy { $0.requests == 0 }
                 ? "No requests in these intervals"
                 : "\(metric.rawValue) unavailable for these intervals")
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
                .frame(height: StrataChartLayout.height, alignment: .center)
        }
    }

    private func peakLabels(peak: Double, qwenPeak: Double, scale: Double) -> [StrataPeakLabels.Peak] {
        let total = StrataPeakLabels.Peak(text: metric.peakLabel(peak), y: ordinate(peak, scale: scale, height: plotHeight))
        guard qwenPeak > 0 else { return [total] }
        return [total, StrataPeakLabels.Peak(text: metric.peakLabel(qwenPeak), y: ordinate(qwenPeak, scale: scale, height: plotHeight),
                                             color: Self.qwenTint, weight: .semibold)]
    }

    /// Each side's share of the whole range. The row spans the card, from the rail's left
    /// edge (owner, 24 Dec 2026). The bar ends where the plot ends, and DSF's label starts
    /// where the peak figures start.
    private var shareRow: some View {
        HStack(spacing: StrataChartLayout.sideGap) {
            HStack(spacing: 7) {
                legendRow(name: "Qwen4", share: legend.qwenShare) {
                    QwenLogo().foregroundStyle(Self.qwenTint)
                }
                if let fraction = legend.qwenFraction {
                    GeometryReader { geometry in
                        // A hairline of card between the sides, and only where both have a share.
                        let gap: CGFloat = fraction > 0 && fraction < 1 ? 1.5 : 0
                        let width = max(0, geometry.size.width - gap)
                        HStack(spacing: gap) {
                            if fraction > 0 { Rectangle().fill(Self.qwenTint).frame(width: width * fraction) }
                            if fraction < 1 { Rectangle().fill(Self.offloadTint) }
                        }
                    }
                    .frame(height: 5)
                    .clipShape(Capsule())
                } else {
                    Spacer(minLength: 0)
                }
            }
            legendRow(name: "DSF", share: legend.offloadShare) {
                DeepSeekLogo()
            }
            .frame(width: StrataChartLayout.sideWidth, alignment: .leading)
        }
        .font(.system(size: 9).monospacedDigit())
        .foregroundStyle(Theme.onSurfaceVariant)
        .frame(height: 12)
        .help(legend.help ?? "")
    }

    private func legendRow<Logo: View>(name: String, share: String, @ViewBuilder logo: () -> Logo) -> some View {
        HStack(spacing: 3) {
            logo().frame(width: 10, height: 10).accessibilityHidden(true)
            Text("\(name) \(share)")
        }
        .fixedSize()
    }

    private func plot(points: [Point?], peak: Double, qwenPeak: Double, scale: Double, width: CGFloat,
                      marks: [StrataUsageReport.Chart.TimeMark]) -> some View {
        Canvas { context, size in
            let base = size.height - 2
            let slot = size.width / Double(points.count)
            if metric == .tokens {
                for index in points.indices where points[index] == nil {
                    let rect = CGRect(x: CGFloat(index) * slot, y: 0, width: slot, height: base)
                    context.fill(Path(rect), with: .color(Theme.outline.opacity(0.15)))
                }
            }
            StrataChartLayout.strokeRules(marks, in: context, width: size.width, base: base)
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
                               style: StrokeStyle(lineWidth: slot < 2 ? 1.4 : 2, lineCap: .round, lineJoin: .round))
            }
            context.stroke(horizontal(at: base, width: size.width), with: .color(Theme.outlineVariant), lineWidth: 0.6)
            StrataChartLayout.strokePeak(at: ordinate(peak, scale: scale, height: size.height), width: size.width,
                                         color: Theme.outline, in: context)
            if qwenPeak > 0 {
                StrataChartLayout.strokePeak(at: ordinate(qwenPeak, scale: scale, height: size.height), width: size.width,
                                             color: Self.qwenTint, phase: 2.5, in: context)
            }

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
            if let index = hoveredBucket, points.indices.contains(index) {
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

    private func ordinate(_ value: Double, scale: Double, height: CGFloat) -> CGFloat {
        StrataChartLayout.ordinate(value, scale: scale, height: height)
    }

    private func horizontal(at y: CGFloat, width: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: width, y: y))
        }
    }

    private func caption(_ index: Int, points: [Point?]) -> String {
        let span = chart.intervalText(index)
        guard let point = points[index] else {
            return "\(span) · \(chart.buckets[index].requests == 0 ? "No requests" : "Unavailable")"
        }
        let unit = metric == .tokens ? "tokens" : (point.total == 1 ? "request" : "requests")
        let number: (Double) -> String = { metric.format($0, compact: metric == .tokens) }
        return "\(span) · \(number(point.total)) \(unit) · Qwen4 \(number(point.local)) · DSF \(number(point.total - point.local))"
    }

    private func spokenSummary(peak: Double, qwenPeak: Double, latest: String) -> String {
        "\(legend.spoken)Peak \(metric.format(peak)). Qwen4 peak \(metric.format(qwenPeak)). Latest interval \(latest)"
    }
}
