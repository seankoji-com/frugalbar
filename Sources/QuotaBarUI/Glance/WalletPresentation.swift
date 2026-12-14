import Foundation
import QuotaBarCore

/// The Wallet: every credit, balance and plan-wide reset ticket, one line each,
/// with no group headers and no subtitle (owner, 24 Nov 2026).
///
/// A row's title names its provider, and its account where the provider has
/// named accounts ("Claude Console · Primary"). A credit with a period draws
/// the same bar the provider rows draw (`Meter.credit`: "% used", the even-use
/// tick, the countdown); a credit published only as time through a month
/// draws an informational `MO` meter (`Meter.elapsed`), never a quota colour;
/// a balance draws its recorded trend (`balanceSeriesID`). Every figure comes
/// from that credit's existing presentation (`APICreditEntryPresentation`,
/// `OpenAIUsageCreditPresentation`, `MonthlyPromoCreditPresentation`,
/// `MonthlyCreditBarPresentation`, `GeminiAPICreditPresentation`,
/// `MetricRowPresentation.ResetCredits`), so units, money formatting and what a
/// meter measures stay as those rules define them. A model-scoped ticket
/// (Fable) is drawn beside its model's line in Subscriptions, and here only
/// when that line is not drawn (a spent or blocked plan hides it).
struct WalletPresentation: Equatable, Sendable {

    enum Tone: Equatable, Sendable { case normal, negative, exhausted, unknown }

    enum Meter: Equatable, Sendable {
        /// A credit's used share as a window: drawn like a provider bar. The
        /// tick appears only when the metrics carry a period (reset and
        /// length); a credit that publishes only its expiry has none.
        case credit(DualBarMetrics)
        /// Time through a month or billing period, not spend. `resetsAt` and
        /// `windowLength` are the cycle the share was measured in, so the bar
        /// can place its even-use mark (`DualBarMetrics.evenPace` needs both).
        case elapsed(fraction: Double, countdown: String?,
                     resetsAt: Date?, windowLength: TimeInterval?, caption: String? = nil)
    }

    struct Row: Equatable, Sendable, Identifiable {
        let id: String
        let vendor: VendorIdentifier
        /// "API Credit", "Claude Console · Primary", "OpenRouter".
        var title: String
        /// "configured" for a figure the user typed; "last reading" when the
        /// vendor's newest poll failed. Drawn as a small tag, not a subtitle.
        var tag: String? = nil
        var statusNote: String? = nil
        var detail: String? = nil
        /// The figure on the right: "$100.00/mo", "60,085 credits", "107d remaining".
        let figure: String?
        /// What the figure is (owner, 25 Nov 2026): "left", "grant", "credit",
        /// "cap". Drawn as a small caption under the amount; a bare amount made
        /// a remaining count, a monthly grant and a spend cap look alike.
        var figureRole: String? = nil
        var tone: Tone = .normal
        var symbol: String? = nil
        var meter: Meter? = nil
        /// The balance's recorded series (`BalanceSeries.id`), for its trend.
        var balanceSeriesID: String? = nil
        let spoken: String
        /// The snapshot this line came from: selecting the line opens its
        /// inspector, as the Subscriptions rows do.
        var snapshotID: String = ""
        /// Used to tell otherwise identical short titles beside the same icon apart.
        var compactTitleAccount: String? = nil
    }

    let rows: [Row]

    init(snapshots: [QuotaSnapshot], now: Date, googleAccount: GoogleDeveloperGrant.Account? = nil,
         googleGrant: GoogleDeveloperGrant? = nil, googleFailure: GoogleDeveloperGrant.Failure? = nil,
         googleIsReading: Bool = false, console: ClaudeConsoleCredit? = nil,
         consoleOrganization: ClaudeConsoleOrganization? = nil,
         consoleFailure: ClaudeConsoleFailure? = nil, claudeWeb: ClaudeWebStatus = .notTracked) {
        var rows: [Row] = []
        var geminiCreditAccounts: Set<String> = []
        // Set once the Console balance has been drawn as the figure of Claude's
        // monthly API credit line, so it is not drawn again as its own line.
        var consoleBalanceMerged = false
        for snapshot in snapshots where snapshot.category != .developerLimits {
            // Every line this snapshot adds opens this snapshot's inspector.
            let firstRow = rows.count
            defer { for i in firstRow..<rows.count { rows[i].snapshotID = snapshot.id } }
            let p = MetricRowPresentation(snapshot: snapshot, now: now)
            let provider = Self.providerName(snapshot.vendorId)
            let staleTag: String? = snapshot.staleReading != nil ? "last reading" : nil
            // A named account (multi-account Claude or Antigravity) is named
            // in the title; a vendor's single account needs no name.
            let account = snapshot.claudeAccount?.name ?? snapshot.antigravityAccount?.name
            func titled(_ title: String) -> String { account.map { "\(title) · \($0)" } ?? title }

            if ProviderGridPresentation.isDirectBalance(snapshot) {
                // A balance vendor's whole reading is its balance. One never
                // configured has nothing to show.
                guard snapshot.status.unavailableReason != .notConfigured else { continue }
                if snapshot.apiCredits.isEmpty {
                    let unread = snapshot.status.confidence == .unavailable
                    rows.append(Row(
                        id: snapshot.id + "#balance", vendor: snapshot.vendorId, title: titled(provider),
                        tag: staleTag,
                        // The next step, under the name, for a balance that could
                        // not be read or whose newest poll failed. The headline
                        // alone ("No quota reading", "Rate limited") hid it in a
                        // tooltip: a firewall block and a retry window are
                        // exactly what the owner needs to see on the row.
                        detail: unread ? snapshot.status.unavailableReason?.remedy
                                       : snapshot.staleReading?.reason.remedy,
                        // An overdrawn balance prints its signed figure alone:
                        // "-$0.01 left" would claim money remains.
                        figure: unread ? (snapshot.status.unavailableReason?.headline ?? "No reading") : p.valueLabel,
                        figureRole: unread ? nil
                            : Self.role(for: snapshot.metric, label: p.valueLabel, basis: snapshot.currencyBasis),
                        tone: unread ? .unknown : Self.balanceTone(snapshot.metric, basis: snapshot.currencyBasis),
                        balanceSeriesID: BalanceSeries.of(snapshot)?.id,
                        spoken: p.accessibilityLabel))
                } else {
                    rows += snapshot.apiCredits.map {
                        Self.entryRow($0, title: titled, tag: staleTag, namesAccount: account != nil)
                    }
                }
                continue
            }

            rows += snapshot.apiCredits.filter { !$0.extendsSubscription }
                .map { Self.entryRow($0, title: titled, tag: staleTag, namesAccount: account != nil) }
            // The ChatGPT credit count that extends the plan: "bonus".
            if let usage = p.openAIUsageCredit,
               let entry = snapshot.apiCredits.first(where: { $0.id == "openai.api-credits" }) {
                let usageSpoken = staleTag != nil && !usage.spoken.localizedCaseInsensitiveContains("stale")
                    ? "\(usage.spoken), stale, the last poll failed"
                    : usage.spoken
                rows.append(Row(
                    id: snapshot.id + "#bonus", vendor: snapshot.vendorId, title: "Bonus Credit",
                    tag: staleTag,
                    figure: APICreditEntryPresentation(entry: entry).figure,
                    figureRole: "left",
                    tone: usage.fraction >= QuotaSnapshot.exhaustionThreshold ? .exhausted : .normal,
                    // A bar to the expiry; the even-use tick only when the
                    // grant date was confirmed too (`OpenAICreditGrant.periodLength`).
                    meter: usage.barMetrics.map { .credit($0) },
                    spoken: "\(titled(provider)), \(usageSpoken)"))
            }
            for (index, e) in p.subscriptionCredits.enumerated() {
                let isBonus = snapshot.vendorId == .openai
                    && snapshot.apiCredits.contains { $0.id == "openai.api-credits" && $0.extendsSubscription }
                rows.append(Row(
                    id: "\(snapshot.id)#sub\(index)", vendor: snapshot.vendorId,
                    title: isBonus ? "Bonus Credit" : titled(Self.prefixed(e.title, with: provider)),
                    tag: staleTag, figure: e.figure,
                    // A published zero is an empty balance whichever row draws it.
                    tone: Self.balanceTone(e.metric, basis: nil),
                    spoken: e.spoken(stale: staleTag != nil)))
            }
            if let promo = p.monthlyPromo {
                let isOpenAI = snapshot.vendorId == .openai
                let remaining = snapshot.openAIMonthlyCredit.map {
                    "\(MoneyText.format($0.remainingUSD, code: "USD")) left"
                }
                rows.append(Row(
                    id: snapshot.id + "#promo", vendor: snapshot.vendorId,
                    // ChatGPT's grant is "API Credit", as Claude's and Gemini's
                    // lines are: the provider icon says whose it is (owner,
                    // 7 Dec 2026). Claude's promo keeps its own name.
                    title: isOpenAI ? "API Credit"
                        : titled("\(provider) \(promo.title.lowercased().hasPrefix("api") ? "API" : promo.title.lowercased())"),
                    // The promo's own freshness: OpenAI's grant has its own
                    // billing read, so a quota outage does not stale it and a
                    // failed billing read does even when quota is fresh.
                    tag: promo.isStale ? "last reading" : nil,
                    // The grant's size under the name, as Claude's line does.
                    detail: isOpenAI ? snapshot.openAIMonthlyCredit.map {
                        Self.grantAmountText($0.grantUSD, code: "USD")
                    } : nil,
                    figure: remaining ?? promo.amountText,
                    figureRole: remaining != nil ? "left" : promo.amountText.map { _ in "grant" },
                    tone: promo.isExhausted ? .exhausted : .normal,
                    // The promo's own bar metrics: its period, so its tick.
                    meter: promo.fraction == nil ? nil : .credit(promo.barMetrics),
                    // The drawn title no longer names ChatGPT, so the spoken
                    // label does.
                    spoken: isOpenAI ? "\(titled(provider)) \(promo.spoken)" : promo.spoken,
                    compactTitleAccount: isOpenAI ? account : nil))
            } else if let status = snapshot.openAIMonthlyCreditStatus {
                // Every listed grant used up is a measured zero (owner, 7 Dec 2026), so
                // it is drawn as one: "$0.00 left" in the error red, without a bar or a
                // chosen grant. Any other status is a state of the connection, not a
                // figure.
                let spent = status == .grantsSpent
                rows.append(Row(
                    id: snapshot.id + "#promo", vendor: snapshot.vendorId,
                    title: "API Credit",
                    figure: spent ? "\(MoneyText.format(0, code: "USD")) left" : status.label,
                    figureRole: spent ? "left" : nil,
                    tone: spent ? .exhausted : .unknown,
                    spoken: "\(titled(provider)) API credit, \(status.label). \(status.detail)",
                    compactTitleAccount: account))
            }
            // The session must still vouch for the account and organisation
            // the credit came from. A confirmed sign-out draws the signed-out
            // line below instead, and a copy cached before a sign-out or an
            // account change no longer matches and is not drawn.
            if Self.claudeWebVouches(claudeWeb, for: snapshot.monthlyAPICredit), let credit = p.monthlyCredit {
                let meter: Meter? = credit.fraction.map {
                    .elapsed(fraction: $0, countdown: credit.countdown,
                             resetsAt: credit.periodEnd, windowLength: credit.periodLength,
                             caption: credit.percentText.map { "\($0) elapsed" })
                }
                if let console, !consoleBalanceMerged {
                    // One line for Claude's API credit (owner, 10 Dec 2026): the
                    // pinned Console organisation's balance is the figure, and the
                    // monthly entitlement it is read beside stays under the name
                    // and on the elapsed-time meter. The two readings are not
                    // proven to describe one organisation (the entitlement is
                    // keyed by claude.ai's organisation, the balance by a Console
                    // organisation the owner pinned), so this is the owner's
                    // choice, not a join.
                    consoleBalanceMerged = true
                    // The Console's current subscription grant is the same
                    // allowance (owner, 14 Dec 2026): its measured spend meter
                    // and even-use tick replace the calendar meter, and it no
                    // longer gets a line of its own.
                    let grant = console.subscriptionGrant(at: now)
                    let grantMeter = grant.map { Self.subscriptionGrantMeter($0, credit: console, now: now) }
                    let balance = console.money(console.balance)
                    let name = console.organization.name.map { " · \($0)" } ?? ""
                    let consoleStale = consoleFailure.map {
                        ". Last Console reading \(console.measuredAt.formatted()). \($0.headline). \($0.remedy)"
                    } ?? ""
                    rows.append(Row(
                        id: snapshot.id + "#console", vendor: snapshot.vendorId,
                        title: credit.title,
                        // Two reads feed this line; either one failing makes it a
                        // carried-over reading.
                        tag: credit.isStale || consoleFailure != nil ? "last reading" : nil,
                        // A measured meter is dimmed by a Console failure, as the
                        // standalone grant's is (`isCarriedOver` needs both).
                        statusNote: grantMeter != nil && consoleFailure != nil ? "Last reading" : nil,
                        detail: grantMeter?.detail ?? credit.grantText,
                        figure: balance,
                        figureRole: "balance",
                        // The figure is the balance, so only the balance sets its
                        // colour: a spent grant is the striped meter's to say, and
                        // a funded balance must not read as exhausted.
                        tone: console.balance < 0 ? .negative
                            : (console.balance == 0 ? .exhausted : .normal),
                        meter: grantMeter.map { .credit($0.meter) } ?? meter,
                        spoken: "\(titled(provider)) API credit. Claude Console total API credit balance\(name), "
                            + "\(balance). "
                            // With a measured grant the calendar meter is not drawn,
                            // so its elapsed share and next-credit date are not said.
                            + (grantMeter.map {
                                "Subscription grant \(GlancePresentation.usedPercentSpoken($0.used)) used, \($0.spoken). "
                                    + (credit.isStale ? "Monthly credit reading is stale." : "")
                            } ?? credit.spokenAlongsideBalance)
                            + consoleStale,
                        compactTitleAccount: account))
                } else {
                    rows.append(Row(
                        id: snapshot.id + "#console", vendor: snapshot.vendorId,
                        title: credit.title,
                        // The grant has its own billing read and freshness.
                        tag: credit.isStale ? "last reading" : nil,
                        figure: "\(credit.amountText) grant",
                        figureRole: "grant",
                        meter: meter,
                        spoken: "\(titled(provider)), \(credit.spoken)", compactTitleAccount: account))
                }
            }
            // Tickets ride the quota poll, so a failed poll carries them over:
            // their presence, count and expiry are the earlier poll's, and
            // they wear its LAST READING tag like the rest of that read.
            let staleSuffix = staleTag != nil ? ", last reading, the last poll failed" : ""
            for (label, credits) in Self.planTicketGroups(p, snapshot: snapshot, now: now) {
                let scope = label.hasSuffix(" reset") ? String(label.dropLast(" reset".count)) : label
                let isFable = snapshot.vendorId == .claude && scope.lowercased() == "fable"
                let name = scope == "plan" ? "\(provider) reset" : "\(provider) \(scope)"
                let title = isFable ? "Fable reset" : titled(name)
                let identity = isFable ? "\(titled(provider)), " : ""
                for index in 0..<credits.tickets {
                    rows.append(Row(
                        id: "\(snapshot.id)#ticket-\(label)-\(index)", vendor: snapshot.vendorId,
                        title: title,
                        tag: staleTag,
                        figure: credits.expiryPhrase(at: index, now: credits.now),
                        symbol: "ticket.fill",
                        spoken: identity + (index == 0 ? credits.spoken : credits.expirySpoken(at: index)) + staleSuffix,
                        compactTitleAccount: isFable ? account : nil))
                }
                if credits.overflow > 0 {
                    rows.append(Row(id: "\(snapshot.id)#ticket-\(label)-more", vendor: snapshot.vendorId,
                                    title: title, tag: staleTag,
                                    figure: "+\(credits.overflow) more", symbol: "ticket.fill",
                                    spoken: identity + "\(credits.overflow) more" + staleSuffix,
                                    compactTitleAccount: isFable ? account : nil))
                }
            }

            // Each Google account's AI Studio key bills to its own Cloud
            // Billing account, so each has its own line (owner, 24 Nov 2026),
            // named for the account: one line per account however many of its
            // routes carry the credit. No CONFIGURED tag (owner, 26 Nov 2026):
            // the row is only ever drawn for a figure the user typed, so the
            // tag distinguished it from nothing, and the tooltip still says so.
            let geminiKey = snapshot.antigravityAccount?.id ?? "gemini"
            if !geminiCreditAccounts.contains(geminiKey), let credit = p.geminiAPICredit {
                geminiCreditAccounts.insert(geminiKey)
                let b = credit.budget
                rows.append(Row(
                    id: "gemini-api-key:\(geminiKey)", vendor: .gemini,
                    title: "API Credit",
                    figure: "\(b.amountText) cap",
                    figureRole: "cap",
                    tone: b.isExhausted ? .exhausted : .normal,
                    meter: b.isExhausted
                        ? .credit(DualBarMetrics(primaryFraction: 1, label: "MO",
                                                 resetsAt: b.periodEnd, windowLength: b.periodLength))
                        : .elapsed(fraction: b.fraction, countdown: b.countdown,
                                    resetsAt: b.periodEnd, windowLength: b.periodLength),
                    spoken: "\(titled("Gemini")), \(credit.spoken)", compactTitleAccount: account))
            }
        }
        if let googleAccount {
            rows.append(Self.googleRow(account: googleAccount, grant: googleGrant, failure: googleFailure,
                                       isReading: googleIsReading, now: now))
        }
        if claudeWeb == .signedOut {
            let remedy = "Sign in to claude.ai again in Settings → Claude monthly API credit."
            rows.append(Row(id: "claude.monthly-credit.signed-out", vendor: .claude, title: "API Credit",
                            detail: remedy, figure: "Signed out", tone: .unknown,
                            spoken: "Claude API credit: signed out of claude.ai. \(remedy)"))
        }
        if let console {
            var lines = Self.consoleRows(console, failure: consoleFailure, now: now)
            if consoleBalanceMerged {
                lines.removeAll { $0.id == "claude.console.balance" || $0.id == "claude.console.subscription-grant" }
            }
            rows += lines
        } else if let consoleOrganization, let consoleFailure {
            let title = Self.consoleBalanceTitle(consoleOrganization)
            let message = "\(consoleFailure.headline). \(consoleFailure.remedy)"
            rows.append(Row(id: "claude.console.balance", vendor: .claude, title: title, detail: message,
                            figure: nil, spoken: "\(title). \(message)"))
        }
        self.rows = rows.map { row in
            guard let account = row.compactTitleAccount,
                  rows.contains(where: { $0.vendor == row.vendor && $0.title == row.title
                      && $0.compactTitleAccount != account }) else { return row }
            var named = row
            named.title += " · \(account)"
            return named
        }
    }

    private static func googleRow(account: GoogleDeveloperGrant.Account, grant: GoogleDeveloperGrant?,
                                  failure: GoogleDeveloperGrant.Failure?, isReading: Bool, now: Date) -> Row {
        // The drawn title is short so it stays on one line beside its meter (owner,
        // 7 Dec 2026); the Gemini icon says Google, and the spoken label keeps the
        // programme's full name.
        let title = "Dev Program"
        let fullName = "Google Developer Program"
        let identity = "\(account.email), billing account \(account.billingID)"
        let id = "google-developer-grant"
        if let grant, grant.account == account, grant.expiresAt > now,
           failure == nil || failure?.keepsLastReading == true {
            let expiry = "Expires \(grant.expiresAt.formatted(date: .abbreviated, time: .omitted))"
            let remaining = MoneyText.format(grant.remaining, code: grant.currency)
            let total = MoneyText.format(grant.total, code: grant.currency)
            let currencySuffix = " \(grant.currency)"
            let figure: String
            if remaining.hasSuffix(currencySuffix) {
                let left = wholeMoneyText(remaining.dropLast(currencySuffix.count))
                let granted = wholeMoneyText(total.dropLast(currencySuffix.count))
                figure = "\(left)/\(granted)\(currencySuffix)"
            } else {
                figure = "\(remaining) / \(total)"
            }
            let used = NSDecimalNumber(decimal: (grant.total - grant.remaining) / grant.total).doubleValue
            let bar = DualBarMetrics(primaryFraction: used, label: "MO", resetsAt: grant.expiresAt)
            let stale = failure.map { ", last reading. \($0.message)" } ?? ""
            return Row(id: id, vendor: .gemini, title: title, tag: failure == nil ? nil : "last reading",
                       statusNote: failure == nil ? nil : "Last reading",
                       figure: figure, figureRole: "left of grant",
                       tone: used >= QuotaSnapshot.exhaustionThreshold ? .exhausted : .normal,
                       meter: .credit(bar),
                       spoken: "\(fullName), \(identity), \(remaining) left of \(total) (\(grant.currency)), \(expiry)\(stale)")
        }
        let expired = grant.map { $0.account == account && $0.expiresAt <= now } ?? false
        let unavailable = expired && (failure == nil || failure?.keepsLastReading == true) ? .expired : failure
        let status = unavailable?.message ?? (isReading ? "Reading grant…" : "Awaiting grant read")
        let label: String
        switch unavailable {
        case .signIn: label = "Sign in"
        case .wrongAccount: label = "Account changed"
        case .noGrant: label = "No grant"
        case .unapplied: label = "Unapplied"
        case .expired: label = "Expired"
        case .rateLimited: label = "Rate limited"
        case .offline, .timedOut, .unavailable, .invalid: label = "Read failed"
        case nil: label = isReading ? "Reading…" : "Awaiting read"
        }
        let note: String? = switch unavailable {
        case .signIn, .wrongAccount: "Reconnect in Settings → Gemini"
        default: nil
        }
        return Row(id: id, vendor: .gemini, title: title, statusNote: note, figure: label, tone: .unknown,
                   spoken: "\(fullName), \(identity), \(status)")
    }

    /// A grant's subtext (owner, 14 Dec 2026): "US$100", the dollar named so it
    /// cannot be read as A$, whole when there are no cents. Other currencies
    /// keep `MoneyText`'s own form.
    /// `format` lets a caller that knows the vendor's own scale (the Console's
    /// `exponent`) keep every published digit: $200.0001 is never shown as US$200.
    static func grantAmountText(_ amount: Decimal, code: String,
                                format: ((Decimal) -> String)? = nil) -> String {
        let text = format?(amount) ?? MoneyText.format(amount, code: code)
        guard code.uppercased() == "USD" else { return text }
        return "US" + wholeMoneyText(text[...])
    }

    private static func wholeMoneyText(_ amount: Substring) -> Substring {
        guard let decimal = amount.firstIndex(of: "."),
              amount[amount.index(after: decimal)...].allSatisfy({ $0 == "0" }) else { return amount }
        return amount[..<decimal]
    }

    /// Whether the claude.ai session vouches for this credit: always when no
    /// session is tracked, never while signed out, and otherwise only when the
    /// credit carries exactly the identities the session vouches for now.
    static func claudeWebVouches(_ status: ClaudeWebStatus, for credit: ClaudeMonthlyCredit?) -> Bool {
        switch status {
        case .notTracked: return true
        case .signedOut: return false
        case .signedIn(let identities, let acceptedAfter):
            guard let identities, let credit, let carried = credit.webIdentities else { return false }
            return carried == identities && credit.observation > acceptedAfter
        }
    }

    private static func consoleBalanceTitle(_ organization: ClaudeConsoleOrganization) -> String {
        organization.name.map { "Claude Console total balance · \($0)" } ?? "Claude Console total balance"
    }

    /// The measured spend meter for a Console subscription grant: used share,
    /// with the even-use tick only when the grant date was saved too.
    private static func subscriptionGrantMeter(
        _ grant: ClaudeConsoleCredit.Grant, credit: ClaudeConsoleCredit, now: Date
    ) -> (meter: DualBarMetrics, used: Double, detail: String, spoken: String) {
        let used = NSDecimalNumber(decimal: (grant.original - grant.remaining) / grant.original).doubleValue
        let length = grant.grantedAt.flatMap { start -> TimeInterval? in
            guard start <= now, start < grant.expiresAt else { return nil }
            return grant.expiresAt.timeIntervalSince(start)
        }
        let pace = length.flatMap { DualBarMetrics.proRataPace(resetsAt: grant.expiresAt, windowLength: $0, now: now) }
        let meter = DualBarMetrics(primaryFraction: used, expectedPaceFraction: pace, label: "MO",
                                   resetsAt: grant.expiresAt, windowLength: length)
        // The drawn detail carries no expiry (owner, 14 Dec 2026): the meter's
        // countdown already says it. The spoken label keeps the date, in local time.
        let detail = grantAmountText(grant.original, code: credit.currency) { credit.money($0) }
        let spoken = "granted \(credit.money(grant.original)), expires \(grant.expiresAt.formatted(date: .abbreviated, time: .omitted))"
        return (meter, used, detail, spoken)
    }

    private static func consoleRows(_ credit: ClaudeConsoleCredit, failure: ClaudeConsoleFailure?, now: Date) -> [Row] {
        let name = credit.organization.name.map { " · \($0)" } ?? ""
        let tag: String? = failure == nil ? nil : "last reading"
        let stale = failure.map { ". Last reading \(credit.measuredAt.formatted()). \($0.headline). \($0.remedy)" } ?? ""
        let balance = credit.money(credit.balance)
        var rows = [Row(id: "claude.console.balance", vendor: .claude, title: Self.consoleBalanceTitle(credit.organization),
                        tag: tag, figure: balance,
                        tone: credit.balance < 0 ? .negative : (credit.balance == 0 ? .exhausted : .normal),
                        spoken: "Claude Console total API credit balance\(name), \(balance)\(stale)")]
        if let grant = credit.subscriptionGrant(at: now) {
            let remaining = credit.money(grant.remaining)
            let (meter, used, detail, grantSpoken) = subscriptionGrantMeter(grant, credit: credit, now: now)
            rows.append(Row(id: "claude.console.subscription-grant", vendor: .claude,
                            title: "Claude Console subscription API grant", tag: tag,
                            statusNote: failure == nil ? nil : "Last reading", detail: detail,
                            figure: "\(remaining) left", figureRole: "left",
                            tone: used >= QuotaSnapshot.exhaustionThreshold ? .exhausted : .normal,
                            meter: .credit(meter),
                            spoken: "Claude Console subscription API grant\(name), \(GlancePresentation.usedPercentSpoken(used)) used, \(remaining) left, \(grantSpoken)\(stale)"))
        }
        return rows
    }

    /// The name a credit row leads with. ChatGPT, not Codex: the credits
    /// belong to the ChatGPT account.
    static func providerName(_ vendor: VendorIdentifier) -> String {
        switch vendor {
        case .openai: "ChatGPT"
        case .claude: "Claude"
        default: vendor.displayName
        }
    }

    /// `namesAccount`: `title` already names the snapshot's account, so the
    /// entry's own title must not name it too. A named Claude account's
    /// entries carry `accountName`, and taking both printed
    /// "Claude · Primary Extra usage · Primary".
    static func entryRow(_ entry: APICreditEntry, title: (String) -> String, tag: String?,
                         namesAccount: Bool) -> Row {
        let e = APICreditEntryPresentation(entry: entry)
        var name = e.title
        if namesAccount, entry.accountName != nil {
            var unnamed = entry
            unnamed.accountName = nil
            name = APICreditEntryPresentation(entry: unnamed).title
        }
        return Row(id: entry.vendorId.rawValue + "#" + entry.id, vendor: entry.vendorId,
                   title: title(prefixed(name, with: providerName(entry.vendorId))), tag: tag,
                   figure: e.figure, figureRole: role(for: entry.metric, label: e.figure),
                   tone: balanceTone(entry.metric, basis: entry.currencyBasis),
                   balanceSeriesID: BalanceSeries.of(entry)?.id,
                   spoken: e.spoken(stale: tag == "last reading"))
    }

    /// "Extra usage" → "Claude extra usage"; a title that already names its
    /// provider is left alone.
    static func prefixed(_ title: String, with provider: String) -> String {
        let lower = title.lowercased()
        if lower.hasPrefix(provider.lowercased()) || lower.hasPrefix("openai") { return title }
        return "\(provider) \(lower)"
    }

    /// Plan-wide tickets, plus any model ticket with no model line to sit
    /// beside (it is still drawn, never dropped). A model's tickets with a
    /// line (Fable) sit beside that line in the Providers row they reset.
    static func planTicketGroups(_ p: MetricRowPresentation, snapshot: QuotaSnapshot,
                                 now: Date) -> [(String, MetricRowPresentation.ResetCredits)] {
        if !p.resetCreditGroups.isEmpty {
            let plan = p.resetCreditGroups.filter(\.scope.isPlan).map { ("plan reset", $0.credits) }
            // A model's tickets sit beside that model's line in Subscriptions,
            // which is drawn only while the pool is usable. A spent or blocked
            // plan hides the line, so its tickets come here instead of
            // vanishing from both sections.
            let modelLinesShown = GlancePresentation.pool(for: snapshot, now: now, ambiguous: false)?.state == .usable
            let unmatched = p.unmatchedResetCredits(
                scopedLabels: modelLinesShown ? snapshot.scopedBars.map(\.label) : [])
                .map { ("\($0.scope.displayName) reset", $0.credits) }
            return plan + unmatched
        }
        return p.resetCredits.map { [("reset", $0)] } ?? []
    }

    /// "left" only for a figure that is a remaining balance and does not
    /// already say what it is. A lifetime-spend fallback prints "$12.00
    /// spent" and a capped key "$3.00 left of $10.00"; adding "left" under
    /// those turned past spend into usable money. An overdrawn balance gets
    /// none either.
    static func role(for metric: MetricType, label: String?, basis: CurrencyBasis? = nil) -> String? {
        guard let label, !label.isEmpty, basis != .lifetimeSpend, !isNegative(metric) else { return nil }
        let words = label.lowercased()
        if words.contains("spent") || words.contains("left") || words.contains("remaining") { return nil }
        switch metric {
        case .currency, .credits: return "left"
        default: return nil
        }
    }

    static func isNegative(_ metric: MetricType) -> Bool {
        if case .currency(let balance, _, _, _) = metric { return balance < 0 }
        return false
    }

    /// An overdrawn balance and an empty one are both drawn in the error red (owner,
    /// 7 Dec 2026: a zero balance reads as spent). Only a figure that is a balance
    /// can be empty: a lifetime-spend total of zero means nothing was spent, and a
    /// credit count the vendor did not publish (`nil`) is not a zero.
    static func balanceTone(_ metric: MetricType, basis: CurrencyBasis?) -> Tone {
        if isNegative(metric) { return .negative }
        switch metric {
        case .currency(let balance, _, _, _) where basis != .lifetimeSpend && balance == 0:
            return .exhausted
        case .credits(let remaining?, _) where remaining == 0:
            return .exhausted
        default:
            return .normal
        }
    }
}
