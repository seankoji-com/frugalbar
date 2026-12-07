import Foundation
import Testing
@testable import QuotaBarCore
@testable import QuotaBarUI

/// "Blocked" has one definition (`QuotaSnapshot.isAccountBlocked`, read
/// through `GlancePresentation.Pool.isBlocked`). Three rounds each found a
/// surface that derived it on its own and missed the account badge; this
/// asks every surface about the same account-blocked pool at once.
@Suite("Account-level block reads the same everywhere")
struct AccountBlockedConsistencyTests {
    private typealias Fixtures = GlanceFixtures
    private let now = GlanceFixtures.now

    /// A pool the vendor stopped on its badge with its windows well under 100%
    /// (OpenCode Go's `rate-limited` is the live producer). The fixture keeps
    /// Command Code's id and group only because the grid tests below need one
    /// DeepSeek-group pool: Command Code's own `limited` flag is a plan trait
    /// and no longer produces this state (see the regression test below).
    private var limited: QuotaSnapshot {
        Fixtures.snapshot("commandcode", .commandcode, "Command Code", [
            Fixtures.bar("5H", 0.2, resetsInHours: 3, windowHours: 5),
            Fixtures.bar("WK", 0.4, resetsInHours: 48, windowHours: 168),
        ], badge: QuotaSnapshot.accountBlockedBadge, urgency: .critical)
    }

    private var usableOpenCode: QuotaSnapshot {
        Fixtures.snapshot("opencode-go:a", .opencode, "Workspace A", [
            Fixtures.bar("5H", 0.1, resetsInHours: 3, windowHours: 5),
        ])
    }

    @Test("glance pool, Back soon, grid subtitle and inspector all say blocked")
    func everySurfaceAgrees() throws {
        let glance = GlancePresentation(snapshots: [limited, usableOpenCode], now: now)
        let pool = try #require(glance.pools.first { $0.id == "commandcode" })
        #expect(pool.state == .spent)
        #expect(pool.isBlocked)
        #expect(glance.backSoon.first { $0.pool.id == "commandcode" }?.isBlocked == true)
        #expect(!glance.ranking.contains { $0.pool.id == "commandcode" })

        let grid = ProviderGridPresentation(snapshots: [limited, usableOpenCode],
                                            serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
        let group = try #require(grid.groups.first { $0.id == .deepseek })
        let gridPool = try #require(group.pools.first { $0.id == "commandcode" })
        #expect(gridPool.isBlocked)
        #expect(group.subtitle == "1 usable · 1 blocked")
        // Its cells draw blocked, not as healthy 20% / 40% bars, and its
        // figures are not averaged into the group as headroom.
        #expect(!gridPool.windows.isEmpty && gridPool.windows.values.allSatisfy { $0.isSpent && $0.bar.isBlocked })
        #expect(group.summary(for: .fiveHour) == .average(remaining: 0.9, reported: 1, count: 2))

        let solo = ProviderGridPresentation(snapshots: [limited],
                                            serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
        #expect(solo.groups.first?.subtitle == "1 blocked")

        let inspector = MetricDetailPresentation(snapshot: limited, now: now)
        #expect(inspector.summary.state == .blocked)
        #expect(inspector.summary.headline == "Blocked by the vendor")
    }

    /// Regression, 7 Dec 2026: FrugalBar drew "Blocked" on all three Command
    /// Code windows while the router served ~570 requests in three hours with
    /// no failure. `windowLimits.limited` is the flag the `cmd` CLI uses only
    /// to decide whether to draw its window meters, not a block verdict. This
    /// runs a live-shaped payload with it set through the real provider mapping
    /// and asks every surface.
    @Test("Command Code's plan-trait `limited: true` with calm windows reads usable on every surface")
    func commandCodeLimitedFlagIsNotABlock() throws {
        let fiveHourReset = Int((now.timeIntervalSince1970 + 3 * 3600) * 1000)
        let weeklyReset = Int((now.timeIntervalSince1970 + 48 * 3600) * 1000)
        let json = """
        {"credits":{"planId":"individual-goat","monthlyCredits":35,"purchasedCredits":0,"freeCredits":0},
         "windowLimits":{"limited":true,
           "fiveHour":{"used":1,"cap":5,"resetAt":\(fiveHourReset)},
           "weekly":{"used":8,"cap":20,"resetAt":\(weeklyReset)}}}
        """
        let response = try #require(CommandCodeQuotaProvider.decode(
            CommandCodeQuotaProvider.CreditsResponse.self, from: Data(json.utf8)))
        let snapshot = CommandCodeQuotaProvider.snapshot(
            from: response, provider: CommandCodeQuotaProvider(), now: now)
        #expect(!snapshot.isAccountBlocked)

        let glance = GlancePresentation(snapshots: [snapshot], now: now)
        let pool = try #require(glance.pools.first { $0.id == "commandcode" })
        #expect(pool.state == .usable)
        #expect(!pool.isBlocked)

        let grid = ProviderGridPresentation(snapshots: [snapshot],
                                            serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
        let group = try #require(grid.groups.first { $0.id == .deepseek })
        let gridPool = try #require(group.pools.first { $0.id == "commandcode" })
        #expect(!gridPool.isBlocked)
        #expect(!gridPool.windows.isEmpty && gridPool.windows.values.allSatisfy { !$0.isSpent && !$0.bar.isBlocked })
        #expect(group.subtitle == "1 usable")

        let summary = MetricDetailPresentation(snapshot: snapshot, now: now).summary
        #expect(summary.state != .blocked)
        #expect(summary.state != .exhausted)
    }

    @Test("a pool the user exhausted is spent, not blocked")
    func exhaustedIsNotBlocked() throws {
        let spent = Fixtures.snapshot("commandcode", .commandcode, "Command Code", [
            Fixtures.bar("WK", 1.0, resetsInHours: 48, windowHours: 168),
        ], badge: "Exhausted", urgency: .critical)
        let glance = GlancePresentation(snapshots: [spent], now: now)
        #expect(glance.pools.first?.isBlocked == false)
        let grid = ProviderGridPresentation(snapshots: [spent],
                                            serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
        #expect(grid.groups.first?.subtitle == "1 spent")
        #expect(MetricDetailPresentation(snapshot: spent, now: now).summary.state == .exhausted)
    }
}
