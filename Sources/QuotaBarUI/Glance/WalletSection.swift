import SwiftUI
import QuotaBarCore

// MARK: - Shared pieces

/// A popover section's title, and optionally a quiet right-hand note. Neither
/// the Subscriptions footer legend nor the Wallet note is drawn any more
/// (owner, 26 Nov 2026): the dots, bars and ticks explain themselves, and the
/// row's spoken label still says what each one means.
struct GlanceSectionHeader: View {
    let title: String
    var meta: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.onSurface)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let meta {
                Text(meta)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.outline)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
    }
}

struct GlanceCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Theme.cardRimTop, Theme.outlineVariant.opacity(0.28)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
    }
}

/// A "% used" meter (owner, 24 Nov 2026): empty when nothing is used, full
/// when the window is spent. The tick, when the vendor published the window's
/// reset and length, is where an even pace would have used it (`paceMarker`).
/// Nothing is drawn for a figure not received.
struct UsageBar: View {
    let window: GlancePresentation.Window
    var height: CGFloat = 4
    /// A carried-over reading: the track and fill recede, the pace tick does
    /// not. Dimming the whole bar took the tick to 1.4:1 on the fill.
    var dimmed: Bool = false
    /// Overrides the state fill. The Wallet draws every meter in the
    /// informational colour (owner, 26 Nov 2026), so its four lines share one
    /// anatomy instead of reading green, amber and coral in a column.
    var fill: Color? = nil
    static let knockoutWidth: CGFloat = 3.5
    static let dimmedOpacity = 0.55

    var body: some View {
        // A spent window draws the spent stripes wherever it appears (owner,
        // 2 Dec 2026), so a group average or an inspector window that reaches
        // 100% reads as the same state as a spent pool row, not a solid red
        // fill that only colour separates from a nearly full one. The stripes
        // are never dimmed (see `SpentTrack`).
        if let share = Self.stripedShare(window), share < 1 {
            // A window the vendor blocked at a measured share: the stripes
            // cover what was used, so the bar and its "40% used" caption agree.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surfaceContainerHighest)
                    // Nothing used draws nothing: a sliver at 0% would claim
                    // a share the vendor did not report.
                    if share > 0 {
                        SpentTrack().frame(width: max(height, proxy.size.width * share))
                    }
                    Capsule().strokeBorder(GlanceColors.trackEdge, lineWidth: 0.75)
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
        } else if Self.stripedShare(window) != nil {
            SpentTrack().frame(height: height).accessibilityHidden(true)
        } else {
            meter
        }
    }

    /// How much of the track a spent window stripes: all of it when it is
    /// exhausted or blocked with no figure, the measured share when the
    /// vendor blocked it part-way. Nil when the window is not spent.
    nonisolated static func stripedShare(_ window: GlancePresentation.Window) -> Double? {
        guard window.isSpent else { return nil }
        guard let used = window.used, !WindowGridPresentation.isExhausted(window.bar) else { return 1 }
        return min(max(used, 0), 1)
    }

    private var meter: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surfaceContainerHighest).frame(height: height)
                    if let used = window.used, used > 0 {
                        Capsule().fill(fill ?? GlanceColors.fill(for: window))
                            .frame(width: max(height, proxy.size.width * used), height: height)
                    }
                }
                .opacity(dimmed ? Self.dimmedOpacity : 1)
                // The track's extent is capacity, drawn even at 0% used: a
                // hairline edge in `trackEdge` gives it 3:1 against the row
                // (the dark fill alone measured 1.38:1), and stays at full
                // strength when a carried-over bar is dimmed.
                Capsule().strokeBorder(GlanceColors.trackEdge, lineWidth: 0.75).frame(height: height)
                // A light core in a dark knockout: over the track the core
                // carries the contrast, over the fill the knockout does. The
                // light line alone measured 1.3:1 on the green and amber fills,
                // so the mark vanished exactly once usage had passed it.
                if let pace = window.bar.paceMarker {
                    ZStack {
                        Rectangle().fill(Theme.surface).frame(width: Self.knockoutWidth, height: height + 4)
                        Rectangle().fill(Theme.onSurface).frame(width: 1.5, height: height + 4)
                    }
                    .offset(x: proxy.size.width * pace - Self.knockoutWidth / 2)
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A spent or blocked window's track: errorBold stripes on a dark errorBold
/// wash. The stripes are the state's pattern, so they must stand off their own
/// base: on a 60% wash they measured 1.8:1; on this 22% wash they clear 3:1,
/// and the stripes against the row clear it too, so the bar keeps its shape.
/// The wash sits on an opaque `Theme.surface` base: over the lighter grounds of
/// an open group's card and its header a see-through wash lifted the base and
/// the stripes fell to 2.6:1 (review of 2 Dec 2026). With the base, the
/// pattern's contrast no longer depends on what is behind the bar.
struct SpentTrack: View {
    static let baseOpacity = 0.22

    var body: some View {
        Capsule()
            .fill(Theme.surface)
            .overlay(Capsule().fill(Theme.errorBold.opacity(Self.baseOpacity)))
            .overlay(ExhaustionStripes().fill(Theme.errorBold).clipShape(Capsule()))
    }
}

enum GlanceColors {
    /// A usage track's hairline edge: `Theme.outline` at this opacity clears
    /// 3:1 against the row and the hovered row.
    static let trackEdgeOpacity = 0.8
    static var trackEdge: Color { Theme.outline.opacity(trackEdgeOpacity) }

    /// Spent is the one red; ahead of pace or under 30% left is amber; low but
    /// not spent is the pale coral; otherwise healthy green.
    static func fill(for window: GlancePresentation.Window) -> Color {
        if window.isSpent { return Theme.errorBold }
        guard let remaining = window.remaining else { return Theme.outline }
        if remaining < 0.10 { return Theme.error }
        if isCaution(window) { return Theme.cautionFill }
        return Theme.healthy
    }

    /// Any fill but healthy green: spent, low, ahead of pace, or no figure.
    /// The grid's health rail reads this, so a row's rail and its bars agree.
    static func isCaution(_ window: GlancePresentation.Window) -> Bool {
        guard !window.isSpent, let remaining = window.remaining else { return true }
        return window.isAheadOfPace || remaining < 0.30
    }

    static func text(for window: GlancePresentation.Window) -> Color {
        window.isAheadOfPace ? Theme.tertiary : Theme.onSurface
    }
}

// MARK: - Wallet

/// Every credit and balance, one line each (`WalletPresentation`). The row's
/// own title names its provider, so there are no group headers.
struct WalletSection: View {
    let presentation: WalletPresentation
    /// Recorded balance history by `BalanceSeries.id`, for each balance's trend.
    var balanceSeries: [String: [BalancePoint]] = [:]
    /// The latest history read failed and these trends are the last good read
    /// (`QuotaStore.balanceSeriesReadFailed`); they recede and say so.
    var trendIsCarriedOver = false
    var now: Date = Date()
    /// Opens the inspector for the snapshot a line came from
    /// (`WalletPresentation.Row.snapshotID`), with the line's own balance
    /// series (`balanceSeriesID`) so the details open on its figure.
    var onSelect: (String, String?) -> Void = { _, _ in }
    /// Receives the laid-out frame of every meter and trend (`WalletGeometryKey`).
    /// A test seam; the popover does not use it.
    var onGeometry: ([String: CGRect]) -> Void = { _ in }

    @State private var figureColumnWidth: CGFloat = 0
    @State private var trendFigureColumnWidth: CGFloat = 0

    private var minimumMeterWidth: CGFloat {
        presentation.rows.contains { $0.snapshotID.isEmpty && $0.meter != nil } ? 150 : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GlanceSectionHeader(title: "Wallet")
            GlanceCard {
                VStack(spacing: 0) {
                    ForEach(Array(presentation.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().overlay(Theme.outlineVariant.opacity(0.28)) }
                        WalletRowView(
                            row: row,
                            trend: row.balanceSeriesID.flatMap {
                                BalanceSparklinePresentation.make(from: balanceSeries[$0] ?? [])
                            },
                            trendIsCarriedOver: trendIsCarriedOver,
                            now: now,
                            figureColumnWidth: figureColumnWidth,
                            trendFigureColumnWidth: trendFigureColumnWidth,
                            minimumMeterWidth: minimumMeterWidth,
                            onSelect: { onSelect(row.snapshotID, row.balanceSeriesID) }
                        )
                    }
                }
                .coordinateSpace(name: WalletColumns.coordinateSpace)
                .onPreferenceChange(WalletFigureWidthKey.self) { width in
                    if width > 0 { figureColumnWidth = width }
                }
                .onPreferenceChange(WalletTrendFigureWidthKey.self) { width in
                    if width > 0 { trendFigureColumnWidth = width }
                }
                .onPreferenceChange(WalletGeometryKey.self) { onGeometry($0) }
            }
        }
    }
}

private struct WalletFigureWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The widest figure among the lines that draw a trend. Their trends end just
/// short of it, so this is what makes every trend's right edge the same.
private struct WalletTrendFigureWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Where each meter and trend was laid out, keyed `meter:<row id>` and
/// `trend:<row id>`, in the section's own coordinate space. Nothing draws from
/// it: it exists so `WalletRowLayoutTests` can assert the real frames, because
/// a test of `WalletColumns` alone stays green when the view stops using it.
struct WalletGeometryKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The Wallet's column arithmetic, in one place so a bar line and a trend line
/// cannot measure the same column two ways.
///
/// A meter line gives its bar the whole column, figure included. A trend line
/// keeps its figure at the card's edge, so its trend takes the same column up to
/// that figure: the same left edge as every bar, and, because the figure column
/// is the widest *trend* figure, the same right edge on every trend.
enum WalletColumns {
    static let meterWidth: CGFloat = 84
    static let spacing: CGFloat = 8
    static let coordinateSpace = "wallet"
    /// Room left of a trend for the carried-over clock: its glyph and a gap.
    static let carriedOverGlyphSlot: CGFloat = 12

    /// The column a bar runs through: its own width plus the shared figure
    /// column it vacates.
    static func meterColumn(minimum: CGFloat, figureColumn: CGFloat) -> CGFloat {
        max(minimum, meterWidth + (figureColumn > 0 ? spacing + figureColumn : 0))
    }

    /// The width every trend takes: the meter column less the figure that sits
    /// beside it. Before any figure has been measured it falls back to the
    /// meter's own width, never to a negative or zero one.
    static func trendWidth(meterColumn: CGFloat, trendFigureColumn: CGFloat) -> CGFloat {
        guard trendFigureColumn > 0 else { return meterWidth }
        return max(meterWidth, meterColumn - spacing - trendFigureColumn)
    }
}

/// A Wallet line's meter, in the provider rows' anatomy: the bar, then one
/// caption line under it. The figure sits between the percentage and the
/// countdown. A credit's bar shows the used share. A time-only meter shows
/// elapsed billing time.
///
/// The figure sits on the caption row in that caption's size: with the figure
/// column vacated the bar runs to the card's edge, so a 180pt track shows the
/// window's shape instead of an 84pt stub.
private struct WalletMeterCell: View {
    let meter: WalletPresentation.Meter
    /// The line's figure ("$200.00", "60k credits"), drawn between its used
    /// share and its countdown.
    let figure: String?
    let figureColor: Color
    let now: Date
    let sharesFigureWidth: Bool
    let isCarriedOver: Bool
    private let trackHeight: CGFloat = 3
    /// Every Wallet meter is informational: a credit column in green, amber and
    /// coral read as four different verdicts, and the Wallet is not a ranking.
    /// A spent credit keeps `SpentTrack` and its red label — an exhausted
    /// allowance must not render as a calm blue bar.
    private let meterColor = Theme.primary

    var body: some View {
        switch meter {
        case .credit(let bar):
            let window = GlancePresentation.window(for: bar, now: now)
            let reset = bar.resetsAt.flatMap { ResetCountdownBadge.compact($0, now: now) }
            if window.isSpent {
                VStack(alignment: .leading, spacing: 3) {
                    SpentTrack()
                        .opacity(isCarriedOver ? UsageBar.dimmedOpacity : 1)
                        .frame(height: trackHeight)
                    caption("MO 100%", reset: reset, color: isCarriedOver ? Theme.outline : Theme.error, size: 10)
                }
            } else if let used = window.used {
                VStack(alignment: .leading, spacing: 3) {
                    UsageBar(window: window, height: trackHeight, dimmed: isCarriedOver, fill: meterColor)
                    caption("MO \(GlancePresentation.usedPercentText(used))",
                            reset: reset, color: isCarriedOver ? Theme.outline : meterColor, size: 10)
                }
            }
        case .elapsed(let fraction, let countdown, let resetsAt, let windowLength, let label):
            let elapsed = min(max(fraction, 0), 1)
            // No spend was published for a time-only meter, so it carries no
            // fill — an empty tinted track would read as "nothing used". What is
            // known is where the month is, so the track carries *only* its
            // even-use mark at that share: the same tick the credit rows draw,
            // and the one mark an elapsed month can honestly place. The reset
            // and span come from the cycle the share was measured in, because
            // `evenPace` refuses a position with nothing behind it.
            let monthly = DualBarMetrics(primaryFraction: nil, expectedPaceFraction: elapsed,
                                         label: "MO", resetsAt: resetsAt, windowLength: windowLength)
            VStack(alignment: .leading, spacing: 3) {
                UsageBar(window: GlancePresentation.window(for: monthly, now: now),
                         height: trackHeight, fill: meterColor)
                caption(label ?? "MO \(Int((elapsed * 100).rounded()))%",
                        reset: countdown, color: meterColor, size: 9.5)
            }
        }
    }

    private func caption(_ label: String, reset: String?, color: Color, size: CGFloat) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "calendar")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(color)
            Text(label)
                .fontWeight(.semibold)
                .foregroundStyle(color)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 2)
            figureText(size: size)
            Spacer(minLength: 2)
            if let reset {
                Text(reset).foregroundStyle(Theme.outline).fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(.system(size: size).monospacedDigit())
        .lineLimit(1)
    }

    /// The figure, in the caption's size, still publishing the shared figure
    /// width so the rows that keep a figure column measure against it too.
    @ViewBuilder
    private func figureText(size: CGFloat) -> some View {
        if let figure {
            let amount = Text(figure)
                .font(.system(size: size, weight: .semibold).monospacedDigit())
                .foregroundStyle(figureColor)
                .lineLimit(1)
            if sharesFigureWidth {
                amount.fixedSize(horizontal: true, vertical: false)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: WalletFigureWidthKey.self, value: proxy.size.width)
                        }
                    }
            } else {
                amount.minimumScaleFactor(0.65)
            }
        }
    }
}

/// A Wallet line's spoken words for its balance trend.
enum WalletRowViewSpeech {
    nonisolated static func trendPhrase(base: String, trend: BalanceSparklinePresentation,
                                        carriedOver: Bool, now: Date) -> String {
        let when = MetricDetailPresentation.clockText(trend.lastMeasuredAt, now: now)
        let kept = carriedOver ? " (kept from an earlier read; the latest history read failed)" : ""
        return "\(base), recorded balance \(trend.spokenTrend), last recorded \(when)\(kept)"
    }
}

private struct WalletRowView: View {
    let row: WalletPresentation.Row
    let trend: BalanceSparklinePresentation?
    let trendIsCarriedOver: Bool
    let now: Date
    let figureColumnWidth: CGFloat
    let trendFigureColumnWidth: CGFloat
    let minimumMeterWidth: CGFloat
    let onSelect: () -> Void

    @State private var isHovered = false

    /// The meter column's width, before the figure's own column is added to it
    /// on a line that has a bar. Combined with the measured shared figure
    /// column width, every line's amount still ends in the same place, and a
    /// bar line's track runs through that vacated column to the card's edge.
    /// Wide enough for "29% used" and a countdown beside it (at 76pt "used"
    /// truncated to "us…"), narrow enough that a mid-length account name
    /// ("Claude Extra usage · Ops") keeps one line (at 92pt it wrapped).
    private var meterWidth: CGFloat { WalletColumns.meterWidth }

    private var meterColumnWidth: CGFloat {
        WalletColumns.meterColumn(minimum: minimumMeterWidth, figureColumn: figureColumnWidth)
    }

    /// A line that draws a trend: its figure keeps the card's edge, and the
    /// trend runs the rest of the meter column.
    private var drawsTrend: Bool { row.meter == nil && trend != nil }

    private var isCarriedOver: Bool { row.statusNote != nil && row.tag == "last reading" }

    private var figureMinWidth: CGFloat? {
        guard !row.snapshotID.isEmpty else { return nil }
        let width = drawsTrend ? trendFigureColumnWidth : figureColumnWidth
        return width > 0 ? width : nil
    }

    /// Reports a frame's laid-out position for `WalletGeometryKey`.
    private func reportingFrame(_ key: String) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: WalletGeometryKey.self,
                value: [key: proxy.frame(in: .named(WalletColumns.coordinateSpace))])
        }
    }

    var body: some View {
        if row.snapshotID.isEmpty {
            rowContent
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenLabel)
                .help(spokenLabel)
        } else {
            Button(action: onSelect) { rowContent }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenLabel)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Open usage details")
                .help(spokenLabel)
        }
    }

    private var rowContent: some View {
        HStack(spacing: 8) {
            nameCell
                // Keeps the name clear of the carried-over clock beside the trend.
                .padding(.trailing, drawsTrend && trendIsCarriedOver ? WalletColumns.carriedOverGlyphSlot : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let meter = row.meter {
                // The meter takes the vacated figure column and runs to the
                // card's edge; its figure is drawn in the caption between
                // the used share and the countdown (owner, 26 Nov 2026).
                WalletMeterCell(meter: meter, figure: row.figure,
                                figureColor: isCarriedOver ? Theme.outline : color(row.tone),
                                now: now, sharesFigureWidth: !row.snapshotID.isEmpty, isCarriedOver: isCarriedOver)
                    .frame(width: meterColumnWidth)
                    .background { reportingFrame("meter:\(row.id)") }
            } else if let trend {
                // A trend kept from an earlier read recedes and wears the
                // carried-over clock, so it is not taken for fresh evidence.
                // It starts where every bar starts and ends just short of the
                // figure, at the one width every trend shares (owner, 30 Nov
                // 2026: it had been a 46pt stub in an 84pt frame).
                //
                // The report is on the chart itself, not its container: a chart
                // left at a fixed width inside a wide frame must show. The
                // carried-over clock hangs in the gap to the chart's left, so it
                // takes no width from the chart: a retained trend keeps the bars'
                // left edge and the same width as a fresh one.
                BalanceSparklineView(presentation: trend, width: nil)
                    .background { reportingFrame("trend:\(row.id)") }
                    .opacity(trendIsCarriedOver ? 0.45 : 1)
                    .frame(width: WalletColumns.trendWidth(meterColumn: meterColumnWidth,
                                                           trendFigureColumn: trendFigureColumnWidth))
                    .overlay(alignment: .leading) {
                        if trendIsCarriedOver {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize()
                                .offset(x: -WalletColumns.carriedOverGlyphSlot)
                        }
                    }
            }
            // A line with neither a meter nor a trend draws nothing in the
            // meter column, so the name takes that width instead of leaving
            // it empty: a ticket line ("Claude Fable reset ticket ·
            // Primary") was squeezed into three broken lines beside a blank
            // column (owner, 26 Nov 2026). The shared figure column is
            // measured separately, so every amount still ends together.
            // The amount alone (owner, 26 Nov 2026): the role word under it
            // ("left", "grant", "credit", "cap") was a second line of 9.5pt
            // text on every line of the Wallet, and the rows read as a
            // stack of captions. The role is still spoken and in the
            // tooltip (`row.spoken`, `spokenLabel`), so a remaining count
            // and a grant stay distinguishable without being drawn.
            if row.meter == nil, let figure = row.figure {
                Text(figure)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color(row.tone))
                    .lineLimit(1)
                    .fixedSize()
                    .background {
                        if !row.snapshotID.isEmpty {
                            GeometryReader { proxy in
                                Color.clear
                                    .preference(key: WalletFigureWidthKey.self, value: proxy.size.width)
                                    .preference(key: WalletTrendFigureWidthKey.self,
                                                value: drawsTrend ? proxy.size.width : 0)
                            }
                        }
                    }
                    // A trend line's figure sits in the trend figure column, so
                    // the trend ends short of it at the same place on every
                    // such line; any other line keeps the shared one.
                    .frame(minWidth: figureMinWidth, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8.5)
        .background(isHovered ? Theme.rowHover : Color.clear)
        .contentShape(Rectangle())
    }

    /// The line's own words plus the drawn strip's direction and when it was
    /// last recorded, when a strip is drawn (a meter speaks for itself).
    private var spokenLabel: String {
        let base = row.spoken.isEmpty
            ? [row.title, [row.figure, row.figureRole].compactMap { $0 }.joined(separator: " ")]
                .joined(separator: " · ")
            : row.spoken
        guard row.meter == nil, let trend else { return base }
        return WalletRowViewSpeech.trendPhrase(base: base, trend: trend, carriedOver: trendIsCarriedOver, now: now)
    }

    private var nameCell: some View {
        HStack(spacing: 8) {
            VendorAvatarView(vendorId: row.vendor, status: .measured(.none), size: 16)
            if let symbol = row.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.adaptive(light: 0x8a6100, dark: 0xf5c74a))
            }
            // The tag says its word when the title fits beside it, and shrinks
            // to its glyph when it does not, so an account name is never cut
            // to make room for "CONFIGURED". The tooltip and spoken label
            // always carry the word.
            VStack(alignment: .leading, spacing: 3) {
                if let note = row.statusNote {
                    title(lineLimit: nil)
                    detailText(note)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            title(lineLimit: 1).fixedSize()
                            if let tag = row.tag { tagCapsule { Text(tag.uppercased()) } }
                        }
                        HStack(alignment: .top, spacing: 6) {
                            title(lineLimit: nil)
                            if let tag = row.tag {
                                tagCapsule { Image(systemName: Self.glyph(for: tag)) }
                                    .padding(.top, 1)
                            }
                        }
                    }
                }
                if let detail = row.detail { detailText(detail) }
            }
        }
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(Theme.outline)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func title(lineLimit: Int?) -> some View {
        Text(row.title)
            .font(.system(size: 12))
            .foregroundStyle(Theme.onSurface)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: lineLimit != 1)
            .layoutPriority(1)
    }

    private func tagCapsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(Theme.outline)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay(Capsule().stroke(Theme.outlineVariant, lineWidth: 0.75))
            .lineLimit(1)
            .fixedSize()
    }

    /// The compact form of a tag: a pencil for a figure the user typed, a
    /// clock for a carried-over reading.
    static func glyph(for tag: String) -> String {
        tag == "configured" ? "pencil" : "clock.arrow.circlepath"
    }

    private func color(_ tone: WalletPresentation.Tone) -> Color {
        switch tone {
        case .normal: Theme.onSurface
        case .negative: Theme.error
        case .exhausted: Theme.error
        case .unknown: Theme.outline
        }
    }
}
