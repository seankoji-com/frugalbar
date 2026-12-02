import SwiftUI
import QuotaBarCore

struct ProviderGridView: View {
    let presentation: ProviderGridPresentation
    /// The pick and the soonest return, drawn under the title.
    var useNow: UseNowPresentation? = nil
    var onSelect: (QuotaSnapshot) -> Void = { _ in }
    @State var expanded: VendorIdentifier?
    @State private var hoveredGroup: VendorIdentifier?
    @State private var hoveredPool: String?

    private let nameWidth: CGFloat = 136
    private let trackHeight: CGFloat = 3.5

    var body: some View {
        if !presentation.groups.isEmpty {
            GlanceCard {
                GlanceSectionHeader(title: "Subscriptions")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                Divider()
                if let useNow {
                    UseNowStrip(presentation: useNow) { id in
                        if let snap = presentation.groups.lazy.flatMap(\.pools).first(where: { $0.id == id })?.snapshot {
                            onSelect(snap)
                        }
                    }
                    Divider()
                }
                line {
                    Text("% used").foregroundStyle(Theme.outline)
                } figures: {
                    columns { column in
                        // Centred over its column (owner, 26 Nov 2026): the
                        // trailing edge sat over the next column's dashes and
                        // read as a label for the wrong window.
                        Text(column.label)
                            .foregroundStyle(Theme.outline)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .font(.system(size: 10, weight: .semibold))
                .padding(.vertical, 5)
                .accessibilityHidden(true)
                ForEach(Array(presentation.groups.enumerated()), id: \.element.id) { index, group in
                    if expanded == group.id {
                        expandedCard(group)
                    } else {
                        // The card carries its own edge, so no hairline is
                        // drawn against it on either side.
                        if index == 0 || presentation.groups[index - 1].id != expanded {
                            Divider().overlay(Theme.outlineVariant.opacity(0.28))
                        }
                        groupButton(group)
                    }
                }
            }
        }
    }

    /// The open group and its accounts in one bordered card on a lighter
    /// surface (owner, 2 Dec 2026, design B): the earlier tint was a grey a
    /// few levels off the popover's and did not read as a group. The card is
    /// neutral rather than the vendor's colour because the rails inside it
    /// now carry health, and Claude's orange or OpenAI's green beside an
    /// amber or green rail would read as a verdict. Rows inside keep their
    /// columns where the rows outside put them (`cardInset`).
    private func expandedCard(_ group: ProviderGridPresentation.Group) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(spacing: 0) {
            groupButton(group, inset: Self.cardInset)
            Rectangle().fill(Self.cardEdge).frame(height: 1)
            ForEach(Array(group.pools.enumerated()), id: \.element.id) { index, pool in
                if index > 0 {
                    Rectangle().fill(Theme.onSurface.opacity(0.08)).frame(height: 0.5)
                        .padding(.leading, 8)
                }
                poolButton(pool, inset: Self.cardInset)
            }
        }
        .background(Theme.surfaceContainerHigh)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Self.cardEdge, lineWidth: 1))
        .padding(.horizontal, Self.cardInset)
        .padding(.vertical, 5)
    }

    static let cardInset: CGFloat = 6
    /// The open group header's tint, resting and hovered. Hovered stays at 7%:
    /// at 8.5% a spent bar's stripes fell to 2.94:1 against it in dark mode.
    static let openHeaderTint = 0.05
    static let openHeaderHoverTint = 0.07
    /// 3:1 against the card in both appearances, so the group reads as one.
    static let cardEdge = Theme.outline.opacity(0.75)
    static let railWidth: CGFloat = 2.5

    /// The left rail's colour for a row's health (owner, 2 Dec 2026). The
    /// verdict is also in the row's bars, captions and spoken label, so the
    /// rail is decoration and is hidden from VoiceOver.
    static func railColor(_ health: ProviderGridPresentation.Health) -> Color {
        switch health {
        case .healthy: Theme.healthy
        case .caution: Theme.cautionFill
        case .spent: Theme.errorBold
        // No verdict: present, but fainter than any verdict colour.
        case .unknown: Theme.outline.opacity(0.6)
        }
    }

    /// Full strength: at 80% the spent red fell under 3:1 on an open card.
    /// Inside the card the rail stands clear of its 10pt corners.
    private func rail(_ health: ProviderGridPresentation.Health, inCard: Bool) -> some View {
        Capsule()
            .fill(Self.railColor(health))
            .frame(width: Self.railWidth)
            .padding(.vertical, inCard ? 8 : 5)
            .padding(.leading, inCard ? 2.5 : 1.5)
            .accessibilityHidden(true)
    }

    private func groupButton(_ group: ProviderGridPresentation.Group, inset: CGFloat = 0) -> some View {
        let staleCount = group.pools.filter(\.isStale).count
        let isExpanded = expanded == group.id
        let isHovered = hoveredGroup == group.id
        return Button {
            expanded = isExpanded ? nil : group.id
        } label: {
            line(inset: inset) {
                // The counts ("2 usable · 3 blocked · 2 spent") are spoken, not
                // drawn (owner, 26 Nov 2026): the coverage dots under each
                // bar already say which pools answered, and a second status
                // line under every name made the card taller for a summary of
                // the rows below.
                identity(
                    group.title, subtitle: nil, vendor: group.id, status: .measured(.none),
                    spent: group.allSpent, reset: presentation.countdown(group.nextReturn), size: 23,
                    staleBadgeCount: staleCount
                )
                // Inside the open card the header steps in as its accounts do,
                // so its avatar and countdown tag clear the rail and the edge.
                .padding(.leading, inset > 0 ? 4 : 0)
                .accessibilityHidden(true)
            } figures: {
                if group.pools.count == 1, let pool = group.pools.first,
                   let column = pool.spanningColumn, let window = pool.windows[column] {
                    windowCell(window, label: column.label, stale: pool.isStale, dimmed: !pool.isCurrent)
                } else if group.pools.count == 1, let pool = group.pools.first,
                          pool.windows.isEmpty, let bar = pool.nonstandardPlanBar {
                    HStack(spacing: 7) {
                        Text(bar.label).font(.system(size: 10)).foregroundStyle(Theme.outline)
                        windowCell(GlancePresentation.window(for: bar, now: presentation.now),
                                   label: bar.label, stale: pool.isStale, showSpentPercent: true)
                    }
                } else {
                    // A group that publishes only one column draws that bar
                    // across the whole grid instead of leaving two columns as
                    // dashes (owner, 26 Nov 2026) — one window's shape is more
                    // useful than two empty slots.
                    let published = WindowColumn.allCases.compactMap { column in
                        group.summary(for: column).map { (column, $0) }
                    }
                    if published.count == 1, let only = published.first {
                        // No token beside the bar (owner, 26 Nov 2026): the
                        // countdown says which window it is — 6d is weekly,
                        // 29d monthly, 3h the 5-hour one — and the spoken
                        // label still names it. The bar keeps the whole grid.
                        summaryCell(only.1, column: only.0,
                                    coverage: group.coverage(for: only.0),
                                    detail: group.averageDetail(for: only.0),
                                    availability: group.inactiveWindowAvailability(for: only.0),
                                    stale: group.pools.count == 1 && group.pools[0].isStale,
                                    dimmed: group.pools.count == 1 && !group.pools[0].isCurrent)
                    } else {
                        columns { column in
                            if let summary = group.summary(for: column) {
                                summaryCell(summary, column: column, coverage: group.coverage(for: column),
                                            detail: group.averageDetail(for: column),
                                            availability: group.inactiveWindowAvailability(for: column),
                                            stale: group.pools.count == 1 && group.pools[0].isStale,
                                            dimmed: group.pools.count == 1 && !group.pools[0].isCurrent)
                            }
                        }
                    }
                }
            } trailing: {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isHovered || isExpanded ? Theme.onSurfaceVariant : Theme.outline)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 48)
            // Behind the content, so a spent avatar's countdown tag sits on
            // top of the rail instead of being cut by it.
            .background(alignment: .leading) { rail(group.health, inCard: inset > 0) }
            .background(
                isExpanded
                    ? Theme.onSurface.opacity(isHovered ? Self.openHeaderHoverTint : Self.openHeaderTint)
                    : (isHovered ? Theme.rowHover : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredGroup = $0 ? group.id : (hoveredGroup == group.id ? nil : hoveredGroup) }
        .accessibilityLabel(groupAccessibilityLabel(group))
        .accessibilityHint(isExpanded ? "Collapse accounts" : "Expand accounts")
    }

    private func poolButton(_ pool: ProviderGridPresentation.Pool, inset: CGFloat = 0) -> some View {
        let isHovered = hoveredPool == pool.id
        let captionInset = 14 - inset
        return Button { onSelect(pool.snapshot) } label: {
            VStack(alignment: .leading, spacing: 5) {
                line(inset: inset) {
                    identity(
                        pool.name, subtitle: pool.source, vendor: pool.snapshot.vendorId,
                        status: pool.snapshot.status, spent: pool.state == .spent,
                        reset: presentation.countdown(pool.returnsAt, stale: pool.isStale), size: 18
                    )
                    .padding(.leading, 4)
                } figures: {
                    if let column = pool.spanningColumn, let window = pool.windows[column] {
                        windowCell(window, label: column.label, stale: pool.isStale, dimmed: !pool.isCurrent)
                    } else if pool.state == .unreadable
                                || (pool.state == .spent && pool.windows.isEmpty && pool.nonstandardPlanBar == nil) {
                        // Text in the spent red uses `Theme.error`: errorBold
                        // is a fill colour and measures 4.08:1 as 11pt text
                        // on this row (3.58:1 hovered), under AA.
                        Text(pool.snapshot.status.unavailableReason?.headline
                             ?? (pool.state == .spent ? "Blocked" : "No quota reading"))
                            .font(.system(size: 11))
                            .foregroundStyle(pool.state == .spent ? Theme.error : Theme.outline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        columns { column in
                            if let window = pool.displayWindows[column] {
                                let showPercent = pool.displayWindows.values.filter(\.isSpent).count > 1
                                windowCell(window, label: column.label, stale: pool.isStale, showSpentPercent: showPercent, dimmed: !pool.isCurrent)
                            }
                        }
                    }
                }
                if pool.isStale || pool.isAwaitingReset || pool.state == .onBonus {
                    // The failed poll's own remedy, not just "refresh failed":
                    // a session that ended between polls is the ordinary case,
                    // and this line is the glance's only chance to say so.
                    Text(pool.isStale
                         ? (pool.snapshot.staleReading.map { "Last reading · \($0.reason.remedy)" }
                            ?? "Last reading · refresh failed")
                         : pool.isAwaitingReset ? "Window reset · awaiting a reading" : "On bonus allowance")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, captionInset)
                        .padding(.leading, 4)
                }
                if pool.state == .unreadable, let reason = pool.snapshot.status.unavailableReason {
                    switch reason {
                    case .unsupported:
                        // Its own block below already carries the vendor detail.
                        EmptyView()
                    default:
                        Text(reason.remedy)
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.outline)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, captionInset)
                            .padding(.leading, 4)
                    }
                }
                if pool.windows.isEmpty, case .unsupported(let detail)? = pool.snapshot.status.unavailableReason {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.outline)
                        .padding(.horizontal, captionInset)
                        .padding(.leading, 4)
                }
                ForEach(Array(pool.extraBars.enumerated()), id: \.offset) { _, bar in
                    let window = GlancePresentation.window(for: bar, now: presentation.now)
                    if bar.measuresElapsedTimeOnly || bar.primaryFraction == nil && !bar.isBlocked {
                        if let caption = bar.balanceCaption ?? bar.usedText ?? bar.resetText {
                            Text("\(bar.label) · \(caption)")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.outline)
                                .padding(.horizontal, captionInset)
                                .padding(.leading, 4)
                        }
                    } else {
                        // The shared `line`, so this bar keeps the trailing
                        // slot every row reserves and ends where theirs do.
                        line(inset: inset) {
                            // A model's reset tickets sit beside that model's
                            // line, in the account they reset (owner, 24 Nov 2026).
                            HStack(spacing: 4) {
                                Text(bar.label)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Theme.onSurfaceVariant)
                                if let tickets = MetricRowPresentation(snapshot: pool.snapshot, now: presentation.now)
                                    .modelResetCredits(for: bar.label) {
                                    ModelTicketsBadge(credits: tickets)
                                }
                            }
                            .padding(.leading, 4)
                        } figures: {
                            windowCell(window, label: bar.label, stale: pool.isStale, showSpentPercent: true)
                        }
                    }
                }
            }
            .padding(.vertical, 6)
            .frame(minHeight: 40)
            .background(alignment: .leading) { rail(pool.health, inCard: inset > 0) }
            .background(isHovered ? Theme.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredPool = $0 ? pool.id : (hoveredPool == pool.id ? nil : hoveredPool) }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open usage details")
    }

    /// A model's banked reset tickets, beside that model's line: one gold
    /// ticket per credit (capped, with an exact `+n`) and the soonest
    /// published expiry. Each ticket's tooltip gives its own expiry.
    struct ModelTicketsBadge: View {
        let credits: MetricRowPresentation.ResetCredits

        var body: some View {
            HStack(spacing: 2) {
                ForEach(0..<credits.tickets, id: \.self) { index in
                    GoldenTicketView(index: index)
                        .frame(width: 13)
                        .help(credits.expiryText(at: index, now: credits.now))
                }
                if credits.overflow > 0 {
                    Text("+\(credits.overflow)")
                }
                // The soonest published expiry, compact; nothing when none
                // was published (never the reset window's date).
                if let expiry = credits.expiries.compactMap({ $0 }).min(),
                   let compact = ResetCountdownBadge.compact(expiry, now: credits.now) {
                    Text(compact)
                }
            }
            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(Theme.onSurfaceVariant)
            .accessibilityLabel(credits.spoken)
        }
    }

    private func identity(
        _ title: String, subtitle: String?, vendor: VendorIdentifier, status: ProviderStatus,
        spent: Bool, reset: String?, size: CGFloat, staleBadgeCount: Int = 0
    ) -> some View {
        HStack(spacing: 8) {
            VendorAvatarView(
                vendorId: vendor, status: status, isExhausted: spent,
                exhaustedReset: reset, showsResetOverlay: true, size: size
            )
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    // Names and status lines wrap rather than clip: the
                    // column is 136pt, and a long account name or a mixed
                    // "2 usable · 3 blocked · 2 spent" status was cut on one
                    // line three rounds running. A taller row is honest; an
                    // ellipsis hides the one word the user opened this for.
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.onSurface)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                    if staleBadgeCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(Theme.tertiary)
                            // Text colour, not amber: amber on its own wash
                            // measured 3.8:1 in light mode (review of 2 Dec
                            // 2026). The glyph and wash carry the warning.
                            Text("\(staleBadgeCount)")
                                .font(.system(size: 9, weight: .bold).monospacedDigit())
                                .foregroundStyle(Theme.onSurface)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.tertiary.opacity(0.16)))
                        .fixedSize()
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.outline)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// `inset` is how far an open group's card already sits in from the edge,
    /// so the rows inside it keep their columns under the header's.
    private func line<Name: View, Figures: View, Trailing: View>(
        inset: CGFloat = 0,
        @ViewBuilder name: () -> Name, @ViewBuilder figures: () -> Figures,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 7) {
            name().frame(width: nameWidth, alignment: .leading)
            figures().frame(maxWidth: .infinity, alignment: .leading)
            trailing().frame(width: 8)
        }
        .padding(.horizontal, 14 - inset)
    }

    private func line<Name: View, Figures: View>(
        inset: CGFloat = 0,
        @ViewBuilder _ name: () -> Name, @ViewBuilder figures: () -> Figures
    ) -> some View {
        // Zero height: a bare `Color.clear` takes any height it is offered,
        // which let the header row and a model line soak up or give away the
        // popover's slack and squeezed the open group's card.
        line(inset: inset, name: name, figures: figures) { Color.clear.frame(height: 0) }
    }

    private func columns<Cell: View>(@ViewBuilder _ cell: @escaping (WindowColumn) -> Cell) -> some View {
        HStack(spacing: 7) {
            ForEach(WindowColumn.allCases) { column in
                ZStack {
                    Color.clear.frame(height: 0)
                    cell(column)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func groupAccessibilityLabel(_ group: ProviderGridPresentation.Group) -> String {
        var parts = [group.title, group.subtitle].compactMap { $0 }
        let single = group.pools.count == 1 ? group.pools.first : nil
        if let single, single.windows.isEmpty, let bar = single.nonstandardPlanBar {
            let window = GlancePresentation.window(for: bar, now: presentation.now)
            if window.isSpent {
                parts.append("\(bar.label), \(spentDescription(window))")
            } else if let used = window.used {
                parts.append("\(bar.label), \(GlancePresentation.usedPercentSpoken(used)) used")
            }
            if let reset = presentation.countdown(bar.resetsAt, stale: single.isStale) {
                parts.append(ResetCountdownBadge.spokenClause(forCompact: reset))
            }
        }
        let spokenColumns = single?.spanningColumn.map { [$0] } ?? WindowColumn.allCases
        for column in spokenColumns {
            guard let summary = group.summary(for: column) else { continue }
            let result: String
            let reset: Date?
            switch summary {
            case .average(let remaining, let reported, let count):
                result = "\(GlancePresentation.usedPercentSpoken(1 - remaining)) used across \(reported) of \(count) pools"
                    + group.averageDetail(for: column)
                    + group.inactiveWindowAvailability(for: column)
                reset = nil
            case .spent(let next, let exhausted, let blocked):
                result = exhausted && !blocked ? "all spent" : "all blocked or spent"
                reset = next
            case .window(let window):
                if window.isSpent {
                    result = spentDescription(window)
                } else if let used = window.used {
                    result = "\(GlancePresentation.usedPercentSpoken(used)) used"
                } else {
                    continue
                }
                reset = window.bar.resetsAt
            }
            let resetText = presentation.countdown(reset, stale: single?.isStale == true)
                .map { ", " + ResetCountdownBadge.spokenClause(forCompact: $0) } ?? ""
            parts.append("\(column.spokenName), \(result)\(resetText)")
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private func summaryCell(_ summary: ProviderGridPresentation.Summary, column: WindowColumn,
                             coverage: [Bool], detail: String, availability: String, stale: Bool,
                             dimmed: Bool = false) -> some View {
        switch summary {
        case .window(let window):
            windowCell(window, label: column.label, stale: stale, dimmed: dimmed || stale)
        case .spent(let reset, let allMeasuredExhausted, let includesBlocked):
            spentCell(allMeasuredExhausted ? "100%" : "Blocked", reset: presentation.countdown(reset),
                      spoken: "\(column.spokenName), \(includesBlocked ? "all blocked or spent" : "all spent")",
                      showsBlockedGlyph: allMeasuredExhausted && includesBlocked)
        case .average(let remaining, let reported, let count):
            // A bar, not a percentage (owner, 26 Nov 2026): the group's share
            // used is the same figure every pool row draws as a track, and the
            // "avg · 2/4" caption becomes one dot per pool — green where that
            // pool brings headroom to this window, red where it brings none.
            let window = GlancePresentation.window(
                for: DualBarMetrics(primaryFraction: 1 - remaining, label: column.label),
                now: presentation.now)
            VStack(alignment: .leading, spacing: 3) {
                UsageBar(window: window, height: trackHeight)
                // The dots follow the pools' own order, so each one maps to a
                // row; a count alone would colour the first N by index. A short
                // array pads red, never green: an unknown pool does not get the
                // colour that claims headroom (review of #226).
                coverageDots(coverage.count >= count
                    ? Array(coverage.prefix(count))
                    : coverage + Array(repeating: false, count: count - coverage.count))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(column.spokenName): \(GlancePresentation.usedPercentSpoken(1 - remaining)) used across \(reported) of \(count) pools"
                + detail + availability)
        }
    }

    /// One dot per pool in an averaged column: filled where the pool brings
    /// headroom of its own to this window, a hollow ring where it brings none —
    /// no reading, a blocked or stale one, or spent on a window at least as
    /// long. A pool spent on a longer window still counts toward the average,
    /// at zero; its dot is the ring all the same. The shape carries the state
    /// as well as the colour, which is what the row's spoken label says in
    /// words (WCAG 1.4.1: colour alone is not a channel).
    private func coverageDots(_ coverage: [Bool]) -> some View {
        HStack(spacing: 2.5) {
            ForEach(Array(coverage.enumerated()), id: \.offset) { _, reported in
                Circle()
                    .fill(reported ? Theme.healthy : .clear)
                    .overlay {
                        if !reported {
                            Circle().strokeBorder(Theme.error, lineWidth: 1)
                        }
                    }
                    .frame(width: 4.5, height: 4.5)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func windowCell(
        _ window: ProviderGridPresentation.Window, label: String, stale: Bool, showSpentPercent: Bool = false,
        dimmed: Bool? = nil
    ) -> some View {
        let reset = presentation.countdown(window.bar.resetsAt, stale: stale)
        if window.isSpent {
            let exhausted = WindowGridPresentation.isExhausted(window.bar)
            let title = exhausted ? (showSpentPercent ? "100%" : label) : "Blocked"
            spentCell(title, reset: reset, spoken: "\(label), \(spentDescription(window))",
                      showsBlockedGlyph: exhausted && window.bar.isBlocked)
        } else if let used = window.used {
            VStack(alignment: .leading, spacing: 3) {
                // Dim only the bar track/fill on readings that do not describe
                // now (stale, or a window reset with no reading since), never
                // the caption text: dimming Theme.outline dropped it below AA.
                UsageBar(window: window, height: trackHeight, dimmed: dimmed ?? stale)
                // Always printed, 0% included: an empty bar with no figure
                // reads as "no reading".
                meterCaption(GlancePresentation.usedPercentText(used),
                             reset: reset, color: GlanceColors.text(for: window))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([ "\(label), \(GlancePresentation.usedPercentSpoken(used)) used",
                                 reset.map(ResetCountdownBadge.spokenClause(forCompact:)) ].compactMap { $0 }.joined(separator: ", "))
        }
    }

    private func spentDescription(_ window: ProviderGridPresentation.Window) -> String {
        if WindowGridPresentation.isExhausted(window.bar) {
            return window.bar.isBlocked ? "100 percent used, blocked" : "100 percent used"
        }
        return "blocked"
    }

    /// A spent track is never dimmed: its stripes are the state's pattern and
    /// at 55% they fell under 3:1. A stale spent row says so in words.
    private func spentCell(_ title: String, reset: String?, spoken: String, showsBlockedGlyph: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            SpentTrack()
                .frame(height: trackHeight)
                .accessibilityHidden(true)
            meterCaption(title, reset: reset, color: Theme.error, showsBlockedGlyph: showsBlockedGlyph)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken + (reset.map { ", " + ResetCountdownBadge.spokenClause(forCompact: $0) } ?? ""))
    }

    private func meterCaption(_ label: String?, reset: String?, color: Color, showsBlockedGlyph: Bool = false) -> some View {
        HStack(spacing: 3) {
            if showsBlockedGlyph {
                BlockedGlyph(color: color, size: 8)
            }
            if let label {
                Text(label).fontWeight(.semibold).foregroundStyle(color)
            }
            Spacer(minLength: 0)
            if let reset {
                Text(reset).foregroundStyle(Theme.outline)
            }
        }
        .font(.system(size: 10).monospacedDigit())
        .lineLimit(1)
    }
}
