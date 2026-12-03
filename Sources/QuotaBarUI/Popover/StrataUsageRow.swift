import SwiftUI
import QuotaBarCore

struct StrataUsageRow: View {
    let report: StrataUsageReport?
    let readFailed: Bool
    let now: Date
    var openHistory: () -> Void = { HistoryWindow.show(tab: .tokens) }

    var body: some View {
        GlanceCard {
            Button(action: openHistory) {
                HStack(spacing: 9) {
                    Image(systemName: "chart.bar.xaxis")
                        .foregroundStyle(Theme.primary)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Strata usage")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.onSurface)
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
