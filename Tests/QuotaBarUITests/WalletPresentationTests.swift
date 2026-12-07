import Foundation
import Testing
@testable import QuotaBarCore
@testable import QuotaBarUI

@Suite("Wallet")
struct WalletPresentationTests {
    typealias F = GlanceFixtures
    let now = GlanceFixtures.now

    var wallet: WalletPresentation {
        WalletPresentation(snapshots: GlancePresentation(snapshots: F.batchWithWallet, now: now).walletSnapshots,
                           now: now)
    }

    /// ChatGPT's monthly API credit. Its title is "API Credit", as Claude's and
    /// Gemini's are (owner, 7 Dec 2026), so only its vendor tells it apart.
    static func chatGPTAPICredit(in presentation: WalletPresentation) -> WalletPresentation.Row? {
        presentation.rows.first { $0.vendor == .openai && $0.title == "API Credit" }
    }

    @Test func googleGrantKeepsItsOwnIdentityAndMoneyBesideTheConfiguredCap() throws {
        let account = GoogleDeveloperGrant.Account(email: "grant@example.test", billingID: "000000-AAAAAA-BBBBBB")
        let grant = GoogleDeveloperGrant(account: account, currency: "AUD", total: 14, remaining: 8.25,
                                         expiresAt: now.addingTimeInterval(86_400))
        let snapshots = GlancePresentation(snapshots: F.batchWithWallet, now: now).walletSnapshots
        let rows = WalletPresentation(snapshots: snapshots, now: now, googleAccount: account, googleGrant: grant).rows
        #expect(Array(rows.dropLast()) == wallet.rows)
        let row = try #require(rows.last)
        // Drawn short so it fits one line (owner, 7 Dec 2026); spoken in full.
        #expect(row.title == "Dev Program")
        #expect(row.spoken.hasPrefix("Google Developer Program, grant@example.test"))
        #expect(row.figure == "A$8.25 / A$14.00")
        #expect(row.spoken.contains("grant@example.test"))
        #expect(row.spoken.contains("A$8.25 left of A$14.00 (AUD), Expires"))
        #expect(row.spoken.contains("000000-AAAAAA-BBBBBB"))
        #expect(row.snapshotID.isEmpty && row.balanceSeriesID == nil)
        guard case .credit(let meter) = row.meter else { Issue.record("Grant has no usage meter"); return }
        #expect(meter.resetsAt == grant.expiresAt && meter.paceMarker == nil)
        #expect(abs((meter.primaryFraction ?? 0) - 5.75 / 14) < 0.0001)
    }

    @Test func googleGrantDoesNotDisplayAmountsForExpiredFailedOrOtherAccountReads() throws {
        let account = GoogleDeveloperGrant.Account(email: "grant@example.test", billingID: "000000-AAAAAA-BBBBBB")
        let other = GoogleDeveloperGrant.Account(email: "other@example.test", billingID: "000000-CCCCCC-DDDDDD")
        let grant = GoogleDeveloperGrant(account: account, currency: "USD", total: 10, remaining: 9,
                                         expiresAt: now.addingTimeInterval(60))
        let cases: [(Date, GoogleDeveloperGrant.Account, GoogleDeveloperGrant.Failure?, String)] = [
            (now.addingTimeInterval(60), account, nil, "Expired"),
            (now.addingTimeInterval(60), account, .offline, "Expired"),
            (now, account, .wrongAccount, "Account changed"),
            (now, other, nil, "Awaiting read"),
        ]
        for (date, identity, failure, status) in cases {
            let row = try #require(WalletPresentation(snapshots: [], now: date, googleAccount: identity,
                                                       googleGrant: grant, googleFailure: failure).rows.first)
            #expect(row.figure == status)
            #expect(row.meter == nil)
            #expect(row.statusNote == (failure == .wrongAccount ? "Reconnect in Settings → Gemini" : nil))
        }
        #expect(WalletPresentation(snapshots: [], now: now, googleGrant: grant).rows.isEmpty)
    }

    @Test func transientGoogleGrantFailureKeepsTheReadingWithItsStatus() throws {
        let account = GoogleDeveloperGrant.Account(email: "grant@example.test", billingID: "000000-AAAAAA-BBBBBB")
        let grant = GoogleDeveloperGrant(account: account, currency: "USD", total: 10, remaining: 9,
                                         expiresAt: now.addingTimeInterval(60))
        let row = try #require(WalletPresentation(snapshots: [], now: now, googleAccount: account,
                                                   googleGrant: grant, googleFailure: .offline).rows.first)
        #expect(row.figure == "$9.00 / $10.00")
        #expect(row.tag == "last reading")
        #expect(row.statusNote == "Last reading")
        #expect(row.spoken.contains("Could not reach Google Benefits"))
    }

    @Test(arguments: [(125.0, "125/300 EUR"), (125.25, "125.25/300 EUR")])
    func googleGrantShowsTheCurrencyCodeOnceInTheMeter(remaining: Double, figure: String) throws {
        let account = GoogleDeveloperGrant.Account(email: "grant@example.test", billingID: "000000-AAAAAA-BBBBBB")
        let grant = GoogleDeveloperGrant(account: account, currency: "EUR", total: 300, remaining: Decimal(remaining),
                                         expiresAt: now.addingTimeInterval(86_400))
        let row = try #require(WalletPresentation(snapshots: [], now: now, googleAccount: account,
                                                   googleGrant: grant).rows.first)
        #expect(row.figure == figure)
        #expect(row.spoken.contains("\(MoneyText.format(grant.remaining, code: "EUR")) left of 300.00 EUR"))
    }

    @Test("Wallet uses short titles for credits whose icons identify the provider")
    func singleLines() {
        #expect(wallet.rows.map(\.title) == [
            "API Credit", "API Credit", "Bonus Credit", "API Credit",
            "OpenRouter", "DeepSeek",
        ])
    }

    @Test("ChatGPT has two credit lines: its bonus credit count and its monthly API credit")
    func chatGPTCredits() throws {
        let bonus = try #require(wallet.rows.first { $0.title == "Bonus Credit" })
        #expect(bonus.figure == "60k credits" && bonus.figureRole == "left")
        // The drawn count is compact; the exact one the vendor published has to
        // survive where the number can be read in full.
        #expect(bonus.spoken.contains("60,085 credits left"))
        let api = try #require(Self.chatGPTAPICredit(in: wallet))
        #expect(api.figure == "$4.00 left" && api.figureRole == "left")
        // Named for its provider where it is spoken, since the drawn title is
        // the same two words Claude's and Gemini's lines carry.
        #expect(api.spoken.hasPrefix("ChatGPT API credit"))
    }

    @Test("a billing connection with no grant is visible without a made-up balance")
    func noCurrentOpenAIMonthlyGrant() throws {
        var snapshot = try #require(F.batchWithWallet.first { $0.vendorId == .openai })
        snapshot.apiCredits = []
        snapshot.openAIMonthlyCredit = nil
        snapshot.openAIMonthlyCreditStatus = .noCurrentGrant
        let glance = GlancePresentation(snapshots: [snapshot], now: now)
        let row = try #require(Self.chatGPTAPICredit(
            in: WalletPresentation(snapshots: glance.walletSnapshots, now: now)))
        #expect(row.figure == "No current monthly grant")
        #expect(row.meter == nil)
    }

    @Test("when every listed grant is used up, the row says $0.00 left in red and picks no grant")
    func everyOpenAIGrantUsed() throws {
        var snapshot = try #require(F.batchWithWallet.first { $0.vendorId == .openai })
        snapshot.apiCredits = []
        snapshot.openAIMonthlyCredit = nil
        snapshot.openAIMonthlyCreditStatus = .grantsSpent
        let glance = GlancePresentation(snapshots: [snapshot], now: now)
        let row = try #require(Self.chatGPTAPICredit(
            in: WalletPresentation(snapshots: glance.walletSnapshots, now: now)))
        #expect(row.figure == "$0.00 left" && row.figureRole == "left")
        #expect(row.tone == .exhausted)
        #expect(row.meter == nil)
        #expect(row.spoken.contains("All grants used"))
        // The other statuses stay states of the connection, never a figure.
        for other in [OpenAIMonthlyCreditStatus.noCurrentGrant, .awaitingBilling, .readFailed] {
            snapshot.openAIMonthlyCreditStatus = other
            let state = try #require(Self.chatGPTAPICredit(in: WalletPresentation(
                snapshots: GlancePresentation(snapshots: [snapshot], now: now).walletSnapshots, now: now)))
            #expect(state.figure == other.label && state.tone == .unknown && state.figureRole == nil)
        }
    }

    @Test("an exhausted current monthly grant shows the measured zero")
    func exhaustedOpenAIMonthlyGrant() throws {
        var snapshot = try #require(F.batchWithWallet.first { $0.vendorId == .openai })
        snapshot.openAIMonthlyCredit = OpenAIMonthlyCredit(grantUSD: 100, remainingUSD: 0,
            periodStart: nil, periodEnd: now.addingTimeInterval(86_400), measuredAt: now)
        let row = try #require(Self.chatGPTAPICredit(in: WalletPresentation(snapshots: [snapshot], now: now)))
        #expect(row.figure == "$0.00 left")
        #expect(row.tone == .exhausted)
        // A spent grant still draws its meter, with the expiry beside it.
        guard case .credit(let bar)? = row.meter else {
            Issue.record("the spent ChatGPT API credit has no meter"); return
        }
        #expect(bar.primaryFraction == 1)
        #expect(bar.resetsAt == now.addingTimeInterval(86_400))
    }

    @Test("a credit with an expiry draws a provider-style bar; the even-use tick only where its period is published")
    func creditMeters() throws {
        // ChatGPT's monthly API credit publishes its period: bar and tick.
        guard case .credit(let api)? = Self.chatGPTAPICredit(in: wallet)?.meter else {
            Issue.record("ChatGPT API has no credit bar"); return
        }
        #expect(abs((api.primaryFraction ?? 0) - 0.96) < 0.001)
        let pace = try #require(api.paceMarker)
        // Even use over the calendar month ending at the cycle end (OpenAI
        // publishes no cycle start; `OpenAIMonthlyCredit.entry`).
        let end = now.addingTimeInterval(26 * 86_400)
        let month = try #require(DualBarMetrics.monthWindowLength(endingAt: end))
        #expect(abs(pace - (1 - end.timeIntervalSince(now) / month)) < 0.001)
        #expect(GlancePresentation.window(for: api, now: now).isAheadOfPace)
        // The bonus credits publish an expiry but no start: a bar to the
        // expiry, no tick.
        guard case .credit(let bonus)? = wallet.rows.first(where: { $0.title == "Bonus Credit" })?.meter else {
            Issue.record("ChatGPT bonus has no credit bar"); return
        }
        #expect(abs((bonus.primaryFraction ?? 0) - (75_000 - 60_085) / 75_000) < 0.001)
        #expect(bonus.resetsAt == now.addingTimeInterval(38 * 86_400))
        #expect(bonus.paceMarker == nil)
    }

    @Test("a confirmed grant date gives the bonus bar its even-use tick over the grant's own period")
    func bonusGrantDate() throws {
        // The owner's grant: 62,500 credits, granted 30 Sep 2026, expiring at
        // the end of 31 Dec 2026, read on 24 Nov with 44,135 left.
        var snapshots = F.batchWithWallet
        let i = try #require(snapshots.firstIndex { $0.vendorId == .openai })
        let start = now.addingTimeInterval(-55 * 86_400)
        let end = now.addingTimeInterval(37 * 86_400)
        snapshots[i].apiCredits = [APICreditEntry(
            id: "openai.api-credits", vendorId: .openai, label: "Usage credits",
            metric: .credits(remaining: 44_135, unitName: "credits"),
            creditGrant: OpenAICreditGrant(total: 62_500, expiresAt: end, grantedAt: start))]
        let rows = WalletPresentation(snapshots: snapshots, now: now).rows
        guard case .credit(let bonus)? = rows.first(where: { $0.title == "Bonus Credit" })?.meter else {
            Issue.record("ChatGPT bonus has no credit bar"); return
        }
        #expect(abs((bonus.primaryFraction ?? 0) - (62_500 - 44_135) / 62_500) < 0.001)
        // 55 of the grant's 92 days have passed.
        let pace = try #require(bonus.paceMarker)
        #expect(abs(pace - 55.0 / 92.0) < 0.001)
        // Well short of even use: a lot is at risk of expiring unspent.
        #expect(bonus.paceStanding == .behind)
    }

    @Test("a time-only credit draws an elapsed-month meter, never a spend bar")
    func elapsedMeters() throws {
        for vendor in [VendorIdentifier.claude, .gemini] {
            let row = try #require(wallet.rows.first { $0.vendor == vendor && $0.title == "API Credit" })
            guard case .elapsed(let fraction, let countdown, let resetsAt, let windowLength, let caption)? = row.meter else {
                Issue.record("\(vendor) has no elapsed meter"); continue
            }
            #expect(fraction > 0 && fraction < 1)
            #expect(countdown != nil)
            if row.vendor == .claude { #expect(caption?.hasSuffix("% elapsed") == true) }
            // The cycle travels with the share, or the bar has no tick: a
            // position with nothing behind it is exactly what `evenPace` refuses.
            #expect(resetsAt != nil && (windowLength ?? 0) > 0)
            let bar = DualBarMetrics(primaryFraction: nil, expectedPaceFraction: fraction,
                                     label: "MO", resetsAt: resetsAt, windowLength: windowLength)
            #expect(bar.paceMarker != nil)
        }
    }

    @Test("each balance names its recorded series so its trend draws; credits with a bar do not")
    func balanceTrends() throws {
        let snapshots = GlancePresentation(snapshots: F.batchWithWallet, now: now).walletSnapshots
        for vendor in [VendorIdentifier.openrouter, .deepseek] {
            let snapshot = try #require(snapshots.first { $0.vendorId == vendor })
            let row = try #require(wallet.rows.first { $0.vendor == vendor })
            let id = try #require(BalanceSeries.of(snapshot)?.id)
            #expect(row.balanceSeriesID == id)
            #expect(row.meter == nil)
        }
    }

    @Test("a Fable ticket is not in the Wallet: it sits beside the Fable line in Subscriptions")
    func modelTicketsLeaveTheWallet() throws {
        // No ticket line at all: the fixture's only ticket is Fable's, and a
        // leak could carry any label, so count ticket lines rather than names.
        #expect(!wallet.rows.contains { $0.symbol == "ticket.fill" })
        // A plan-wide ticket still has its line.
        var snapshots = F.batchWithWallet
        let i = try #require(snapshots.firstIndex { $0.claudeAccount?.id == F.primary.id })
        snapshots[i].resetCreditGroups.append(ResetCreditGroup(scope: .plan, count: 1,
                                                               expiries: [now.addingTimeInterval(20 * 86_400)]))
        snapshots[i].resetCreditsAvailable = 2
        let w = WalletPresentation(snapshots: snapshots, now: now)
        #expect(w.rows.contains { $0.title == "Claude reset · Primary" && $0.figure == "20d remaining" })
    }

    @Test("a model ticket with no model line to sit beside stays in the Wallet")
    func unmatchedModelTicket() throws {
        var snapshot = try #require(F.batchWithWallet.first { $0.claudeAccount?.id == F.primary.id })
        snapshot.scopedBars = []   // no Fable line in Providers
        let w = WalletPresentation(snapshots: [snapshot], now: now)
        #expect(w.rows.contains { $0.title == "Fable reset" })
    }

    @Test("a named account is in the title; a vendor's single account is not named")
    func accountInTitle() throws {
        let grant = try #require(wallet.rows.first { $0.vendor == .claude && $0.title == "API Credit" })
        #expect(grant.figure == "$200.00 grant" && grant.figureRole == "grant")
        #expect(grant.spoken.contains("remaining API credit unavailable"))
        let chatGPT = wallet.rows.filter { $0.vendor == .openai }
        #expect(!chatGPT.isEmpty)
        #expect(chatGPT.allSatisfy { !$0.title.contains("·") })
    }

    @Test("a named account's credit names the account once, as the provider stamps it on the entry")
    func namedAccountCreditNamedOnce() throws {
        // `ClaudeQuotaProvider` gives a named account's entries its
        // `accountName`; the Wallet already names the account from the
        // snapshot, so taking the entry's own title as well printed
        // "Claude · Primary Extra usage · Primary".
        var claude = F.claude(F.primary, [F.bar("WK", 0.3, resetsInHours: 100, windowHours: 168)])
        claude.apiCredits = [APICreditEntry(id: F.primary.id + "|claude.extra-usage", vendorId: .claude,
            label: "Extra usage", metric: .currency(balance: 42, limit: nil, spent: nil, currencyCode: "USD"),
            poolID: "claude.extra-usage", accountID: claude.id, accountName: F.primary.name)]
        let rows = WalletPresentation(snapshots: [claude], now: now).rows
        #expect(rows.map(\.title) == ["Claude Extra usage · Primary"])
    }

    @Test("each Google account's Gemini API credit is its own configured line, named for the account")
    func geminiCreditPerAccount() throws {
        // main and burner each bill to their own Cloud Billing account
        // (owner, 24 Nov 2026): two pools, two lines.
        var snapshots = GlancePresentation(snapshots: F.batchWithWallet, now: now).walletSnapshots
        var second = try #require(F.batch.first { $0.vendorId == .gemini && $0.antigravityAccount?.id == F.account2.id })
        second.geminiAPICredit = GeminiAPICredit(currencyCode: "AUD", monthlySpendCap: 14,
                                                 configuredAt: now.addingTimeInterval(-86_400))
        snapshots.append(second)
        let rows = WalletPresentation(snapshots: snapshots, now: now).rows.filter { $0.vendor == .gemini && $0.figureRole == "cap" }
        #expect(rows.map(\.title) == ["API Credit · Account 1", "API Credit · Account 2"])
        #expect(rows.map(\.figure) == ["A$25.00 cap", "A$14.00 cap"] && rows.allSatisfy { $0.figureRole == "cap" })
        // No CONFIGURED tag (owner, 26 Nov 2026): the line is only drawn for a
        // figure the user typed, so the tag distinguished it from nothing.
        #expect(rows.allSatisfy { $0.tag == nil })
    }

    @Test("one account's credit is one line however many of its routes carry it")
    func geminiCreditOncePerAccount() throws {
        var snapshots = GlancePresentation(snapshots: F.batchWithWallet, now: now).walletSnapshots
        // The same account read through a second route carries the credit too.
        snapshots.append(try #require(snapshots.first { $0.geminiAPICredit != nil }))
        let rows = WalletPresentation(snapshots: snapshots, now: now).rows.filter { $0.vendor == .gemini && $0.figureRole == "cap" }
        #expect(rows.map(\.title) == ["API Credit"])
    }

    @Test("an unreadable pool carrying a credit adds no 'Not configured' line")
    func unreadablePoolIsNotABalance() {
        var gemini = F.snapshot("agy:gemini", .gemini, "Gemini", [], status: .unavailable(.notConfigured))
        gemini.geminiAPICredit = GeminiAPICredit(currencyCode: "AUD", monthlySpendCap: 14,
                                                 configuredAt: now.addingTimeInterval(-86_400))
        let w = WalletPresentation(snapshots: [gemini], now: now)
        #expect(w.rows.map(\.title) == ["API Credit"])
        #expect(!w.rows.contains { $0.figure == "Not configured" })
    }

    @Test("a balance vendor that was never configured has no line")
    func unconfiguredBalance() {
        let unconfigured = QuotaSnapshot(id: "openrouter", vendorId: .openrouter, displayName: "OpenRouter",
            category: .apiSpendAndCredits, metric: .currency(balance: 0, limit: nil, spent: nil, currencyCode: "USD"),
            status: .unavailable(.notConfigured), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row1: nil, row2: nil)
        #expect(WalletPresentation(snapshots: [unconfigured], now: now).rows.isEmpty)
    }

    @Test("OpenRouter and DeepSeek's own credit are Wallet lines, never Subscriptions rows, overdrawn or empty")
    func directBalancesLiveInTheWallet() throws {
        // The figures from the owner's popover on 24 Nov 2026: DeepSeek's
        // API credit overdrawn by a cent, OpenRouter at zero.
        var snapshots = F.batch.filter { $0.vendorId != .deepseek && $0.vendorId != .openrouter }
        snapshots.append(F.balance("deepseek", .deepseek, "DeepSeek", Decimal(string: "-0.01")!))
        snapshots.append(F.balance("openrouter", .openrouter, "OpenRouter", 0))

        let grid = ProviderGridPresentation(snapshots: snapshots,
                                            serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
        #expect(!grid.groups.contains { $0.id == .openrouter })
        #expect(!grid.groups.flatMap(\.pools).contains { $0.id == "deepseek" || $0.id == "openrouter" })

        let rows = WalletPresentation(snapshots: GlancePresentation(snapshots: snapshots, now: now).walletSnapshots,
                                      now: now).rows
        let deepSeek = try #require(rows.first { $0.id == "deepseek#balance" })
        #expect(deepSeek.title == "DeepSeek")
        #expect(deepSeek.figure == "-$0.01")
        // Overdrawn: no "left" under a figure that is below zero.
        #expect(deepSeek.figureRole == nil)
        #expect(deepSeek.tone == .negative)
        let openRouter = try #require(rows.first { $0.id == "openrouter#balance" })
        #expect(openRouter.figure == "$0.00" && openRouter.figureRole == "left")
        // An empty balance is drawn in the same error red as an overdrawn one (owner, 7 Dec 2026).
        #expect(openRouter.tone == .exhausted)
    }

    @Test("a published zero credit count on the plan's credit line is red too")
    func zeroSubscriptionCreditsAreRed() throws {
        var snapshot = try #require(F.batchWithWallet.first { $0.vendorId == .openai })
        // No saved grant, so the plan's credit line is the plain fallback row.
        snapshot.apiCredits = [APICreditEntry(
            id: "openai.api-credits", vendorId: .openai, label: "Usage credits",
            metric: .credits(remaining: 0, unitName: "credits"))]
        let rows = WalletPresentation(snapshots: [snapshot], now: now).rows
        let bonus = try #require(rows.first { $0.figure?.hasPrefix("0 credits") == true })
        #expect(bonus.tone == .exhausted)
    }

    @Test("only a zero balance is red: money left stays normal, and a zero spend total is not a balance")
    func zeroBalanceToneIsRedOnlyForBalances() {
        func money(_ balance: Decimal) -> MetricType {
            .currency(balance: balance, limit: nil, spent: nil, currencyCode: "USD")
        }
        #expect(WalletPresentation.balanceTone(money(0), basis: .accountCredit) == .exhausted)
        #expect(WalletPresentation.balanceTone(money(0), basis: nil) == .exhausted)
        #expect(WalletPresentation.balanceTone(money(Decimal(string: "-0.01")!), basis: .accountCredit) == .negative)
        #expect(WalletPresentation.balanceTone(money(Decimal(string: "0.01")!), basis: .accountCredit) == .normal)
        // Zero spent is a fact about spending, not an empty account.
        #expect(WalletPresentation.balanceTone(money(0), basis: .lifetimeSpend) == .normal)
        #expect(WalletPresentation.balanceTone(.credits(remaining: 0, unitName: "credits"), basis: nil) == .exhausted)
        #expect(WalletPresentation.balanceTone(.credits(remaining: 60_085, unitName: "credits"), basis: nil) == .normal)
        // No figure published is not zero.
        #expect(WalletPresentation.balanceTone(.credits(remaining: nil, unitName: "credits"), basis: nil) == .normal)
    }

    @Test("Refuseless's prepaid balance is a Wallet line with a trend, never a Subscriptions row or a gauge")
    func refuselessBalanceLivesInTheWallet() throws {
        let refuseless = F.balance("refuseless", .refuseless, "Refuseless", Decimal(string: "69.999906")!)
        let snapshots = F.batch + [refuseless]

        let grid = ProviderGridPresentation(snapshots: snapshots,
                                            serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
        #expect(!grid.groups.contains { $0.id == .refuseless })
        #expect(!grid.groups.flatMap(\.pools).contains { $0.id == "refuseless" })

        let rows = WalletPresentation(snapshots: GlancePresentation(snapshots: snapshots, now: now).walletSnapshots,
                                      now: now).rows
        let line = try #require(rows.first { $0.id == "refuseless#balance" })
        #expect(line.title == "Refuseless")
        #expect(line.vendor == .refuseless)
        #expect(line.figure == "$70.00" && line.figureRole == "left")
        #expect(line.tone == .normal)
        // A balance has no window: no meter, and its recorded series draws the trend.
        #expect(line.meter == nil)
        #expect(line.balanceSeriesID == BalanceSeries.of(refuseless)?.id)
        #expect(line.balanceSeriesID != nil)
    }

    @Test("a balance that could not be read, or whose newest poll failed, shows its next step under the name")
    func unreadBalanceShowsItsRemedy() throws {
        func line(_ snapshot: QuotaSnapshot) throws -> WalletPresentation.Row {
            let walletSnapshots = GlancePresentation(snapshots: F.batch + [snapshot], now: now).walletSnapshots
            return try #require(WalletPresentation(snapshots: walletSnapshots, now: now).rows
                .first { $0.id == "refuseless#balance" })
        }
        func unread(_ reason: UnavailableReason) -> QuotaSnapshot {
            QuotaSnapshot(id: "refuseless", vendorId: .refuseless, displayName: "Refuseless",
                category: .apiSpendAndCredits,
                metric: .subscription(tierName: reason.headline, renewalDate: nil),
                status: .unavailable(reason), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        }

        // A first read answered by a firewall: the headline alone says nothing
        // about a block, so the remedy is what the owner needs on the row.
        let blocked = try line(unread(.unsupported("Refuseless did not answer in its API's format")))
        #expect(blocked.figure == UnavailableReason.unsupported("").headline)
        #expect(blocked.detail == "Refuseless did not answer in its API's format")

        let throttled = try line(unread(.rateLimited(retryAfter: nil)))
        #expect(throttled.detail == UnavailableReason.rateLimited(retryAfter: nil).remedy)

        // The newest poll failed after a good read: the figure stays, with why.
        var carried = F.balance("refuseless", .refuseless, "Refuseless", Decimal(string: "24.88")!)
        carried.staleReading = StaleReading(reason: .unsupported("Refuseless did not answer in its API's format"), at: now)
        let kept = try line(carried)
        #expect(kept.figure == "$24.88" && kept.tag == "last reading")
        #expect(kept.detail == "Refuseless did not answer in its API's format")

        // A healthy line has nothing to explain.
        #expect(try line(F.balance("refuseless", .refuseless, "Refuseless", 24)).detail == nil)
    }

    @Test("a Refuseless key that was never configured draws no Wallet line")
    func unconfiguredRefuselessIsAbsent() {
        let unconfigured = QuotaSnapshot(id: "refuseless", vendorId: .refuseless, displayName: "Refuseless",
            category: .apiSpendAndCredits,
            metric: .subscription(tierName: UnavailableReason.notConfigured.headline, renewalDate: nil),
            status: .unavailable(.notConfigured), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        #expect(!WalletPresentation(snapshots: [unconfigured], now: now).rows.contains { $0.vendor == .refuseless })
    }

    @Test("a balance that could not be read is still a Wallet line, saying why, and in Subscriptions nowhere")
    func unreadableBalanceStaysVisible() throws {
        // The placeholder `QuotaManager.unavailableSnapshot` builds before a
        // first good poll: no balance, so its metric is not currency.
        let failed = QuotaSnapshot(id: "openrouter", vendorId: .openrouter, displayName: "OpenRouter",
            category: .apiSpendAndCredits,
            metric: .subscription(tierName: UnavailableReason.offline.headline, renewalDate: nil),
            status: .unavailable(.offline), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        let snapshots = F.batch.filter { $0.vendorId != .openrouter } + [failed]
        let grid = ProviderGridPresentation(snapshots: snapshots,
                                            serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now)
        #expect(!grid.groups.flatMap(\.pools).contains { $0.id == "openrouter" })
        let rows = WalletPresentation(snapshots: GlancePresentation(snapshots: snapshots, now: now).walletSnapshots,
                                      now: now).rows
        let line = try #require(rows.first { $0.id == "openrouter#balance" })
        #expect(line.figure == UnavailableReason.offline.headline)
        #expect(line.tone == .unknown)
    }

    @Test("every Wallet line opens the inspector of the snapshot it came from")
    func linesOpenTheirSnapshot() throws {
        let snapshots = GlancePresentation(snapshots: F.batchWithWallet, now: now).walletSnapshots
        let rows = WalletPresentation(snapshots: snapshots, now: now).rows
        #expect(!rows.isEmpty)
        for row in rows {
            let source = try #require(snapshots.first { $0.id == row.snapshotID }, "\(row.title)")
            #expect(source.vendorId == row.vendor, "\(row.title)")
        }
        // The Console credit opens its Claude account's inspector.
        let console = try #require(rows.first { $0.vendor == .claude && $0.title == "API Credit" })
        #expect(snapshots.first { $0.id == console.snapshotID }?.claudeAccount?.id == F.primary.id)
    }

    @Test("a credit read on its own says LAST READING from its own read, not the quota poll's")
    func creditFreshnessIsItsOwn() throws {
        var snapshots = F.batchWithWallet
        let ai = try #require(snapshots.firstIndex { $0.vendorId == .openai })
        let claude = try #require(snapshots.firstIndex { $0.claudeAccount?.id == F.primary.id })
        func tags(_ batch: [QuotaSnapshot]) -> [String: String?] {
            let rows = WalletPresentation(snapshots: GlancePresentation(snapshots: batch, now: now).walletSnapshots,
                                          now: now).rows
            // Two lines are titled "API Credit" (ChatGPT's and Claude's), so
            // the key names the vendor too.
            return Dictionary(uniqueKeysWithValues: rows.filter { $0.vendor != .gemini }
                .map { ("\($0.vendor.rawValue) \($0.title)", $0.tag) })
        }
        // Quota polls failed; both credits' own reads are fresh: no tag.
        snapshots[ai].staleReading = StaleReading(reason: .offline, at: now)
        snapshots[claude].staleReading = StaleReading(reason: .offline, at: now)
        var t = tags(snapshots)
        #expect(t["openai API Credit"] == .some(nil))
        #expect(t["claude API Credit"] == .some(nil))
        // The bonus credit rides the quota poll, so it is stale with it.
        #expect(t["openai Bonus Credit"] == .some("last reading"))

        // Quota fresh; the credits' own reads failed: tagged.
        snapshots[ai].staleReading = nil
        snapshots[claude].staleReading = nil
        snapshots[ai].openAIMonthlyCredit?.refreshFailed = true
        snapshots[claude].monthlyAPICredit?.refreshFailed = true
        t = tags(snapshots)
        #expect(t["openai API Credit"] == .some("last reading"))
        #expect(t["claude API Credit"] == .some("last reading"))
        #expect(t["openai Bonus Credit"] == .some(nil))
    }
}
