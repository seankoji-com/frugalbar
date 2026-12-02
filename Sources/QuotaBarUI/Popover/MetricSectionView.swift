import SwiftUI
import QuotaBarCore

/// A categorized section: one card holding the vendor rows for that category,
/// with hairlines between rows. The popover draws it only for developer
/// limits that are close to running out.
struct MetricSectionView: View {

    let category: MetricCategory
    let snapshots: [QuotaSnapshot]
    var forecasts: [String: BurnRateForecast] = [:]
    /// Recorded balance-over-time points per `BalanceSeries.id`, for the rows
    /// that carry a money figure. Empty when the history loader was not
    /// injected or no series has history.
    var balanceSeries: [String: [BalancePoint]] = [:]
    var onSelect: ((QuotaSnapshot) -> Void)? = nil
    /// Offscreen fixtures inject one instant for all row countdowns.
    var now: Date? = nil

    /// The column header shows only when a row actually uses the grid.
    private var showsColumnHeader: Bool {
        snapshots.contains { WindowGridPresentation(snapshot: $0).usesGrid }
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsColumnHeader {
                columnHeader
            }
            let rowNow = now ?? Date()
            ForEach(Array(snapshots.enumerated()), id: \.element.id) { index, snap in
                MetricRowView(
                    snapshot: snap,
                    onSelect: onSelect,
                    forecast: forecasts[snap.id],
                    // Only this card's final row draws its hover forecast above
                    // itself: every other row has a row below it. A card
                    // rendered below this one puts content there, so this is a
                    // per-card rule, not a per-popover one.
                    forecastAbove: index == snapshots.count - 1,
                    balancePoints: BalanceSeries.of(snap).flatMap { balanceSeries[$0.id] } ?? [],
                    now: rowNow
                )
                if index < snapshots.count - 1 {
                    Rectangle()
                        .fill(Theme.outlineVariant.opacity(0.22))
                        .frame(height: 0.5)
                }
            }
        }
        .padding(.horizontal, Theme.cardPadding)
        .padding(.vertical, 4)
        // Solid, not translucent: the old 50% fill sat on a near-identical
        // ground and the card never read as a separate surface. A shaped
        // background rather than a clip, so a row's hover forecast can float
        // past the card's edge instead of being cut off by it.
        .background(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .fill(Theme.card)
        )
    }

    /// Only when some bar here actually draws a pace tick: the same
    /// `paceMarker` rule the bars use, so the legend never names a marker
    /// that is absent. Monthly promo credits retain their tick when spent.
    nonisolated static func showsPaceLegend(for snapshots: [QuotaSnapshot], now: Date = Date()) -> Bool {
        snapshots.contains {
            $0.displayBars.contains { $0.paceMarker != nil }
                || MetricRowPresentation(snapshot: $0, now: now).monthlyPromo?.paceMarker != nil
        }
    }

    private var hasPace: Bool { Self.showsPaceLegend(for: snapshots, now: now ?? Date()) }

    /// Names the one marker on the bars, in the header's empty leading space.
    @ViewBuilder
    private var paceLegend: some View {
        if hasPace {
            HStack(spacing: 4) {
                Capsule()
                    .fill(Theme.onSurface.opacity(0.9))
                    .frame(width: 2, height: 9)
                Text("even pace")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.outline)
            }
            .padding(.leading, Theme.rowAvatarSize + Theme.rowSpacing)
        } else {
            Color.clear.frame(height: 1)
        }
    }

    /// "5H  WK  MO" over the grid columns, aligned with the cells below.
    private var columnHeader: some View {
        HStack(spacing: Theme.rowSpacing) {
            paceLegend
                .frame(width: Theme.gridLeadingInset, alignment: .leading)
            HStack(spacing: Theme.gridColumnSpacing) {
                ForEach(WindowColumn.allCases) { column in
                    Text(column.label)
                        .font(Theme.Typography.token)
                        .tracking(Theme.Tracking.token)
                        .foregroundStyle(Theme.outline)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, 8)
        .accessibilityHidden(true)
    }
}
