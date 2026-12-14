import Foundation
import Testing
import QuotaBarCore
@testable import QuotaBarUI

@Suite("Provider quota grid")
struct ProviderGridPresentationTests {
    private typealias Fixtures = GlanceFixtures
    private let now = GlanceFixtures.now

    @Test("Claude pools share a row and DeepSeek API credit stays outside the averages")
    func groupingAndCounts() throws {
        let grid = presentation(Fixtures.batchWithWallet)
        let claude = try #require(grid.groups.first { $0.id == .claude })
        #expect(claude.pools.map(\.name) == ["Primary", "Secondary", "Account 1", "Account 2"])
        guard case .average(let amount, 4, 4) = claude.summary(for: .weekly) else {
            Issue.record("Expected all four pools in the Claude weekly average")
            return
        }
        #expect(abs(amount - 0.3425) < 0.0001)
        // Secondary's spent week hides its 5H column from its row and empties
        // it in the group: a pool spent on the week has no 5H headroom. A pool
        // with no 5H window brings its week instead (owner, 2 Dec 2026), but
        // only when the vendor said the window is absent: Primary's 5H is
        // missing without Claude's `five_hour: null`, so it is a lost reading
        // and brings nothing. Account 1's spent week counts at zero, Account
        // 2's full 5H window and Secondary's zero.
        let claudeFiveHour: Double = (0 + 0 + 1) / 3
        #expect(claude.summary(for: .fiveHour) == .average(remaining: claudeFiveHour, reported: 3, count: 4))
        #expect(claude.pools[0].windows[.fiveHour] == nil)
        #expect(claude.standInCount(for: .fiveHour) == 0)
        #expect(claude.summary(for: .monthly) == nil)

        let deepSeek = try #require(grid.groups.first { $0.id == .deepseek })
        #expect(deepSeek.pools.count == 7)
        // Direct balances live in the Wallet only (24 Nov 2026).
        #expect(!deepSeek.pools.contains { ProviderGridPresentation.isDirectBalance($0.snapshot) })
        #expect(!grid.groups.contains { $0.id == .openrouter })
        #expect(grid.groups.allSatisfy {
            ![.opencode, .commandcode, .opendesign, .antigravityClaude, .antigravityArgon].contains($0.id)
        })
        guard case .average(_, let measured, let poolCount) = deepSeek.summary(for: .monthly) else {
            Issue.record("Expected the DeepSeek monthly average")
            return
        }
        // The three blocked OpenCode workspaces' reported figures are not
        // headroom, so they are not averaged; the spent Command Code month is
        // counted, at zero. All six publishers still count toward the pools.
        #expect(measured == 3 && poolCount == 7)
        // One dot per pool, in pool order: green exactly where that pool
        // brings headroom of its own to the window. A spent month is red even
        // though it counts toward the average at zero (owner, 26 Nov 2026).
        let coverage = deepSeek.coverage(for: .monthly)
        #expect(coverage.enumerated().filter { $0.element }.map(\.offset) == [2, 4])
        #expect(deepSeek.spentCount(for: .monthly) == 1)
    }

    @Test("all confirmed spent uses the first window reset, and stale or missing readings cannot exhaust the group")
    func allSpentRollup() throws {
        let snapshots = [3.0, 1.0, 2.0, 4.0].enumerated().map { index, hours in
            Fixtures.snapshot("claude-account:\(index)", .claude, "Account \(index)", [
                Fixtures.bar("5H", 1, resetsInHours: hours, windowHours: 5)
            ])
        }
        let full = try #require(presentation(snapshots).groups.first)
        #expect(full.allSpent)
        #expect(full.nextReturn == now.addingTimeInterval(3600))
        #expect(full.summary(for: .fiveHour) == .spent(
            reset: now.addingTimeInterval(3600), allMeasuredExhausted: true, includesBlocked: false
        ))

        var partial = snapshots
        partial[0].staleReading = .init(reason: .offline, at: now)
        let missing = Fixtures.snapshot("claude-account:missing", .claude, "Missing", [],
                                        status: .unavailable(.offline))
        let mixed = try #require(presentation(partial + [missing]).groups.first)
        #expect(!mixed.allSpent)
        #expect(mixed.pools.last?.state == .unreadable)
        #expect(mixed.subtitle?.contains("1 stale") == true)
        #expect(mixed.summary(for: .fiveHour) == .average(remaining: 0, reported: 3, count: 5))
    }

    @Test("an inactive Claude five-hour window is available without adding a measured window")
    func inactiveClaudeFiveHourCoverage() throws {
        let primary = Fixtures.claudeWithInactiveFiveHourWindow
        let secondary = Fixtures.claude(Fixtures.secondary, [
            Fixtures.bar("5H", 1, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 0.55, resetsInHours: 120, windowHours: 168),
        ])
        let agy = Fixtures.agy(.antigravityClaude, Fixtures.burner, [
            Fixtures.bar("WK", 1, resetsInHours: 96, windowHours: 168),
        ])
        let group = try #require(presentation([primary, secondary, agy]).groups.first)
        let pool = try #require(group.pools.first)
        #expect(group.coverage(for: .fiveHour) == [true, false, false])
        #expect(pool.windows[.fiveHour] == nil)
        #expect(pool.spanningColumn == .weekly)
        #expect(pool.extraBars.map(\.label) == ["Fable"])
        // Primary has no 5H window, so its untouched week stands in for it;
        // averaging only the two spent pools drew this group as 100% used
        // beside a green dot (owner, 2 Dec 2026).
        let primaryWeek: Double = 1.0 / 3
        #expect(group.summary(for: .fiveHour) == .average(remaining: primaryWeek, reported: 3, count: 3))
        #expect(group.inactiveWindowAvailability(for: .fiveHour).contains("1 pool available"))

        #expect(group.standInCount(for: .fiveHour) == 1)
        #expect(group.averageDetail(for: .fiveHour) == ", 2 of them spent, 1 has no 5-hour window and counts its longer one")

        // Only a window Claude said is inactive may stand in: a 5H that was
        // omitted or failed to decode is a lost reading, not headroom (review
        // of 2 Dec 2026). A stale reading or a spent week brings nothing.
        var unverified = primary
        unverified.claudeFiveHourInactive = false
        var stale = primary
        stale.staleReading = .init(reason: .offline, at: now)
        var spent = primary
        spent.row1 = Fixtures.bar("WK", 1, resetsInHours: 168, windowHours: 168)
        for unavailable in [unverified, stale, spent] {
            let group = try #require(presentation([unavailable, secondary]).groups.first)
            #expect(group.coverage(for: .fiveHour) == [false, false])
        }
        let lost = try #require(presentation([unverified, secondary]).groups.first)
        #expect(lost.pools[0].headroom(for: .fiveHour) == nil)
        #expect(lost.summary(for: .fiveHour) == .average(remaining: 0, reported: 1, count: 2))
    }

    @Test("a longer window the vendor blocked is spoken as blocked, not spent")
    func blockedLongerWindowIsSpokenApart() throws {
        let blockedWeek = Fixtures.snapshot("opencode:blocked", .opencode, "Blocked", [
            Fixtures.bar("5H", 0.2, resetsInHours: 3, windowHours: 5),
            DualBarMetrics(primaryFraction: 0.4, label: "WK", isBlocked: true,
                           resetsAt: now.addingTimeInterval(100 * 3600), windowLength: 168 * 3600),
        ])
        let spentWeek = Fixtures.snapshot("commandcode:spent", .commandcode, "Spent", [
            Fixtures.bar("5H", 0.2, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 1, resetsInHours: 100, windowHours: 168),
        ])
        let group = try #require(presentation([blockedWeek, spentWeek]).groups.first)
        #expect(group.spentCount(for: .fiveHour) == 1)
        #expect(group.blockedCount(for: .fiveHour) == 1)
        #expect(group.averageDetail(for: .fiveHour) == ", 1 of them spent, 1 blocked")
    }

    @Test("a spent window whose reset has passed has no rail verdict")
    func expiredSpentRailIsNeutral() throws {
        let expired = Fixtures.claude(Fixtures.primary, [Fixtures.bar("WK", 1, resetsInHours: -0.1, windowHours: 168)])
        let pool = ProviderGridPresentation.Pool(snapshot: expired, group: .claude, now: now)
        #expect(pool.isAwaitingReset)
        #expect(pool.health == .unknown)
        #expect(try #require(presentation([expired]).groups.first).health == .unknown)
    }

    @Test("a blocked window stripes only the share the vendor measured")
    func blockedBarStripesItsMeasuredShare() {
        func window(_ fraction: Double?, blocked: Bool) -> GlancePresentation.Window {
            GlancePresentation.window(for: DualBarMetrics(primaryFraction: fraction, label: "WK", isBlocked: blocked), now: now)
        }
        #expect(UsageBar.stripedShare(window(0.4, blocked: true)) == 0.4)
        #expect(UsageBar.stripedShare(window(nil, blocked: true)) == 1)
        #expect(UsageBar.stripedShare(window(1, blocked: false)) == 1)
        #expect(UsageBar.stripedShare(window(0.4, blocked: false)) == nil)
    }

    @Test("only a window the vendor says is absent borrows a longer one; a spent longer window zeroes any missing one")
    func longerWindowStandsIn() throws {
        // OpenCode Go drops a rolling window that carries no percentage, so a
        // missing 5H here may be a lost reading: it borrows nothing (review
        // of 2 Dec 2026), and the group's 5H is the one pool that read it.
        let monthOnly = Fixtures.snapshot("opencode:month", .opencode, "Month", [
            Fixtures.bar("MO", 0.2, resetsInHours: 400, windowHours: 720),
        ])
        let weekly = Fixtures.snapshot("commandcode:week", .commandcode, "Week", [
            Fixtures.bar("5H", 0.5, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 0.6, resetsInHours: 100, windowHours: 168),
        ])
        let group = try #require(presentation([monthOnly, weekly]).groups.first)
        let month = try #require(group.pools.first)
        #expect(month.headroom(for: .fiveHour) == nil)
        #expect(month.headroom(for: .weekly) == nil)
        #expect(group.summary(for: .fiveHour) == .average(remaining: 0.5, reported: 1, count: 2))
        #expect(group.coverage(for: .fiveHour) == [false, true])
        #expect(group.standInCount(for: .fiveHour) == 0)
        // No pool publishes a shorter stand-in for a longer window.
        #expect(group.pools[1].headroom(for: .monthly) == nil)

        // A spent month is measured and empties every shorter column, read or not.
        let spentMonth = Fixtures.snapshot("opencode:spent", .opencode, "Spent", [
            Fixtures.bar("MO", 1, resetsInHours: 400, windowHours: 720),
        ])
        let spent = ProviderGridPresentation.Pool(snapshot: spentMonth, group: .deepseek, now: now)
        #expect(spent.headroom(for: .fiveHour) == 0)
        #expect(spent.headroom(for: .weekly) == 0)
        #expect(!spent.standsIn(for: .fiveHour))

        // Claude's `five_hour: null` is the vendor saying the window is
        // absent, so the nearest longer window stands in: its week.
        var inactive = Fixtures.claude(Fixtures.primary, [Fixtures.bar("WK", 0.1, resetsInHours: 100, windowHours: 168)])
        inactive.claudeFiveHourInactive = true
        let nearest = ProviderGridPresentation.Pool(snapshot: inactive, group: .claude, now: now)
        #expect(nearest.headroom(for: .fiveHour) == 0.9)
        #expect(nearest.standsIn(for: .fiveHour))

        // A column no pool publishes stays blank, stand-ins or not.
        let weeksOnly = try #require(presentation([
            Fixtures.snapshot("opencode:a", .opencode, "A", [Fixtures.bar("WK", 0.2, resetsInHours: 100, windowHours: 168)]),
            Fixtures.snapshot("opencode:b", .opencode, "B", [Fixtures.bar("WK", 0.4, resetsInHours: 100, windowHours: 168)]),
        ]).groups.first)
        #expect(weeksOnly.summary(for: .fiveHour) == nil)
    }

    @Test("each row's rail says green, amber or red from its own figures, and unreadable says neither")
    func healthRails() throws {
        let healthy = Fixtures.claude(Fixtures.primary, [Fixtures.bar("WK", 0.3, resetsInHours: 120, windowHours: 168)])
        let low = Fixtures.claude(Fixtures.secondary, [Fixtures.bar("WK", 0.8, resetsInHours: 120, windowHours: 168)])
        let spent = Fixtures.agy(.antigravityClaude, Fixtures.burner, [Fixtures.bar("WK", 1, resetsInHours: 96, windowHours: 168)])
        let missing = Fixtures.snapshot("claude-account:missing", .claude, "Missing", [], status: .unavailable(.offline))
        var stale = healthy
        stale.staleReading = .init(reason: .offline, at: now)

        func pool(_ snapshot: QuotaSnapshot) -> ProviderGridPresentation.Pool {
            ProviderGridPresentation.Pool(snapshot: snapshot, group: .claude, now: now)
        }
        #expect(pool(healthy).health == .healthy)
        #expect(pool(low).health == .caution)
        #expect(pool(spent).health == .spent)
        #expect(pool(missing).health == .unknown)
        // A carried-over figure is not a verdict on now.
        #expect(pool(stale).health == .unknown)

        // The group takes its best pool: one usable account makes it green,
        // and red is claimed only when no pool is usable.
        func group(_ snapshots: [QuotaSnapshot]) throws -> ProviderGridPresentation.Group {
            try #require(presentation(snapshots).groups.first)
        }
        #expect(try group([spent, healthy]).health == .healthy)
        #expect(try group([spent, low]).health == .caution)
        #expect(try group([spent, missing]).health == .spent)
        #expect(try group([missing]).health == .unknown)
    }

    @Test("measured monthly and weekly take the lane, while simultaneous 5H and WK stay visible")
    func spanningWindows() throws {
        let rows = try #require(presentation(Fixtures.batch).groups.first { $0.id == .deepseek }).pools
        #expect(rows.first { $0.name == "Alpha" }?.spanningColumn == .monthly)
        #expect(rows.first { $0.snapshot.vendorId == .opendesign }?.spanningColumn == .weekly)
        #expect(presentation(Fixtures.batch).groups.first { $0.id == .openai }?.pools.first?.spanningColumn == .weekly)

        let multi = Fixtures.snapshot("opencode-go:multi", .opencode, "Multiple windows", [
            Fixtures.bar("5H", 1, resetsInHours: 1, windowHours: 5),
            Fixtures.bar("WK", 1, resetsInHours: 100, windowHours: 168),
            Fixtures.bar("MO", 0.1, resetsInHours: 500, windowHours: 720),
        ])
        let simultaneous = try #require(presentation([multi]).groups.first?.pools.first)
        #expect(simultaneous.spanningColumn == nil)
        #expect(Set(simultaneous.displayWindows.keys) == Set(WindowColumn.allCases))

        let blocked = Fixtures.snapshot("opencode-go:blocked", .opencode, "No figure", [
            Fixtures.bar("MO", nil, resetsInHours: 400, windowHours: 720, blocked: true),
        ])
        let unreadable = try #require(presentation([blocked]).groups.first?.pools.first)
        #expect(unreadable.spanningColumn == nil)
        #expect(unreadable.windows[.monthly]?.remaining == nil)
        #expect(unreadable.windows[.monthly]?.isSpent == true)
    }

    @Test("any account's single unspent window takes the lane; two windows keep their columns")
    func singleWindowAccountsSpan() throws {
        // A Codex account publishing only its week drew that bar in the
        // middle column under a group header that drew it full width.
        let weekOnly = Fixtures.snapshot("openai:prolite", .openai, "Prolite", [
            Fixtures.bar("WK", 0.8, resetsInHours: 96, windowHours: 168),
        ])
        let pool = try #require(presentation([weekOnly]).groups.first?.pools.first)
        #expect(pool.spanningColumn == .weekly)

        let twoWindows = Fixtures.snapshot("openai:two", .openai, "Two", [
            Fixtures.bar("5H", 0.2, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 0.8, resetsInHours: 96, windowHours: 168),
        ])
        #expect(try #require(presentation([twoWindows]).groups.first?.pools.first).spanningColumn == nil)

        let blockedWithFigure = Fixtures.snapshot("opencode-go:blocked-figure", .opencode, "Blocked", [
            Fixtures.bar("MO", 0.4, resetsInHours: 400, windowHours: 720, blocked: true),
        ])
        #expect(try #require(presentation([blockedWithFigure]).groups.first?.pools.first).spanningColumn == nil)
    }

    @Test("nonstandard exhausted plans keep their measurement, and blocked rollups retain their status")
    func exceptionalWindows() throws {
        let daily = Fixtures.snapshot("grok", .grok, "Grok", [
            Fixtures.bar("1D", 1, resetsInHours: 2, windowHours: 24)
        ])
        let pool = try #require(presentation([daily]).groups.first?.pools.first)
        #expect(pool.state == .spent)
        #expect(pool.windows.isEmpty)
        #expect(pool.nonstandardPlanBar?.label == "1D")
        #expect(pool.nonstandardPlanBar?.isBlocked == false)

        let blocked = Fixtures.snapshot("opencode-go:a", .opencode, "Blocked", [
            Fixtures.bar("WK", 1, resetsInHours: 12, windowHours: 168, blocked: true)
        ])
        let exhausted = Fixtures.snapshot("opencode-go:b", .opencode, "Spent", [
            Fixtures.bar("WK", 1, resetsInHours: 18, windowHours: 168)
        ])
        let group = try #require(presentation([blocked, exhausted]).groups.first)
        #expect(group.summary(for: .weekly) == .spent(
            reset: now.addingTimeInterval(12 * 3600), allMeasuredExhausted: true, includesBlocked: true
        ))
    }

    @Test("Argon sits in the Gemini group, and each Antigravity row names its model and the route that read it")
    func argonUnderGeminiWithRoutes() throws {
        func account(_ id: String, _ name: String, _ source: String) -> AntigravityAccount {
            AntigravityAccount(id: id, badge: "", sourceLabel: source, fallbackName: name)
        }
        let main = account("agy-main", "main", "This Mac's Google OAuth session")
        let burner = account("agy-burner", "burner", "CLI Proxy (proxy.example)")
        var argonMain = Fixtures.agy(.antigravityArgon, main, [Fixtures.bar("WK", 0.2, resetsInHours: 50, windowHours: 168)])
        argonMain.antigravityAccount = main
        let argonBurner = Fixtures.agy(.antigravityArgon, burner,
                                       [Fixtures.bar("WK", 0.2, resetsInHours: 50, windowHours: 168)])
        // The reading's own route wins over the account's list of routes: an
        // account reachable both ways that was read through the proxy says so.
        let both = account("agy-both", "both", "CLI Proxy (proxy.example) · This Mac's Google OAuth session")
        var geminiBurner = Fixtures.agy(.gemini, both, [Fixtures.bar("WK", 0.4, resetsInHours: 50, windowHours: 168)])
        geminiBurner.cliSource = "CLI Proxy (proxy.example)"

        let grid = presentation([argonMain, argonBurner, geminiBurner])
        #expect(grid.groups.map(\.id) == [.gemini])
        let gemini = try #require(grid.groups.first)
        #expect(gemini.title == "Gemini")
        #expect(gemini.pools.map(\.source) == ["Argon · AGY", "Argon · CLI Proxy", "Gemini · CLI Proxy"])
    }

    @Test("a pool spent on a longer window counts as exhausted in every shorter column")
    func longerWindowExhaustionCarriesDown() throws {
        let monthBlocked = Fixtures.snapshot("opencode-go:month-blocked", .opencode, "Month blocked", [
            Fixtures.bar("5H", 0.0, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 0.1, resetsInHours: 100, windowHours: 168),
            Fixtures.bar("MO", 1.0, resetsInHours: 400, windowHours: 720, blocked: true),
        ])
        let half = Fixtures.snapshot("opencode-go:half", .opencode, "Half", [
            Fixtures.bar("5H", 0.5, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 0.5, resetsInHours: 100, windowHours: 168),
            Fixtures.bar("MO", 0.5, resetsInHours: 400, windowHours: 720),
        ])
        let month = try #require(presentation([monthBlocked, half]).groups.first { $0.id == .deepseek })

        // A blocked figure is still not averaged as headroom in its own
        // column: the month bar is the usable pools' month, and its dot is red.
        #expect(month.summary(for: .monthly) == .average(remaining: 0.5, reported: 1, count: 2))
        #expect(month.coverage(for: .monthly) == [false, true])
        // But the blocked month empties the week and the 5-hour window too: a
        // plan that cannot run has no shorter headroom, so both averages count
        // that pool as exhausted (0) instead of averaging its comfortable 0%
        // and 10% figures (owner, 26 Nov 2026).
        #expect(month.summary(for: .weekly) == .average(remaining: 0.25, reported: 2, count: 2))
        #expect(month.summary(for: .fiveHour) == .average(remaining: 0.25, reported: 2, count: 2))
        #expect(month.coverage(for: .weekly) == [false, true])
        #expect(month.coverage(for: .fiveHour) == [false, true])

        // Same downward rule for a spent week: the 5-hour column counts it as
        // exhausted, and the month is untouched by a shorter window.
        let weekSpent = Fixtures.snapshot("opencode-go:week-spent", .opencode, "Week spent", [
            Fixtures.bar("5H", 0.0, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 1.0, resetsInHours: 100, windowHours: 168),
            Fixtures.bar("MO", 0.1, resetsInHours: 400, windowHours: 720),
        ])
        let week = try #require(presentation([weekSpent, half]).groups.first { $0.id == .deepseek })
        #expect(week.summary(for: .fiveHour) == .average(remaining: 0.25, reported: 2, count: 2))
        #expect(week.coverage(for: .fiveHour) == [false, true])
        #expect(week.summary(for: .monthly) == .average(remaining: 0.7, reported: 2, count: 2))
        #expect(week.coverage(for: .monthly) == [true, true])

        // A spent 5-hour window is exhausted in its own column and nowhere
        // else: it resets within the hour.
        let fiveSpent = Fixtures.snapshot("opencode-go:5h-spent", .opencode, "5H spent", [
            Fixtures.bar("5H", 1.0, resetsInHours: 0.5, windowHours: 5),
            Fixtures.bar("WK", 0.2, resetsInHours: 100, windowHours: 168),
            Fixtures.bar("MO", 0.1, resetsInHours: 400, windowHours: 720),
        ])
        let five = try #require(presentation([fiveSpent, half]).groups.first { $0.id == .deepseek })
        #expect(five.summary(for: .fiveHour) == .average(remaining: 0.25, reported: 2, count: 2))
        #expect(five.coverage(for: .fiveHour) == [false, true])
        #expect(five.summary(for: .weekly) == .average(remaining: 0.65, reported: 2, count: 2))

        // A month the vendor blocked while reporting 40% used is no headroom
        // either: the block, not the percentage, is what stops the pool. This
        // case would stay green if only measured exhaustion carried downward.
        let monthBlockedBelowThreshold = Fixtures.snapshot(
            "opencode-go:month-blocked-low", .opencode, "Month blocked 40%", [
                Fixtures.bar("5H", 0.0, resetsInHours: 3, windowHours: 5),
                Fixtures.bar("WK", 0.1, resetsInHours: 100, windowHours: 168),
                Fixtures.bar("MO", 0.4, resetsInHours: 400, windowHours: 720, blocked: true),
            ])
        let blockedLow = try #require(presentation([monthBlockedBelowThreshold, half])
            .groups.first { $0.id == .deepseek })
        #expect(blockedLow.summary(for: .fiveHour) == .average(remaining: 0.25, reported: 2, count: 2))
        #expect(blockedLow.summary(for: .weekly) == .average(remaining: 0.25, reported: 2, count: 2))
        #expect(blockedLow.coverage(for: .fiveHour) == [false, true])
        // Its own blocked month is still not averaged at all (#224's rule).
        #expect(blockedLow.summary(for: .monthly) == .average(remaining: 0.5, reported: 1, count: 2))
    }

    private func presentation(_ snapshots: [QuotaSnapshot]) -> ProviderGridPresentation {
        ProviderGridPresentation(snapshots: snapshots, serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
    }
}
