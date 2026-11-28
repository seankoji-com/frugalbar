import Foundation
import Testing
import QuotaBarCore
@testable import QuotaBarUI

@Suite("Subscription credit placement")
struct SubscriptionCreditPlacementTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("fractional credits round to whole credits without changing quota")
    func fractionalSubscriptionCredits() throws {
        let amount = try #require(Decimal(string: "60085.4229770000"))
        let metric = MetricType.credits(remaining: amount, unitName: "credits")
        var snap = QuotaSnapshot(id: "openai", vendorId: .openai, displayName: "OpenAI",
            category: .aiSubscriptions, metric: .percentage(usedFraction: 0.5, displayDetails: nil),
            status: .measured(.warning), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row1: DualBarMetrics(primaryFraction: 0.5, label: "5H"))
        snap.apiCredits = [APICreditEntry(id: "openai.api-credits", vendorId: .openai,
                                        label: "Usage credits", metric: metric)]
        let p = MetricRowPresentation(snapshot: snap, now: now)
        #expect(p.subscriptionCredits.first?.figure == "60k credits")
        #expect(p.subscriptionCredits.first?.spoken.contains("60,085 credits remaining") == true)
        #expect(MetricRowPresentation.value(for: metric) == "60,085 credits")
        #expect(BalanceSeries.Unit.credits(name: "credits").format(-amount) == "-60,085 credits")
        #expect(CreditText.format(0) == "0")
        #expect(CreditText.format(Decimal(string: "0.00000001")!) == "0")
        #expect(CreditText.format(Decimal(string: "2.5")!) == "3")
        #expect(snap.consumptionFraction == 0.5)
        #expect(snap.displayBars.count == 1)
        #expect(snap.status == .measured(.warning))
        let balance = QuotaSnapshot(id: "credits", vendorId: .openai, displayName: "OpenAI",
            category: .aiSubscriptions, metric: metric, status: .measured(.none), resetsAt: nil,
            lastUpdated: now, auxiliaryInfo: nil)
        #expect(MetricDetailPresentation.rawFigure(balance) == "60,085 credits remaining")
        #expect(balance.consumptionFraction == nil)
    }

    @Test("a reset ticket's tooltip states its published expiry, never an invented one")
    func resetTicketExpiry() throws {
        let expiry = try #require(ISO8601DateFormatter().date(from: "2026-07-17T12:00:00Z"))
        let credits = try #require(MetricRowPresentation.ResetCredits(
            total: 3, expiries: [expiry, nil]))
        let before = expiry.addingTimeInterval(-86_400)
        #expect(credits.expiryText(at: 0, now: before) == "Expires 17 Jul 2026")
        #expect(credits.expiryText(at: 1, now: before) == "Expiry not published")
        #expect(credits.expiryText(at: 2, now: before) == "Expiry not published")
        #expect(credits.expiryText(at: -1, now: before) == "Expiry not published")
        let expired = try #require(MetricRowPresentation.ResetCredits(total: 1, expiries: [expiry]))
        #expect(expired.expiryText(at: 0, now: expiry.addingTimeInterval(86_400)) == "Expired 17 Jul 2026")
    }

    @Test("Codex usage credits stay with the plan and leave its quota figures unchanged")
    func creditsBelongToSubscription() {
        let credit = APICreditEntry(id: "openai.api-credits", vendorId: .openai,
            label: "Usage credits", metric: .credits(remaining: 62_500, unitName: "credits"))
        var snap = QuotaSnapshot(id: "openai", vendorId: .openai, displayName: "OpenAI",
            category: .aiSubscriptions, metric: .percentage(usedFraction: 1, displayDetails: nil),
            status: .measured(.critical), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row1: DualBarMetrics(primaryFraction: 1, label: "5H"))
        let originalFraction = snap.consumptionFraction
        snap.apiCredits = [credit]
        let presentation = MetricRowPresentation(snapshot: snap, now: now)
        #expect(credit.extendsSubscription)
        #expect(snap.apiCredits.filter { !$0.extendsSubscription }.isEmpty)
        #expect(presentation.subscriptionCredits.count == 1)
        #expect(presentation.subscriptionCredits.first?.figure == "63k credits")
        #expect(presentation.subscriptionCredits.first?.figure.hasSuffix("credits") == true)
        #expect(presentation.subscriptionCredits.first?.figure.contains("$") == false)
        #expect(presentation.subscriptionCredits.first?.detail == nil)
        #expect(presentation.subscriptionCredits.first?.spoken.contains("Usage credits") == true)
        #expect(snap.consumptionFraction == originalFraction)
        #expect(presentation.isExhausted)

        snap.staleReading = StaleReading(reason: .offline, at: now)
        let stale = MetricRowPresentation(snapshot: snap, now: now)
        #expect(stale.subscriptionCredits == presentation.subscriptionCredits)
        #expect(stale.subscriptionCredits.first?.spoken(stale: true).contains("stale") == true)
        #expect(stale.staleNote != nil)
    }

    @Test("the org monthly entitlement draws its own line and stays out of quota")
    func monthlyEntitlementPlacement() throws {
        let grant = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"123.45","next_grant_at":"2027-02-15T14:49:22Z"}"#.utf8), now: now))
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        #expect(MetricRowPresentation(snapshot: snapshot, now: now).monthlyCredit == nil)
        snapshot.monthlyAPICredit = grant
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        // The entitlement belongs to the linked Console organisation and is
        // not the promo-credit pool, so it keeps its own line even when no
        // promo credit is published.
        #expect(p.monthlyCredit?.title == "API Credit")
        #expect(p.monthlyCredit?.amountText == "$123.45")
        #expect(p.monthlyCredit?.spoken.contains("next credit") == true)
        #expect(p.monthlyPromo == nil)
        #expect(p.subscriptionCredits.isEmpty)
        #expect(snapshot.apiCredits.isEmpty)
        #expect(snapshot.consumptionFraction == nil)
        #expect(snapshot.quotaBars.isEmpty)
        #expect(snapshot.monthlyAPICredit == grant)
    }

    @Test("the org monthly entitlement is spoken with its next credit date")
    func monthlyCreditSpokenLabel() throws {
        let grant = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"123.45","next_grant_at":"2027-02-15T14:49:22Z"}"#.utf8), now: now))
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        func spoken(_ snapshot: QuotaSnapshot) -> String {
            MetricRowPresentation(snapshot: snapshot, now: now).combinedAccessibilityLabel(
                windows: nil, forecast: nil, creditsStale: false)
        }
        #expect(!spoken(snapshot).contains("monthly API grant"))
        snapshot.monthlyAPICredit = grant
        let current = spoken(snapshot)
        #expect(current.contains("$123.45 monthly API grant"))
        #expect(current.contains("remaining API credit unavailable"))
        #expect(current.contains("next credit"))
        snapshot.monthlyAPICredit?.refreshFailed = true
        #expect(spoken(snapshot).contains("stale monthly credit reading"))
    }

    @Test("the org credit meter measures the billing month, not a spend figure")
    func monthlyCreditCycleMeter() throws {
        let credit = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2026-11-15T00:00:00Z"}"#.utf8),
            now: now))
        let start = try #require(ISO8601DateFormatter().date(from: "2026-11-11T00:00:00Z"))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let meter = MonthlyCreditBarPresentation(credit: credit, now: start, calendar: utc)
        // The cycle is the calendar month ending 15 Nov: 15 Oct–15 Nov is 31
        // days, and 11 Nov is 27 of them. This is elapsed time, never API
        // spend, which the linked payload does not publish.
        #expect(meter.title == "API Credit")
        #expect(meter.amountText == "$200.00")
        #expect(abs((meter.fraction ?? 0) - 27.0 / 31.0) < 0.001)
        #expect(meter.percentText == "87%")
        #expect(meter.countdown == "4d")
        #expect(meter.spoken.contains("87% of the billing month elapsed"))
        #expect(meter.spoken.contains("next credit 15 November 2026"))
        #expect(!meter.spoken.lowercased().contains("used"))
    }

    @Test("no next grant date means no bar, never a fabricated percentage")
    func monthlyCreditWithoutGrantDate() throws {
        let credit = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"200"}"#.utf8), now: now))
        let meter = MonthlyCreditBarPresentation(credit: credit, now: now)
        #expect(meter.title == "API Credit")
        #expect(meter.amountText == "$200.00")
        #expect(meter.fraction == nil)
        #expect(meter.percentText == nil)
        #expect(meter.countdown == nil)
    }

    @Test("a passed or not-yet-started grant date draws no progress bar")
    func monthlyCreditCycleBounds() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let credit = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2026-11-15T00:00:00Z"}"#.utf8),
            now: now))
        // The date has passed: a stale read must not be pinned to 100%.
        let after = try #require(ISO8601DateFormatter().date(from: "2026-11-16T00:00:00Z"))
        let passed = MonthlyCreditBarPresentation(credit: credit, now: after, calendar: utc)
        #expect(passed.fraction == nil)
        #expect(passed.percentText == nil)
        #expect(passed.countdown == nil)

        // The next grant is more than a month away, so the cycle has not
        // started: no 0% bar either.
        let farCredit = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2026-12-30T00:00:00Z"}"#.utf8),
            now: now))
        let early = try #require(ISO8601DateFormatter().date(from: "2026-11-11T00:00:00Z"))
        let notStarted = MonthlyCreditBarPresentation(credit: farCredit, now: early, calendar: utc)
        #expect(notStarted.fraction == nil)
        #expect(notStarted.percentText == nil)
        #expect(notStarted.countdown == nil)
    }

    @Test("banked tickets split under the plan and the Fable row")
    func resetTicketGroupsFollowScopes() throws {
        let expiry = now.addingTimeInterval(20 * 86_400)
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        snapshot.resetCreditsAvailable = 4
        snapshot.resetCreditGroups = [
            ResetCreditGroup(scope: .plan, count: 1, expiries: [expiry]),
            ResetCreditGroup(scope: .model("Fable"), count: 3,
                             expiries: [expiry, expiry, expiry]),
        ]
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        #expect(p.resetCredits == nil)
        #expect(p.planResetCredits?.total == 1)
        #expect(p.modelResetCredits(for: "Fable")?.total == 3)
        #expect(p.modelResetCredits(for: "fable")?.total == 3)
        #expect(p.planResetCredits?.spoken
            == "General 1 banked reset credit, Ticket 1: 20 days remaining")
        #expect(p.modelResetCredits(for: "Fable")?.spoken
            == "Fable 3 banked reset credits, Ticket 1: 20 days remaining, "
                + "Ticket 2: 20 days remaining, Ticket 3: 20 days remaining")
        let label = p.combinedAccessibilityLabel(windows: nil, forecast: nil, creditsStale: false)
        #expect(label.contains("General 1 banked reset credit"))
        #expect(label.contains("Fable 3 banked reset credits"))
        #expect(p.unmatchedResetCredits(scopedLabels: []).map(\.scope) == [.model("Fable")])
        #expect(p.unmatchedResetCredits(scopedLabels: ["Fable"]).isEmpty)
    }

    @Test(arguments: [false, true])
    func spentPlanHidesModelTickets(blocked: Bool) {
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.critical), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row1: DualBarMetrics(primaryFraction: blocked ? nil : 0.999, label: "5H", isBlocked: blocked))
        snapshot.scopedBars = [DualBarMetrics(primaryFraction: 0.9, label: "Fable")]
        snapshot.resetCreditGroups = [
            ResetCreditGroup(scope: .plan, count: 1, expiries: []),
            ResetCreditGroup(scope: .model("Fable"), count: 1, expiries: []),
        ]
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        #expect(p.planResetCredits?.total == 1)
        #expect(p.visibleScopedBars.isEmpty)
        #expect(p.modelResetCredits(for: "Fable") == nil)
        // Hidden beside its line, so it is unmatched and the Wallet draws it.
        #expect(p.unmatchedResetCredits(scopedLabels: []).map(\.scope) == [.model("Fable")])
        #expect(p.combinedAccessibilityLabel(windows: nil, forecast: nil, creditsStale: false)
            .contains("Fable 1 banked reset credit"))

        let wallet = WalletPresentation(snapshots: [snapshot], now: now).rows
        #expect(wallet.contains { $0.title.contains("Fable") && $0.symbol == "ticket.fill" })
    }

    @Test("a usable plan keeps the Fable ticket beside its line, not in the Wallet")
    func usablePlanKeepsModelTicketInSubscriptions() {
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row1: DualBarMetrics(primaryFraction: 0.2, label: "WK",
                                 resetsAt: now.addingTimeInterval(86_400), windowLength: 7 * 86_400))
        snapshot.scopedBars = [DualBarMetrics(primaryFraction: 0.3, label: "Fable")]
        snapshot.resetCreditGroups = [ResetCreditGroup(scope: .model("Fable"), count: 1, expiries: [])]
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        #expect(p.modelResetCredits(for: "Fable")?.total == 1)
        let wallet = WalletPresentation(snapshots: [snapshot], now: now).rows
        #expect(!wallet.contains { $0.title.contains("Fable") })
    }

    @Test("a payload with only a model group draws no plan ticket")
    func onlyModelGroupDrawsNoPlanStrip() {
        let expiry = now.addingTimeInterval(20 * 86_400)
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        snapshot.resetCreditsAvailable = 3
        snapshot.resetCreditGroups = [
            ResetCreditGroup(scope: .model("Fable"), count: 3,
                             expiries: [expiry, expiry, expiry]),
        ]
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        #expect(p.planResetCredits == nil)
        #expect(p.resetCredits == nil)
        #expect(p.modelResetCredits(for: "Fable")?.total == 3)
        #expect(p.unmatchedResetCredits(scopedLabels: ["Fable"]).isEmpty)
    }

    @Test("a ticket's visible expiry says how long is left, not the absolute date alone")
    func ticketExpiryPhrase() throws {
        let expiry = try #require(ISO8601DateFormatter().date(from: "2026-07-17T12:00:00Z"))
        let credits = try #require(MetricRowPresentation.ResetCredits(total: 2, expiries: [expiry, nil]))
        let before = expiry.addingTimeInterval(-20 * 86_400)
        #expect(credits.expiryPhrase(at: 0, now: before) == "20d remaining")
        #expect(credits.expiryPhrase(at: 1, now: before) == "Expiry not published")
        #expect(credits.expiryPhrase(at: 0, now: expiry.addingTimeInterval(86_400))
            == "Expired 17 Jul 2026")
    }

    @Test("a model-scoped window is spoken on its own line and stays out of plan-wide figures")
    func scopedWindowSpeech() {
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.warning), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row2: DualBarMetrics(primaryFraction: 0.57, label: "WK", windowLength: QuotaWindow.week))
        snapshot.scopedBars = [DualBarMetrics(
            primaryFraction: 0.75,
            expectedPaceFraction: 0.5,
            label: "Fable",
            resetsAt: now.addingTimeInterval(5 * 86_400),
            windowLength: QuotaWindow.week)]
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        #expect(p.scopedSpeech?.contains("Fable weekly 75% used") == true)
        #expect(p.scopedSpeech?.contains("resets in 5 days") == true)
        // The scoped cap is not a plan-wide bar: it cannot drive exhaustion,
        // the menu-bar urgency or the advice engine's worst window.
        #expect(snapshot.quotaBars.map(\.label) == ["WK"])
        #expect(snapshot.status == .measured(.warning))
        #expect(p.combinedAccessibilityLabel(windows: nil, forecast: nil, creditsStale: false)
            .contains("Fable weekly 75% used"))
    }

    @Test("a blocked scoped window speaks the blocked state beside its percentage")
    func blockedScopedWindowSpeech() {
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row2: DualBarMetrics(primaryFraction: 0.2, label: "WK", windowLength: QuotaWindow.week))
        snapshot.scopedBars = [DualBarMetrics(
            primaryFraction: 1,
            label: "Fable",
            isBlocked: true,
            resetsAt: now.addingTimeInterval(5 * 86_400),
            windowLength: QuotaWindow.week)]
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        #expect(p.scopedSpeech?.contains("100% used") == true)
        #expect(p.scopedSpeech?.contains("blocked") == true)
    }

    @Test("a scoped bar with a published balance speaks that balance")
    func scopedBalanceSpeech() {
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        snapshot.scopedBars = [DualBarMetrics(
            primaryFraction: nil, label: "Fable", balanceText: "$12.50")]
        let p = MetricRowPresentation(snapshot: snapshot, now: now)
        #expect(p.scopedSpeech == "Fable weekly $12.50 remaining, no percentage")
    }

    @Test("other credit pools remain separate and missing credits draw nothing")
    func otherPoolsRemainSeparate() {
        let credit = APICreditEntry(id: "claude.extra-usage", vendorId: .claude,
            label: "API credits", metric: .credits(remaining: 100, unitName: "credits"))
        #expect(!credit.extendsSubscription)
        let snap = QuotaSnapshot(id: "openai", vendorId: .openai, displayName: "OpenAI",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        #expect(MetricRowPresentation(snapshot: snap, now: now).subscriptionCredits.isEmpty)
    }

    @Test("a missing quota response names the vendor's reason instead of denying an API exists")
    func staleReasonIsSpecific() {
        let reason = UnavailableReason.unsupported("Muse reported no subscription usage")
        let display = MetricRowPresentation.staleDisplay(StaleReading(reason: reason, at: now), figuresAt: now, now: now)
        #expect(reason.headline == "No quota reading")
        #expect(display?.visible.contains("Muse reported no subscription usage") == true)
        #expect(display?.spoken.contains("Muse reported no subscription usage") == true)
    }
}
