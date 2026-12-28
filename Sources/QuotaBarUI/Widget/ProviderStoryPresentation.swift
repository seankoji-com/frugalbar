import Foundation
import QuotaBarCore

/// The desktop widget's story about one pool (owner, 23 Nov 2026: "a
/// detailed view that tells a story about the provider").
///
/// Plain sentences built only from what was measured or published: the
/// fraction, the window's reset and length, recorded history and recorded
/// events. Each sentence that projects (the run-out) names its basis; nothing
/// else projects. Units follow the glance: "% left", one time unit.
struct ProviderStoryPresentation: Equatable, Sendable {

    enum Tone: Equatable, Sendable { case good, caution, spent, unknown }

    struct Line: Equatable, Sendable, Identifiable {
        var id: String { symbol + text }
        let symbol: String
        let text: String
        var tone: Tone = .good
    }

    let poolID: String
    let title: String
    let subtitle: String
    /// "Your top pick right now", "Ranked 4th among recommended pools", "Back in 39h".
    let standing: String
    let tone: Tone
    /// The window the story is about, and its "% left" (nil when unmeasured).
    let window: GlancePresentation.Window?
    let windowName: String?
    /// The header's large "% left": the story window's remaining share, only
    /// while that window is unspent and its published reset has not passed.
    /// After the reset the figure is the ended window's, and printing it as
    /// "35% weekly left" read as headroom in a window nobody has measured.
    let heroRemaining: Double?
    let lines: [Line]

    init(pool: GlancePresentation.Pool, glance: GlancePresentation,
         readings: [QuotaHistoryStore.ReadingRecord]?, now: Date) {
        poolID = pool.id
        title = pool.name == pool.service ? pool.service : pool.name
        let plan = pool.snapshot.claudeAccount != nil ? (pool.snapshot.planName ?? "") : pool.snapshot.shortPlanName
        // "OpenCode Go Plus" already names its service: say it once.
        let service: String? = pool.name == pool.service || plan.hasPrefix(pool.service) ? nil : pool.service
        subtitle = ([service, plan.isEmpty ? nil : plan].compactMap { $0 }).joined(separator: " · ")

        let rank = glance.ranking.firstIndex { $0.pool.id == pool.id }
        let entry = glance.backSoon.first { $0.pool.id == pool.id }
        // The window the story follows: the pick's window that runs out first
        // (`Pick.leadWindow`, as the menu bar), else the spent window, else
        // the pool's least-remaining long window, or a shorter one that is
        // low beside it: the same rule, whether or not the pool is a pick.
        // A block the vendor dated is about one window: tell that window, or
        // the story would name a sibling's reset as the block's end. Each step
        // is typed separately: one chained expression here exceeded Xcode 16's
        // type-checking limit and failed CI before the tests ran.
        // A dated block steers the story to the window its return belongs to,
        // and an undated one keeps following the ranking. The gate is the
        // snapshot's own fact (`accountBlockHasPublishedReturn`); the window is
        // the one it names, which is a plan bar `pool.windows` holds.
        let datingLabel = pool.snapshot.accountBlockDatedWindowLabel
        let datedWindow: GlancePresentation.Window? = pool.snapshot.accountBlockHasPublishedReturn
            ? pool.windows.first(where: { $0.bar.label == datingLabel })
            : nil
        let rankedWindow: GlancePresentation.Window? = rank.map { index in
            glance.ranking[index].leadWindow
        }
        let spentWindow: GlancePresentation.Window? = pool.windows.first(where: { $0.isSpent })
        let leastLong: GlancePresentation.Window? = pool.windows
            .filter({ $0.isLong })
            .min(by: { lhs, rhs in (lhs.remaining ?? 2) < (rhs.remaining ?? 2) })
        let longWindow: GlancePresentation.Window? = leastLong.flatMap { pool.tightShortWindow(beside: $0) } ?? leastLong
        let chosen: GlancePresentation.Window? = datedWindow
            ?? rankedWindow
            ?? spentWindow
            ?? longWindow
            ?? pool.windows.first
        window = chosen
        heroRemaining = chosen.flatMap { !$0.isSpent && !$0.isExpired ? $0.remaining : nil }
        windowName = chosen.map { WindowColumn.column(forLabel: $0.bar.label)?.spokenName ?? $0.bar.label }

        let isTight = rank.map { glance.ranking[$0].tightShortWindow != nil } ?? false
        switch (rank, entry, pool.state) {
        case (let r?, _, _) where glance.ranking[r].isCaveat:
            standing = "Best of what's left: nothing has 20% to spare"
            tone = .caution
        case (let r?, _, _) where isTight:
            standing = (r == 0 ? "Your top pick" : "Ranked \(Self.ordinal(r + 1))")
                + ", but its \(windowName ?? "shorter") window is low"
            tone = .caution
        case (0?, _, _):
            standing = "Your top pick right now"
            tone = pool.isAheadOfPace ? .caution : .good
        case (let r?, _, _):
            standing = "Ranked \(Self.ordinal(r + 1)) among recommended pools"
            tone = pool.isAheadOfPace ? .caution : .good
        case (_, let e?, _):
            standing = e.pool.returnsAt != nil && !e.returnText.hasPrefix("Reset passed")
                ? "\(e.isBlocked ? "Blocked" : "Spent") · back in \(e.returnText)"
                : (e.isBlocked ? "Blocked · \(e.returnText.lowercased())" : e.returnText)
            tone = .spent
        case (_, _, .unreadable):
            standing = pool.snapshot.status.unavailableReason?.headline ?? "No reading"
            tone = .unknown
        case (_, _, .onBonus):
            standing = "Plan spent · running on its bonus allowance"
            tone = .caution
        case _ where pool.freshness == .awaitingReset:
            // Not a pick because a published reset has passed with no reading
            // since (`GlancePresentation.Freshness`), not because of its floor.
            standing = "Window reset · awaiting a reading"
            tone = .unknown
        default:
            standing = pool.isStale ? "Figures from an earlier poll" : "Usable, below the 20% floor"
            tone = pool.isStale ? .unknown : .caution
        }

        var lines: [Line] = []
        if pool.isStale, let stale = pool.snapshot.staleReading {
            lines.append(Line(symbol: "clock.badge.exclamationmark",
                text: "The last poll failed (\(stale.reason.headline.lowercased())). These figures are from "
                    + MetricDetailPresentation.clockText(pool.snapshot.lastUpdated, now: now) + ".", tone: .unknown))
        }
        if let w = chosen, let name = windowName {
            lines += Self.windowStory(w, name: name, pool: pool, readings: readings, now: now)
        }
        for other in pool.windows where other.bar.label != chosen?.bar.label {
            let name = WindowColumn.column(forLabel: other.bar.label)?.spokenName ?? other.bar.label
            let reset = other.bar.resetsAt.map { Self.resetClause($0, now: now) } ?? ""
            let passed = other.isExpired
            if other.isSpent {
                lines.append(Line(symbol: "nosign", text: "The \(name) window \(passed ? "was" : "is") spent\(reset).",
                                  tone: passed ? .unknown : .spent))
            } else if let left = other.remaining {
                lines.append(Line(symbol: "square.stack",
                    text: "The \(name) window \(passed ? "had" : "has") \(GlancePresentation.leftPercentText(left)) left\(reset).",
                    tone: passed ? .unknown : .good))
            }
        }
        if pool.hasPaidOverage {
            lines.append(Line(symbol: "creditcard", text: "Paid overage is still open; using it costs money.",
                              tone: .caution))
        }
        self.lines = lines
    }

    /// So far, pace, and what comes next, for the story's window.
    static func windowStory(_ w: GlancePresentation.Window, name: String, pool: GlancePresentation.Pool,
                            readings: [QuotaHistoryStore.ReadingRecord]?, now: Date) -> [Line] {
        var lines: [Line] = []
        let bar = w.bar
        let resetWhen = bar.resetsAt.map {
            "\(GlancePresentation.countdown($0, now: now)) (\(dayText($0)))"
        }
        // A window whose published reset has passed: its figures describe the
        // window that ended, so no "resets in", pace or run-out is told from
        // them (`GlancePresentation.Freshness.awaitingReset`).
        if w.isExpired, let reset = bar.resetsAt {
            lines.append(Line(symbol: "clock.arrow.circlepath",
                text: "The \(name) window's reset was due \(dayText(reset)); waiting for a reading that confirms it.",
                tone: .unknown))
            return lines
        }
        if w.isSpent {
            lines.append(Line(symbol: "nosign", text: bar.isBlocked
                ? "The vendor has blocked the \(name) window."
                : "The \(name) allowance is used up.", tone: .spent))
            if let resetWhen {
                lines.append(resetLine(name: name, label: bar.label, resetWhen: resetWhen, pool: pool, tone: .unknown))
            } else {
                lines.append(Line(symbol: "questionmark.circle", text: "The vendor has not published when it resets.",
                                  tone: .unknown))
            }
            return lines
        }
        guard let used = bar.primaryFraction else {
            lines.append(Line(symbol: "questionmark.circle", text: "The vendor published no figure for this window.",
                              tone: .unknown))
            return lines
        }
        // The one used-share formatter: never "100%" for a window that is not spent.
        let usedPct = GlancePresentation.usedPercentSpoken(used)
        // A pool awaiting a reading (another of its windows has reset) gets no
        // pace or run-out: the inspector refuses both in that state, and the
        // Story's chart drops its projection there (`Burndown.current`), so the
        // prose must not plan around it either.
        let tellsProjection = pool.freshness != .awaitingReset
        // Elapsed share only where the pace tick is drawn: the same figures.
        if tellsProjection, let elapsed = bar.paceMarker, let length = bar.windowLength {
            let elapsedSpan = GlancePresentation.countdown(now.addingTimeInterval(elapsed * length), now: now)
            lines.append(Line(symbol: "chart.line.downtrend.xyaxis",
                text: "You've used \(usedPct) of the \(name) allowance in \(elapsedSpan); "
                    + "\(Int((elapsed * 100).rounded()))% of the window has gone."))
            if let multiplier = bar.burnRateMultiplier {
                if w.isAheadOfPace {
                    lines.append(Line(symbol: "arrowtriangle.up.fill",
                        text: "That's \(String(format: "%.1f", multiplier))× an even pace: well ahead.", tone: .caution))
                } else if multiplier > 1.05 {
                    lines.append(Line(symbol: "gauge.with.needle",
                        text: "That's \(String(format: "%.1f", multiplier))× an even pace."))
                } else {
                    lines.append(Line(symbol: "leaf", text: "That's at or under an even pace."))
                }
            }
        } else {
            lines.append(Line(symbol: "chart.line.downtrend.xyaxis",
                text: "You've used \(usedPct) of the \(name) allowance."))
        }
        if tellsProjection,
           let runOut = InspectorRunOut.compute(for: bar, in: pool.snapshot, readings: readings, now: now) {
            lines.append(Line(symbol: "hourglass", text: runOut.text + ".",
                              tone: runOut.warns ? .caution : .good))
        }
        if let resetWhen {
            lines.append(resetLine(name: name, label: bar.label, resetWhen: resetWhen, pool: pool, tone: .good))
        } else {
            lines.append(Line(symbol: "questionmark.circle", text: "The vendor has not published when it resets.",
                              tone: .unknown))
        }
        return lines
    }

    /// The story window's reset. Only the window that dates an account block
    /// may say "It resets in …", because that sentence reads as the account's
    /// return. Any other window under a block names itself and says the block's
    /// end is elsewhere — the date it carries is not an unblock date.
    static func resetLine(name: String, label: String, resetWhen: String,
                          pool: GlancePresentation.Pool, tone: Tone) -> Line {
        guard pool.snapshot.isAccountBlocked else {
            return Line(symbol: "arrow.clockwise", text: "It resets in \(resetWhen).", tone: tone)
        }
        if pool.datedBlockWindowLabel == label {
            return Line(symbol: "arrow.clockwise", text: "It resets in \(resetWhen).", tone: tone)
        }
        let end = pool.snapshot.accountBlockHasPublishedReturn
            ? "the account block's own end is another window's."
            : "the account block has no published end."
        return Line(symbol: "arrow.clockwise",
                    text: "The \(name) window resets in \(resetWhen); \(end)",
                    tone: .unknown)
    }

    /// ", resets in 4h", or, once that reset has passed, a clause that says the
    /// figure before it is from the window that ended ("resets in due" read as
    /// a countdown nobody measured).
    static func resetClause(_ reset: Date, now: Date) -> String {
        reset > now
            ? ", resets in \(GlancePresentation.countdown(reset, now: now))"
            : " before its reset; a new reading is awaited"
    }

    static func dayText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM, HH:mm"
        return f.string(from: date)
    }

    static func ordinal(_ n: Int) -> String {
        let suffix = switch n % 100 {
        case 11, 12, 13: "th"
        default: switch n % 10 { case 1: "st"; case 2: "nd"; case 3: "rd"; default: "th" }
        }
        return "\(n)\(suffix)"
    }
}
