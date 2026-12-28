import Foundation
import Testing
@testable import QuotaBarCore
@testable import QuotaBarUI

@Suite("Widget story")
struct ProviderStoryTests {
    let now = GlanceFixtures.now
    var glance: GlancePresentation { GlancePresentation(snapshots: GlanceFixtures.batch, now: now) }

    func story(_ name: String) throws -> ProviderStoryPresentation {
        let pool = try #require(glance.pools.first { $0.name == name })
        return ProviderStoryPresentation(pool: pool, glance: glance, readings: nil, now: now)
    }

    @Test("the top pick says so, and its story names the window in words")
    func topPick() throws {
        let s = try story("Argon · Account 2")
        #expect(s.standing == "Your top pick right now")
        #expect(s.windowName == "weekly")
        #expect(s.lines.contains { $0.text.hasPrefix("It resets in 6d (") })
    }

    @Test("a fast-draining pool's story gives its pace and a labelled run-out, in one time unit")
    func aheadOfPace() throws {
        let s = try story("Gemini · Account 1")
        #expect(s.standing == "Ranked 6th among recommended pools")
        #expect(s.lines.contains { $0.text == "You've used 73% of the weekly allowance in 2d; 29% of the window has gone." })
        #expect(s.lines.contains { $0.text.hasPrefix("That's 2.6× an even pace") && $0.tone == .caution })
        let runOut = try #require(s.lines.first { $0.symbol == "hourglass" })
        #expect(runOut.text == "At this window's average rate, runs out in 18h, before the reset.")
        // The 5-hour window is told too, as a separate line.
        #expect(s.lines.contains { $0.text.hasPrefix("The 5-hour window has 99% left") })
    }

    /// The widget drew a green "65% weekly left" and "Your top pick right now"
    /// over a 5H window with 3% left (hands-on testing, 28 Dec 2026).
    @Test("a pick with a nearly spent 5H window tells that window first, in amber")
    func tightFiveHour() throws {
        typealias F = GlanceFixtures
        let tight = F.snapshot("tight", .openai, "OpenAI", [
            F.bar("5H", 0.97, resetsInHours: 0.6, windowHours: 5),
            F.bar("WK", 0.35, resetsInHours: 90, windowHours: 168)])
        let g = GlancePresentation(snapshots: [tight], now: now)
        let s = ProviderStoryPresentation(pool: try #require(g.pools.first), glance: g, readings: nil, now: now)
        #expect(s.standing == "Your top pick, but its 5-hour window is low")
        #expect(s.tone == .caution)
        #expect(s.windowName == "5-hour")
        let left = try #require(s.heroRemaining)
        #expect(GlancePresentation.percent(left) == 3)
        #expect(s.lines.contains { $0.text.hasPrefix("It resets in 36m (") })
        #expect(s.lines.contains { $0.text == "The weekly window has 65% left, resets in 4d." })
    }

    @Test("a pool leads with its nearly spent 5H window whatever other pools exist")
    func tightFiveHourWhenPinned() throws {
        typealias F = GlanceFixtures
        func pool(_ id: String, fiveHour: Double, week: Double) -> QuotaSnapshot {
            F.snapshot(id, .opencode, id, [
                F.bar("5H", fiveHour, resetsInHours: 0.6, windowHours: 5),
                F.bar("WK", week, resetsInHours: 90, windowHours: 168)])
        }
        func story(_ id: String, _ snapshots: [QuotaSnapshot]) throws -> ProviderStoryPresentation {
            let g = GlancePresentation(snapshots: snapshots, now: now)
            return ProviderStoryPresentation(pool: try #require(g.pools.first { $0.id == id }), glance: g,
                                             readings: nil, now: now)
        }
        // Below the 20% weekly floor beside a better pool: not a pick at all.
        let unranked = try story("weak", [pool("weak", fiveHour: 0.97, week: 0.85), pool("best", fiveHour: 0.1, week: 0.4)])
        #expect(unranked.standing == "Usable, below the 20% floor")
        #expect(unranked.windowName == "5-hour")
        // Second among the picks.
        let second = try story("second", [pool("second", fiveHour: 0.9, week: 0.6), pool("best", fiveHour: 0.1, week: 0.4)])
        #expect(second.standing == "Ranked 2nd, but its 5-hour window is low")
        // 99.7% used is not spent, so no line may say 100%.
        let sliver = try story("best", [pool("best", fiveHour: 0.997, week: 0.4)])
        #expect(sliver.lines.contains { $0.text.hasPrefix("You've used 99% of the 5-hour allowance") })
        // Nor may the share left read as 0%.
        let title = GlancePresentation(snapshots: [pool("best", fiveHour: 0.997, week: 0.4)], now: now).menuTitle
        #expect(title.spoken.contains("only under 1% 5H left"))
        #expect(GlancePresentation.leftPercentText(0) == "0%")
        // A caveat pick keeps its own standing and still leads with the 5 hours.
        let caveat = try story("low", [pool("low", fiveHour: 0.95, week: 0.88)])
        #expect(caveat.standing == "Best of what's left: nothing has 20% to spare")
        #expect(caveat.windowName == "5-hour")
    }

    @Test("a blocked pool's story says when it comes back and draws no figure")
    func blocked() throws {
        let s = try story("Delta")
        // The account is blocked on its badge and the vendor blocked the
        // monthly window itself, publishing when that window frees: that reset
        // is the return (owner, 26 Nov 2026), so the story names it.
        #expect(s.standing == "Blocked · back in 39h")
        #expect(s.tone == .spent)
        #expect(s.lines.first?.text == "The vendor has blocked the monthly window.")
        #expect(s.lines.contains { $0.text.hasPrefix("It resets in 39h") })
        #expect(!s.lines.contains { $0.symbol == "hourglass" })
    }

    @Test("a stale pool's story leads with the failed poll and makes no projection")
    func stale() throws {
        var snapshots = GlanceFixtures.batch
        let i = try #require(snapshots.firstIndex { $0.claudeAccount?.id == GlanceFixtures.primary.id })
        snapshots[i].staleReading = StaleReading(reason: .rateLimited(retryAfter: nil), at: now)
        let g = GlancePresentation(snapshots: snapshots, now: now)
        let pool = try #require(g.pools.first { $0.name == "Primary" })
        let s = ProviderStoryPresentation(pool: pool, glance: g, readings: nil, now: now)
        #expect(s.lines.first?.symbol == "clock.badge.exclamationmark")
        #expect(!s.lines.contains { $0.symbol == "hourglass" })
    }

    @Test("a stored retired widget layout opens on the story; the picker offers Story and Tokens")
    func layouts() {
        for retired in ["chart", "overview"] {
            let stored = Data(#"{"vendors":["openai"],"range":"7d","layout":"\#(retired)"}"#.utf8)
            let decoded = WidgetFilters.decode(stored)
            #expect(decoded.layout == .story)
            // The rest of the user's choices survive the unknown layout.
            #expect(decoded.vendors == [.openai])
        }
        #expect(WidgetFilters.Layout.allCases == [.story, .tokens])
        var filters = WidgetFilters()
        filters.storyPoolID = "opencode-go:gamma"
        #expect(WidgetFilters.decode(filters.encoded()).storyPoolID == "opencode-go:gamma")
        #expect(WidgetFilters().layout == .story)
    }
}
