import SwiftUI
import QuotaBarCore

struct StrataUsageCard: View {
    let report: StrataUsageReport?
    let readFailed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recorded Strata usage")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if readFailed {
                    Text(report == nil ? "Read failed" : "Last reading")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) { provenance }
                VStack(alignment: .leading, spacing: 7) { provenance }
            }

            if let report {
                Text("\(report.windowStart.formatted(date: .abbreviated, time: .shortened)) – \(report.windowEnd.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.onSurfaceVariant)
                if report.routes.isEmpty {
                    Text("No Strata calls recorded in this export.")
                        .font(.system(size: 12))
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { metrics(report) }
                        VStack(alignment: .leading, spacing: 7) { metrics(report) }
                    }
                    Divider()
                    ForEach(report.routes, id: \.requested) { route in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(route.requested) → \(route.servedBy)")
                                .font(.system(size: 11, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(route.requests.formatted()) requests · \(count(route.inputTokens)) input · \(count(route.outputTokens)) output")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.onSurfaceVariant)
                        }
                    }
                }
            } else {
                Text("Couldn’t read the Strata usage export.")
                    .font(.system(size: 12))
            }
            Text("Gateway usage is separate from this Mac’s CLI totals.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.onSurface)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var provenance: some View {
        field("Source", "Mint · LiteLLM")
        field("Coverage", "Unverified")
        field("Exported", report?.generatedAt.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")
    }

    @ViewBuilder private func metrics(_ report: StrataUsageReport) -> some View {
        field("Input tokens", count(report.inputTokens))
        field("Output tokens", count(report.outputTokens))
        field("Completed requests", count(report.requests))
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
            Text(value)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }

    private func count(_ value: Int64?) -> String {
        value?.formatted() ?? "Unknown"
    }
}
