import SwiftUI
import QuotaBarCore

struct StrataUsageRow: View {
    let report: StrataUsageReport?
    let readFailed: Bool
    let now: Date
    var openHistory: () -> Void = { HistoryWindow.show(tab: .tokens) }
    @State private var metric = StrataUsageMetric.tokens

    var body: some View {
        GlanceCard {
            if let chart = report?.chart {
                chartCard(chart)
            } else {
                legacyRow
            }
        }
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
            StrataUsageChart(chart: chart, metric: metric)
                .padding(.leading, 29)
        }
        .padding(.horizontal, Theme.cardPadding)
        .padding(.vertical, 9)
    }

    private func chartHeading(_ chart: StrataUsageReport.Chart) -> some View {
        Button(action: openHistory) {
            HStack(spacing: 9) {
                labelIcon
                VStack(alignment: .leading, spacing: 3) {
                    labelTitle
                    Text(chartCaption(ending: chart.end))
                        .font(.system(size: 10.5))
                        .foregroundStyle(captionColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.outline)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens recorded Strata usage in History")
        .help("Chart ends \(chart.end.formatted(date: .abbreviated, time: .shortened))")
    }

    private var metricPicker: some View {
        Picker("Strata usage metric", selection: $metric) {
            ForEach(StrataUsageMetric.allCases) { metric in
                Text(metric.rawValue).tag(metric)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
    }

    private var labelIcon: some View {
        Image(systemName: "chart.bar.xaxis")
            .foregroundStyle(Theme.primary)
            .frame(width: 20)
            .accessibilityHidden(true)
    }

    private var labelTitle: some View {
        Text("Strata usage")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onSurface)
    }

    private func chartCaption(ending end: Date) -> String {
        let date = end.formatted(date: .abbreviated, time: .omitted)
        if readFailed { return "Last reading · \(date)" }
        if exportIsOld { return "Older export · \(date)" }
        return "6h · 15 min intervals"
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
        .accessibilityHint("Opens recorded Strata usage in History")
    }

    // The exporter runs hourly. Allow one missed run before flagging its age.
    private var exportIsOld: Bool {
        report.map { now.timeIntervalSince($0.generatedAt) >= 2 * 3600 } ?? false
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
