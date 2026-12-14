import Foundation
import QuotaBarCore

/// Groups the routes the owner uses for the same model family. Each route
/// retains its own snapshot and inspector identity.
struct ProviderGridPresentation {
    typealias Window = GlancePresentation.Window
    typealias PoolState = GlancePresentation.PoolState

    struct Pool: Identifiable {
        let snapshot: QuotaSnapshot
        let name: String
        let source: String?
        let windows: [WindowColumn: Window]
        let extraBars: [DualBarMetrics]
        let state: PoolState
        let returnsAt: Date?

        /// `GlancePresentation.Pool.freshness`, so this row and the pick agree.
        let freshness: GlancePresentation.Freshness

        var id: String { snapshot.id }
        var isStale: Bool { snapshot.staleReading != nil }
        /// A window reset with no reading since; its figure is the old window's.
        var isAwaitingReset: Bool { freshness == .awaitingReset }
        /// Its figures describe now (`GlancePresentation.Freshness.current`).
        var isCurrent: Bool { freshness == .current }
        var isUsable: Bool { freshness == .current && (state == .usable || state == .onBonus) }
        var isSpent: Bool { !isStale && state == .spent }
        /// True when the pool is unusable because the vendor blocked it — the
        /// account badge or a plan window — rather than the user exhausting
        /// measured quota. `GlancePresentation.Pool.isBlocked` is the one
        /// definition; this pool only adds that it is spent and current.
        let blocksPool: Bool
        var isBlocked: Bool { isSpent && blocksPool }

        var nonstandardPlanBar: DualBarMetrics? {
            extraBars.first {
                $0.allowanceRole == .plan && !$0.measuresElapsedTimeOnly
                    && ($0.primaryFraction != nil || $0.isBlocked)
                    && WindowColumn.column(forLabel: $0.label) == nil
            }
        }

        /// A pool's single measured plan window takes the lane, as its group's
        /// does (owner, 15 Dec 2026: a Codex account drew its week in the
        /// middle column while the group above drew it full width). An
        /// exhausted month also takes it, as does an exhausted week with no
        /// exhausted short window or monthly reading to show.
        var spanningColumn: WindowColumn? {
            if windows.count == 1, let only = windows.first,
               only.value.remaining != nil, !only.value.bar.isBlocked { return only.key }
            if let month = windows[.monthly], WindowGridPresentation.isExhausted(month.bar) { return .monthly }
            if let week = windows[.weekly], WindowGridPresentation.isExhausted(week.bar),
               windows[.monthly] == nil, windows[.fiveHour]?.isSpent != true { return .weekly }
            return nil
        }

        /// What the row draws: a 5H column a spent week hides from its row.
        /// The group's columns do not read this — a window the row hides is
        /// still counted there, at zero (`headroom(for:)`).
        var displayWindows: [WindowColumn: Window] {
            guard let week = windows[.weekly], WindowGridPresentation.isExhausted(week.bar),
                  windows[.fiveHour]?.isSpent != true else { return windows }
            return windows.filter { $0.key != .fiveHour }
        }

        /// The share of `column` this pool brings to the group's average: its
        /// own published figure, or 0 when a longer window is spent or blocked
        /// — a pool that cannot take a job has no shorter headroom either, so
        /// a spent month empties the week and the 5H window, and a spent week
        /// empties the 5H window (owner, 26 Nov 2026). Exhaustion runs downward
        /// only: a spent 5H window resets within the hour and leaves the week
        /// and the month alone.
        ///
        /// A pool the vendor says has no window in `column` brings its next
        /// longer window's figure instead (owner, 2 Dec 2026): a pool with no
        /// 5H cap can still take a five-hour job, up to what its week has left.
        /// Leaving it out averaged the 5H column over only the spent pools and
        /// drew a group with a usable account as 100% used. The substitute is
        /// that window's measured figure, never an invented one, and only the
        /// group's average reads it: the pool's own row still draws nothing in
        /// a column it does not publish.
        ///
        /// Nil when the pool published nothing for the column or any longer
        /// one, is not current, or the vendor blocked that window itself: a
        /// blocked figure is the vendor's, not headroom.
        func headroom(for column: WindowColumn) -> Double? {
            guard isCurrent else { return nil }
            let longerSpent = windows.contains { $0.key.rawValue > column.rawValue && $0.value.isSpent }
            if let window = windows[column] {
                guard !window.bar.isBlocked else { return nil }
                return window.isSpent || longerSpent ? 0 : window.remaining
            }
            guard let next = windows.filter({ $0.key.rawValue > column.rawValue })
                .min(by: { $0.key.rawValue < $1.key.rawValue })?.value else { return nil }
            // A spent longer window is measured, and it empties every shorter
            // one whether or not that one was read.
            if longerSpent { return 0 }
            guard confirmsNoWindow(in: column) else { return nil }
            return next.remaining
        }

        /// Whether the vendor said this pool has no window in `column`, rather
        /// than its reading being lost. Only then may a longer window's
        /// headroom stand in (review of 2 Dec 2026): an absent column is
        /// otherwise indistinguishable from one the decoder dropped (OpenCode
        /// Go omits a rolling window that carries no percentage), and drawing
        /// the week's headroom for it would be a synthesised figure. Claude
        /// publishes `five_hour: null` for a window not yet started, and the
        /// decoder keeps that apart from an omitted or malformed one
        /// (`claudeFiveHourInactive`); no other vendor states an absence yet.
        private func confirmsNoWindow(in column: WindowColumn) -> Bool {
            snapshot.vendorId == .claude && column == .fiveHour && snapshot.claudeFiveHourInactive
        }

        /// This pool brings its longer window's headroom to `column`. A pool
        /// at zero because that window is spent is counted as spent instead.
        func standsIn(for column: WindowColumn) -> Bool {
            windows[column] == nil && (headroom(for: column) ?? 0) > 0
        }

        /// It counts at zero in `column` because the vendor blocked a longer
        /// window, not because the pool used it up.
        func isZeroByBlock(in column: WindowColumn) -> Bool {
            headroom(for: column) == 0
                && windows[column]?.isSpent != true
                && windows.contains { $0.key.rawValue > column.rawValue && $0.value.bar.isBlocked }
        }

        /// Availability in an inactive window belongs to the dots alone.
        /// There is no published short-window fraction to add to the average.
        var canStartClaudeFiveHourWindow: Bool {
            snapshot.vendorId == .claude && snapshot.claudeFiveHourInactive
                && snapshot.status.confidence == .measured
                && isCurrent && state == .usable && windows[.fiveHour] == nil
        }

        /// The rail's verdict for this row: spent or blocked is red, a usable
        /// pool on its bonus or with a plan window drawn amber or coral is
        /// amber, any other usable pool is green. A pool whose figures do not
        /// describe now (stale, awaiting a reading, unreadable) has no verdict:
        /// failure must never render as health.
        var health: Health {
            // Freshness first: a spent window whose reset has passed is
            // awaiting a reading, not still spent (review of 2 Dec 2026).
            guard isCurrent else { return .unknown }
            if isSpent { return .spent }
            guard isUsable else { return .unknown }
            if state == .onBonus { return .caution }
            let plan = Array(windows.values) + (nonstandardPlanBar.map {
                [GlancePresentation.window(for: $0, now: now)]
            } ?? [])
            return plan.contains(where: GlanceColors.isCaution) ? .caution : .healthy
        }

        func offersHeadroom(for column: WindowColumn) -> Bool {
            if column == .fiveHour, canStartClaudeFiveHourWindow { return true }
            return (headroom(for: column) ?? 0) > 0
        }

        private let now: Date

        init(snapshot: QuotaSnapshot, group: VendorIdentifier, now: Date) {
            self.snapshot = snapshot
            self.now = now
            let pool = GlancePresentation.pool(for: snapshot, now: now, ambiguous: false)
            state = pool?.state ?? .unreadable
            returnsAt = pool?.returnsAt
            blocksPool = pool?.isBlocked ?? snapshot.isAccountBlocked
            freshness = pool?.freshness ?? (snapshot.staleReading != nil ? .stale : .current)

            if snapshot.vendorId == .antigravityClaude {
                name = snapshot.antigravityAccount?.name ?? snapshot.displayName
                source = ["Claude/GPT pool", ProviderGridPresentation.route(for: snapshot)].compactMap { $0 }.joined(separator: " · ")
            } else if snapshot.vendorId == .claude {
                name = pool?.name ?? snapshot.displayName
                source = name == "Claude Code" ? nil : "Claude Code"
            } else if snapshot.vendorId == .openai {
                name = snapshot.planName ?? "ChatGPT"
                source = snapshot.planName == nil ? nil : "ChatGPT"
            } else if snapshot.vendorId == .gemini || snapshot.vendorId == .antigravityArgon {
                // Gemini and Argon share one group, so the line names the
                // model, then the route that read it: AGY (this Mac's Google
                // sign-in) or the CLI Proxy. Owner, 24 Nov 2026.
                name = snapshot.antigravityAccount?.name ?? snapshot.rowTitle
                let model = snapshot.vendorId == .antigravityArgon ? "Argon" : "Gemini"
                source = [model, ProviderGridPresentation.route(for: snapshot)].compactMap { $0 }.joined(separator: " · ")
            } else if snapshot.vendorId == .opencode {
                name = snapshot.rowTitle
                source = snapshot.planName ?? "OpenCode Go"
            } else if snapshot.vendorId == .opendesign {
                if let connection = OpenDesignConnection(displayName: snapshot.rowTitle) {
                    name = snapshot.vendorId.displayName
                    source = connection.title
                } else {
                    name = snapshot.rowTitle
                    source = name == snapshot.vendorId.displayName ? nil : snapshot.vendorId.displayName
                }
            } else {
                name = snapshot.rowTitle
                source = group == snapshot.vendorId || snapshot.rowTitle == snapshot.vendorId.displayName
                    ? nil : GlancePresentation.serviceName(for: snapshot.vendorId)
            }

            // An account the vendor blocked on its badge blocks every window it
            // reads, whatever percentage each shows: the cells, the group's
            // spent roll-up, its averages and the spoken labels then all read
            // the block from the bar, the one place they already look. Drawn
            // as plain percentages these read as healthy green bars beside a
            // red-ringed avatar.
            // Under an account block, a window's reset is not when the block
            // lifts, and "⊘ MO 2d" beside "1 blocked" read as the unblock date.
            // The cells then show the block and no countdown; the inspector's
            // window lines still give each window's own reset, labelled as such.
            // A block the vendor dated (`accountBlockDatedByBarLabel`, or a window it
            // blocked itself) is the exception: that reset *is* the block's
            // end, so the cell keeps it.
            let poolWindows = (pool?.windows ?? []).map { window -> Window in
                guard snapshot.isAccountBlocked else { return window }
                var bar = snapshot.applyingAccountBlock(to: window.bar)
                // A dated block keeps its pool's reset: that date is the
                // block's published end, and the cell draws it.
                if !snapshot.accountBlockResetIsTheBlocksEnd(window.bar) { bar.resetsAt = nil }
                return GlancePresentation.window(for: bar, now: now)
            }
            var columns: [WindowColumn: Window] = [:]
            for window in poolWindows {
                guard window.remaining != nil || window.bar.isBlocked,
                      let column = WindowColumn.column(forLabel: window.bar.label),
                      columns[column] == nil else { continue }
                columns[column] = window
            }
            windows = columns
            let supplements = snapshot.displayBars.filter {
                $0.allowanceRole != .plan || $0.measuresElapsedTimeOnly
                    || WindowColumn.column(forLabel: $0.label) == nil
            }
            extraBars = supplements + (state == .usable ? snapshot.scopedBars : [])
        }
    }

    /// What a row's left rail says (owner, 2 Dec 2026). `unknown` draws a
    /// neutral rail: no reading is not a verdict either way.
    enum Health: Equatable {
        case healthy, caution, spent, unknown
    }

    enum Summary: Equatable {
        case window(Window)
        case average(remaining: Double, reported: Int, count: Int)
        case spent(reset: Date?, allMeasuredExhausted: Bool, includesBlocked: Bool)
    }

    struct Group: Identifiable {
        let id: VendorIdentifier
        let pools: [Pool]

        var title: String {
            switch id {
            case .claude: "Claude"
            case .gemini: "Gemini"
            case .antigravityArgon: "Argon"
            default: GlancePresentation.serviceName(for: id)
            }
        }

        var allSpent: Bool { !pools.isEmpty && pools.allSatisfy(\.isSpent) }

        /// The group's rail answers "can I start a job here?", so it takes its
        /// best pool's verdict: one healthy account makes the group green.
        /// Red only when no pool is usable and one is confirmed spent, as the
        /// menu bar claims; spent beside unreadable pools is not "all spent".
        var health: Health {
            let verdicts = pools.map(\.health)
            if verdicts.contains(.healthy) { return .healthy }
            if verdicts.contains(.caution) { return .caution }
            if verdicts.contains(.spent) { return .spent }
            return .unknown
        }
        var nextReturn: Date? { allSpent ? pools.compactMap(\.returnsAt).min() : nil }

        /// The group's status in words — "2 usable · 3 blocked · 2 spent" — for
        /// the row's accessibility label and the tooltip only. It is not drawn
        /// (owner, 26 Nov 2026): the coverage dots under each bar already show
        /// which pools answered, and a status line under every name made the
        /// card taller for a summary of the rows below.
        var subtitle: String? { statusParts?.joined(separator: " · ") }

        private var statusParts: [String]? {
            if pools.isEmpty { return nil }
            let blocked = pools.filter(\.isBlocked).count
            let exhausted = pools.filter { $0.isSpent && !$0.isBlocked }.count
            if allSpent {
                if blocked == pools.count {
                    return [pools.count == 1 ? "1 blocked" : "All \(pools.count) blocked"]
                }
                if exhausted == pools.count {
                    return [pools.count == 1 ? "1 spent" : "All \(pools.count) spent"]
                }
                return ["\(blocked) blocked", "\(exhausted) spent"]
            }
            // A pool running on its bonus is named so, not counted "usable"
            // beside its own spent plan bar: the job would spend a bonus that
            // expires.
            let onBonus = pools.filter { $0.isUsable && $0.state == .onBonus }.count
            let usable = pools.filter(\.isUsable).count - onBonus
            let stale = pools.filter(\.isStale).count
            let awaiting = pools.filter { $0.isAwaitingReset && !$0.isSpent }.count
            let unreadable = pools.count - usable - onBonus - blocked - exhausted - stale - awaiting
            return ["\(usable) usable",
                    onBonus > 0 ? "\(onBonus) on bonus" : nil,
                    blocked > 0 ? "\(blocked) blocked" : nil,
                    exhausted > 0 ? "\(exhausted) spent" : nil,
                    stale > 0 ? "\(stale) stale" : nil,
                    awaiting > 0 ? "\(awaiting) awaiting reading" : nil,
                    unreadable > 0 ? "\(unreadable) unreadable" : nil]
                .compactMap { $0 }
        }

        /// One dot per pool, in the order the group lists them — the same order
        /// the expanded rows use. Green where the pool brings headroom of its
        /// own to the window, red where it gives you nothing here.
        func coverage(for column: WindowColumn) -> [Bool] {
            pools.map { $0.offersHeadroom(for: column) }
        }

        func inactiveWindowAvailability(for column: WindowColumn) -> String {
            guard column == .fiveHour else { return "" }
            let count = pools.filter(\.canStartClaudeFiveHourWindow).count
            guard count > 0 else { return "" }
            return ", \(count) \(count == 1 ? "pool" : "pools") available to start a five-hour session"
        }

        /// Pools counted in the column's average at 0 — spent, or emptied by a
        /// spent longer window. They are the red dots that still count toward
        /// the average, and the spoken label says how many there are.
        func spentCount(for column: WindowColumn) -> Int {
            pools.filter { $0.headroom(for: column) == 0 && !$0.isZeroByBlock(in: column) }.count
        }

        /// Pools counted at 0 because the vendor blocked a longer window; the
        /// spoken label names them apart from pools that used theirs up.
        func blockedCount(for column: WindowColumn) -> Int {
            pools.filter { $0.isZeroByBlock(in: column) }.count
        }

        /// Pools whose figure in this column is a longer window's, so the
        /// spoken label can say the average borrows it.
        func standInCount(for column: WindowColumn) -> Int {
            pools.filter { $0.standsIn(for: column) }.count
        }

        /// What an averaged column's spoken label adds after "N% used across
        /// R of C pools": how many count at zero and why, and how many bring a
        /// longer window's figure. One wording for the row and the cell.
        func averageDetail(for column: WindowColumn) -> String {
            let spent = spentCount(for: column), blocked = blockedCount(for: column)
            let standIns = standInCount(for: column)
            var parts: [String] = []
            if spent > 0 { parts.append("\(spent) of them spent") }
            if blocked > 0 { parts.append("\(blocked) blocked") }
            if standIns == 1 {
                parts.append("1 has no \(column.spokenName) window and counts its longer one")
            } else if standIns > 1 {
                parts.append("\(standIns) have no \(column.spokenName) window and count their longer ones")
            }
            return parts.map { ", " + $0 }.joined()
        }

        func summary(for column: WindowColumn) -> Summary? {
            if pools.count == 1 { return pools[0].windows[column].map(Summary.window) }
            // What every column counts (`headroom(for:)`), not what a row
            // draws: a pool whose month is spent fills its row's lane alone,
            // but its week and 5H windows still count here as exhausted.
            let current = pools.filter { $0.freshness == .current }
            let published = current.compactMap { $0.windows[column] }
            guard !published.isEmpty else { return nil }
            if published.count == pools.count, published.allSatisfy(\.isSpent) {
                return .spent(
                    reset: published.compactMap(\.bar.resetsAt).min(),
                    allMeasuredExhausted: published.allSatisfy { WindowGridPresentation.isExhausted($0.bar) },
                    includesBlocked: published.contains { $0.bar.isBlocked }
                )
            }
            let headroom = current.compactMap { $0.headroom(for: column) }
            guard !headroom.isEmpty else { return nil }
            return .average(remaining: headroom.reduce(0, +) / Double(headroom.count),
                            reported: headroom.count, count: pools.count)
        }
    }

    let groups: [Group]
    let now: Date

    init(snapshots: [QuotaSnapshot], serviceOrder: [VendorIdentifier], now: Date) {
        self.now = now
        let visible = snapshots.filter(Self.isVisible)
        let grouped = Dictionary(grouping: visible, by: { Self.groupID(for: $0.vendorId) })
        var seen: Set<VendorIdentifier> = []
        let order = (serviceOrder + visible.map(\.vendorId)).map(Self.groupID(for:)).filter { seen.insert($0).inserted }
        // Direct balances (OpenRouter, DeepSeek's own API credit) live in the
        // Wallet only (owner, 24 Nov 2026), so a group needs a quota pool to
        // appear here.
        groups = order.compactMap { id in
            guard let snapshots = grouped[id] else { return nil }
            let pools = snapshots.filter { !Self.isDirectBalance($0) }
                .map { Pool(snapshot: $0, group: id, now: now) }
            guard !pools.isEmpty else { return nil }
            return Group(id: id, pools: pools)
        }
    }

    static func groupID(for vendor: VendorIdentifier) -> VendorIdentifier {
        switch vendor {
        case .antigravityClaude: .claude
        case .antigravityArgon: .gemini
        case .opencode, .commandcode, .opendesign: .deepseek
        default: vendor
        }
    }

    /// The route that read an Antigravity pool: "AGY" (this Mac's Google
    /// sign-in) or "CLI Proxy". The reading's own source first, since it is
    /// the route actually used; the account's known routes when no reading
    /// arrived. Nil when neither names one.
    static func route(for snapshot: QuotaSnapshot) -> String? {
        let label = snapshot.cliSource ?? snapshot.antigravityAccount?.sourceLabel ?? ""
        let routes = [label.contains("Google OAuth") ? "AGY" : nil,
                      label.contains("CLI Proxy") ? "CLI Proxy" : nil].compactMap { $0 }
        return routes.isEmpty ? nil : routes.joined(separator: " + ")
    }

    static func isDirectBalance(_ snapshot: QuotaSnapshot) -> Bool {
        if snapshot.vendorId == .deepseek { return true }
        guard !snapshot.quotaBars.contains(where: { $0.allowanceRole == .plan }) else { return false }
        switch snapshot.metric {
        case .currency, .credits: return true
        default: return snapshot.category == .apiSpendAndCredits
        }
    }

    private static func isVisible(_ snapshot: QuotaSnapshot) -> Bool {
        guard snapshot.category != .developerLimits else { return false }
        guard snapshot.status.unavailableReason == .notConfigured else { return true }
        return snapshot.claudeAccount != nil || snapshot.id.hasPrefix(ClaudeAccount.instancePrefix)
            || snapshot.antigravityAccount != nil
    }

    func countdown(_ date: Date?, stale: Bool = false) -> String? {
        guard let date else { return nil }
        if stale && date <= now { return nil }
        return ResetCountdownBadge.compact(date, now: now)
    }
}
