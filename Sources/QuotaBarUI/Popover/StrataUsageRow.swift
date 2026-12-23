import SwiftUI
import QuotaBarCore

struct StrataUsageRow: View {
    let report: StrataUsageReport?
    let readFailed: Bool
    let now: Date
    var openHistory: () -> Void = { HistoryWindow.show(tab: .tokens) }
    @State private var metric: StrataUsageMetric
    /// Opens on the last hour (owner, 24 Dec 2026).
    @State private var range: StrataUsageRange

    init(report: StrataUsageReport?, readFailed: Bool, now: Date,
         openHistory: @escaping () -> Void = { HistoryWindow.show(tab: .tokens) },
         initialMetric: StrataUsageMetric = .tokens, initialRange: StrataUsageRange = .hour) {
        self.report = report
        self.readFailed = readFailed
        self.now = now
        self.openHistory = openHistory
        _metric = State(initialValue: initialMetric)
        _range = State(initialValue: initialRange)
    }

    var body: some View {
        GlanceCard {
            if let chart = Self.chart(in: report, for: range) {
                chartCard(chart)
            } else {
                legacyRow
            }
        }
    }

    /// The chosen range, or six hours from an exporter that does not write the others yet.
    /// The rail marks the range that is drawn, so the fallback never passes for the choice.
    static func chart(in report: StrataUsageReport?, for range: StrataUsageRange) -> StrataUsageReport.Chart? {
        report?.chart(for: range) ?? report?.chart
    }

    private func chartCard(_ chart: StrataUsageReport.Chart) -> some View {
        VStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    chartHeading(chart).fixedSize()
                    Spacer(minLength: 0)
                    metricPicker.fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    chartHeading(chart)
                    metricPicker.padding(.leading, 29)
                }
            }
            // Only a warning earns a line of its own. The span and interval are on the
            // chart's time axis and in the heading's tooltip.
            if let note = chartNote(ending: chart.end) {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(captionColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 29)
            }
            let splits = QwenStackedAreaChart.canSplit(chart, metric: metric)
            // The rail fills the column under the logo, so the plot starts under the title.
            HStack(alignment: .top, spacing: StrataChartLayout.railGap) {
                rangeRail(shown: chart.range)
                Group {
                    if splits {
                        QwenStackedAreaChart(chart: chart, metric: metric,
                                             shareOutdent: StrataChartLayout.railWidth + StrataChartLayout.railGap)
                    } else {
                        StrataUsageChart(chart: chart, metric: metric)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The hovered interval is an index, so it must not outlive its chart.
                .id(chart.buckets.count)
            }
            // Under the Qwen4 title, a plain total would read as Qwen4's own traffic, so an
            // export that cannot split it says the line covers every model.
            if !splits && metric != .cacheRate {
                Text("All models combined · split unavailable")
                    .font(.system(size: 10.5))
                    .foregroundStyle(captionColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 29)
            }
        }
        .padding(.horizontal, Theme.cardPadding)
        .padding(.vertical, 9)
    }

    private func chartHeading(_ chart: StrataUsageReport.Chart) -> some View {
        Button(action: openHistory) {
            HStack(spacing: 9) {
                labelIcon
                labelTitle
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.outline)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens recorded usage in History")
        .help("\(chart.spokenSpan(metric.rawValue)), \(chart.end.formatted(date: .abbreviated, time: .omitted))")
    }

    /// A vertical segmented control: SwiftUI's own only runs across.
    private func rangeRail(shown: StrataUsageRange) -> some View {
        VStack(spacing: 0) {
            ForEach(StrataUsageRange.allCases) { option in
                let selected = option == shown
                let available = report?.chart(for: option) != nil
                Button { range = option } label: {
                    Text(option.shortLabel)
                        .font(.system(size: 9, weight: selected ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(selected ? Theme.onSurface : Theme.onSurfaceVariant)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Theme.segmentSelected)
                                    .shadow(color: Color.black.opacity(0.2), radius: 0.75, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!available)
                .opacity(available ? 1 : 0.4)
                .help(available ? "Last \(option.spoken)"
                      : "Not in this export. Run frugalbar-strata-usage --install to add it.")
                .accessibilityLabel("Last \(option.spoken)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(1)
        .frame(width: StrataChartLayout.railWidth, height: StrataChartLayout.height)
        .background(Theme.segmentTrack, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Qwen4 usage time range")
    }

    private var metricPicker: some View {
        Picker("Qwen4 usage metric", selection: $metric) {
            ForEach(StrataUsageMetric.allCases) { metric in
                Text(metric.rawValue).tag(metric)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
    }

    private var labelIcon: some View {
        QwenLogo()
            .foregroundStyle(Theme.primary)
            .frame(width: 16, height: 16)
            .frame(width: 20)
            .accessibilityHidden(true)
    }

    private var labelTitle: some View {
        Text("Qwen4")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onSurface)
    }

    /// A caption only when the chart is not a current reading.
    private func chartNote(ending end: Date) -> String? {
        let date = end.formatted(date: .abbreviated, time: .omitted)
        if readFailed { return "Last reading · \(date)" }
        if exportIsOld { return "Older export · \(date)" }
        return nil
    }

    private var legacyRow: some View {
        Button(action: openHistory) {
            HStack(spacing: 9) {
                labelIcon
                VStack(alignment: .leading, spacing: 3) {
                    labelTitle
                    Text(exportCaption)
                        .font(.system(size: 10.5))
                        .foregroundStyle(captionColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let report {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(requestsText(report))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.onSurface)
                        if let counts = tokenCounts(report) {
                            Text(counts)
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(Theme.onSurfaceVariant)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Theme.outline)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.cardPadding)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens recorded usage in History")
    }

    // The exporter runs once per six-hour chart interval. Allow one missed run before flagging its age.
    // An exporter not yet reinstalled writes 15-minute intervals, or none, and runs that often at most.
    private var exportIsOld: Bool {
        report.map { Self.isExportOld($0, now: now) } ?? false
    }

    static func isExportOld(_ report: StrataUsageReport, now: Date) -> Bool {
        now.timeIntervalSince(report.generatedAt) >= 2 * (report.chart?.bucketDuration ?? 900)
    }

    private var captionColor: Color {
        if readFailed { return Theme.error }
        return exportIsOld ? Theme.tertiary : Theme.onSurfaceVariant
    }

    private var exportCaption: String {
        guard let report else { return "Couldn’t read the usage export" }
        let end = report.windowEnd.formatted(date: .abbreviated, time: .shortened)
        let period: String
        if report.windowEnd.timeIntervalSince(report.windowStart) == 7 * 86_400 {
            period = "7 days to \(end)"
        } else {
            let start = report.windowStart.formatted(date: .abbreviated, time: .shortened)
            period = "\(start) – \(end)"
        }
        if readFailed { return "Last reading · \(period)" }
        return exportIsOld ? "Older export · \(period)" : period
    }

    private func requestsText(_ report: StrataUsageReport) -> String {
        if report.routes.isEmpty { return "No recorded requests" }
        guard let requests = report.requests else { return "Request count unavailable" }
        return requests == 1 ? "1 recorded request" : "\(requests.formatted()) recorded requests"
    }

    private func tokenCounts(_ report: StrataUsageReport) -> String? {
        let counts = [report.inputTokens.map { "\($0.formatted()) input" },
                      report.outputTokens.map { "\($0.formatted()) output" }].compactMap { $0 }
        return counts.isEmpty ? nil : "\(counts.joined(separator: " · ")) tokens"
    }
}
