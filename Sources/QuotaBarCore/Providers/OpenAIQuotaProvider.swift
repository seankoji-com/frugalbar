import Foundation

/// ChatGPT subscription usage from the authenticated Codex session.
///
/// The endpoint reports the subscription's real rolling windows. It does not
/// expose an API-spend balance, so this provider never invents one.
public final class OpenAIQuotaProvider: QuotaProvider, Sendable {
    public let vendorId: VendorIdentifier = .openai
    public var displayName: String { vendorId.displayName }
    public let category: MetricCategory = .aiSubscriptions

    private let accessToken: String?
    private let accountID: String?
    private let cliProxyConfig: CLIProxyConfig?
    private let accountPreferences: @Sendable (String) -> OpenAIAccountPreferences?
    /// The independently read API-organization monthly credit. It comes from
    /// the signed-in Platform billing page, not the ChatGPT usage payload, so
    /// a usage failure must not erase it and it never enters quota maths.
    private let monthlyCredit: @Sendable (Date, Date?) async -> OpenAIMonthlyCreditRead
    /// The ChatGPT subscription's published cycle end, used to identify the
    /// unlabelled API-credits grant. Nil when disabled or unavailable.
    private let subscriptionPeriodEnd: @Sendable (Date) async -> Date?
    /// The details endpoint for banked resets. The usage payload only carries
    /// their count; this one carries each credit's expiry.
    static let resetCreditsURL = "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits"
    /// Resolves the *direct* Codex session token (~/.codex/auth.json), as
    /// opposed to whatever the proxy holds.
    private let directCredential: @Sendable () async -> String?

    public init(
        accessToken: String? = nil,
        accountID: String? = nil,
        cliProxyConfig: CLIProxyConfig? = nil,
        // Injectable so a test can drive the proxy-failure fall-through below
        // without depending on whether this Mac happens to be signed in to
        // Codex. Nil means the production path.
        directCredential: (@Sendable () async -> String?)? = nil,
        accountPreferences: @escaping @Sendable (String) -> OpenAIAccountPreferences? = {
            OpenAIAccountPreferences.load(accountKey: $0)
        },
        monthlyCredit: (@Sendable (Date, Date?) async -> OpenAIMonthlyCreditRead)? = nil,
        subscriptionPeriodEnd: (@Sendable (Date) async -> Date?)? = nil
    ) {
        let direct = directCredential
            ?? { await CredentialStore.apiKeyAsync(for: .openai) }
        self.accessToken = accessToken
        self.accountID = accountID
        self.cliProxyConfig = cliProxyConfig
        self.accountPreferences = accountPreferences
        self.directCredential = direct
        self.monthlyCredit = monthlyCredit ?? { now, periodEnd in
            guard !TestHost.isActive else {
                return OpenAIMonthlyCreditRead(credit: nil, didRead: false)
            }
            return await OpenAIMonthlyCreditSession.shared.read(
                now: now, expectedPeriodEnd: periodEnd)
        }
        self.subscriptionPeriodEnd = subscriptionPeriodEnd ?? { _ in
            guard !TestHost.isActive else { return nil }
            let enabled = await MainActor.run { OpenAIMonthlyCreditSession.shared.isEnabled }
            guard enabled,
                  let token = await direct().flatMap({ $0.isEmpty ? nil : $0 }) else { return nil }
            let localID = await CredentialStore.openAIAccountIDAsync()
            guard !AccountVisibility.hidden().contains(CodexSource.identity(accountID ?? localID, fallback: "local")) else { return nil }
            return await Self.fetchSubscriptionPeriodEnd(
                token: token, accountID: accountID ?? localID)
        }
    }

    public struct Response: Decodable, Sendable, Equatable {
        public struct RateLimit: Decodable, Sendable, Equatable {
            public struct Window: Decodable, Sendable, Equatable {
                public let used_percent: Double?
                public let reset_at: TimeInterval?
                public let limit_window_seconds: Double?

                public init(used_percent: Double? = nil, reset_at: TimeInterval? = nil, limit_window_seconds: Double? = nil) {
                    self.used_percent = used_percent
                    self.reset_at = reset_at
                    self.limit_window_seconds = limit_window_seconds
                }
            }
            public let primary_window: Window?
            public let secondary_window: Window?

            public init(primary_window: Window? = nil, secondary_window: Window? = nil) {
                self.primary_window = primary_window
                self.secondary_window = secondary_window
            }
        }
        /// Codex's credit balance block. Every field optional and decoded
        /// leniently: anything unrecognised is nil.
        ///
        /// `balance` is a string of **API credits**, which is the unit OpenAI's
        /// own console displays it in ("62,500 credits remaining · Current
        /// balance") — not dollars, and not cents. It is therefore surfaced as
        /// a credit count (`apiCredits(from:)`) and never as money.
        public struct Credits: Decodable, Sendable, Equatable {
            public let has_credits: Bool?
            public let unlimited: Bool?
            public let balance: String?

            public init(has_credits: Bool? = nil, unlimited: Bool? = nil, balance: String? = nil) {
                self.has_credits = has_credits
                self.unlimited = unlimited
                self.balance = balance
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: LenientKey.self)
                has_credits = c.lenientBool("has_credits")
                unlimited = c.lenientBool("unlimited")
                balance = c.lenientString("balance")
            }
        }

        /// Banked "reset my limits" credits the user can redeem in Codex.
        ///
        /// `available_count` is the banked total; `applicable_available_count`
        /// is how many can be redeemed against the current window state (a
        /// live account showed 2 banked, 0 redeemable).
        public struct ResetCredits: Decodable, Sendable, Equatable {
            public let available_count: Int?
            public let applicable_available_count: Int?

            public init(available_count: Int? = nil, applicable_available_count: Int? = nil) {
                self.available_count = available_count
                self.applicable_available_count = applicable_available_count
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: LenientKey.self)
                available_count = c.lenientInt("available_count")
                applicable_available_count = c.lenientInt("applicable_available_count")
            }
        }

        public let plan_type: String?
        public let rate_limit: RateLimit?
        public let credits: Credits?
        public let rate_limit_reset_credits: ResetCredits?

        public init(
            plan_type: String? = nil,
            rate_limit: RateLimit? = nil,
            credits: Credits? = nil,
            rate_limit_reset_credits: ResetCredits? = nil
        ) {
            self.plan_type = plan_type
            self.rate_limit = rate_limit
            self.credits = credits
            self.rate_limit_reset_credits = rate_limit_reset_credits
        }

        private enum CodingKeys: String, CodingKey {
            case plan_type, rate_limit, credits, rate_limit_reset_credits
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            plan_type = try c.decodeIfPresent(String.self, forKey: .plan_type)
            rate_limit = try c.decodeIfPresent(RateLimit.self, forKey: .rate_limit)
            // The credit blocks are enrichment. A shape we did not anticipate
            // must cost only the enrichment (nil), never the usage windows —
            // a decode failure here would otherwise turn a perfectly good
            // reading into `.badResponse`.
            credits = (try? c.decodeIfPresent(Credits.self, forKey: .credits)) ?? nil
            rate_limit_reset_credits = (try? c.decodeIfPresent(
                ResetCredits.self, forKey: .rate_limit_reset_credits)) ?? nil
        }
    }

    /// The `/rate-limit-reset-credits` response. Only the fields the row uses
    /// are decoded; a reshaped response costs the expiry, never the quota.
    struct ResetCreditDetails: Decodable, Sendable, Equatable {
        struct Credit: Decodable, Sendable, Equatable {
            let id: String?
            let status: String?
            let expiresAt: String?

            private enum CodingKeys: String, CodingKey {
                case id, status
                case expiresAt = "expires_at"
            }
        }

        let credits: [Credit]

        private enum CodingKeys: String, CodingKey {
            case credits
        }
    }

    /// The ChatGPT subscription's cycle-end fields. Only the two dates the
    /// billing grant must match are decoded.
    struct SubscriptionCheck: Decodable, Sendable, Equatable {
        struct Entry: Decodable, Sendable, Equatable {
            struct Entitlement: Decodable, Sendable, Equatable {
                let renews_at: String?
                let expires_at: String?
            }
            let entitlement: Entitlement?
        }
        let accounts: [String: Entry]
    }

    /// Reads the cycle end from the same ChatGPT account the Codex session
    /// uses. A failure is nil: the monthly session then requires the vendor's
    /// label rather than guessing which grant is the benefit.
    static func fetchSubscriptionPeriodEnd(
        token: String, accountID: String?
    ) async -> Date? {
        var headers = ["Accept": "application/json"]
        let account: String?
        if let accountID {
            account = accountID
        } else {
            account = await CredentialStore.openAIAccountIDAsync()
        }
        if let account { headers["chatgpt-account-id"] = account }
        guard let result = try? await QuotaHTTP.get(
            url: "https://chatgpt.com/backend-api/accounts/check/v4-2023-04-27",
            headers: headers, auth: .bearer(token)),
            (200...299).contains(result.1.statusCode),
            let check = try? JSONDecoder().decode(SubscriptionCheck.self, from: result.0)
        else { return nil }
        let entry = account.flatMap { check.accounts[$0] } ?? check.accounts["default"]
        let text = entry?.entitlement?.renews_at ?? entry?.entitlement?.expires_at
        guard let text else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    public func fetchSnapshot() async throws -> QuotaSnapshot {
        try await fetchSnapshot(now: Date())
    }

    func fetchSnapshot(now: Date) async throws -> QuotaSnapshot {
        // The Platform billing read is independent of the ChatGPT usage read:
        // a slow web process must not add its whole wait to the quota request,
        // and a quota transport failure must not erase a fresh grant.
        async let usage = fetchUsageSnapshot(now: now)
        async let period = subscriptionPeriodEnd(now)
        // The billing session identifies the unlabelled API-credits grant by
        // its expiry at the subscription's cycle end. The usage read continues
        // concurrently while that date and the page are read.
        let expectedPeriodEnd = await period
        let reading = await monthlyCredit(now, expectedPeriodEnd)
        var snapshot: QuotaSnapshot
        do {
            snapshot = try await usage
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Map the transport failure through the shared closed mapping so
            // the engine still gets the right reason, then attach the
            // independently completed billing read below. A thrown error must
            // not discard a fresh grant.
            snapshot = unavailable(unavailableReason(for: error))
        }
        if reading.didRead {
            snapshot.openAIMonthlyCredit = reading.credit
            snapshot.openAIMonthlyCreditReadAt = now
        }
        snapshot.openAIMonthlyCreditStatus = reading.status
        return snapshot
    }

    private func fetchUsageSnapshot(now: Date) async throws -> QuotaSnapshot {
        if let injectedToken = accessToken, !injectedToken.isEmpty {
            return try await fetchSnapshotDirect(token: injectedToken, localID: await CredentialStore.openAIAccountIDAsync(), now: now)
        }
        if accessToken != nil {
            return unavailable(.notConfigured)
        }

        let proxyConfig = cliProxyConfig ?? (TestHost.isActive ? nil : CLIProxyClient.discoverConfig())
        let localID = await CredentialStore.openAIAccountIDAsync()
        let localToken = await directCredential().flatMap { $0.isEmpty ? nil : $0 }
        if !TestHost.isActive {
            CodexSource.saveLocal(localID, available: localToken != nil || localID != nil)
            if proxyConfig == nil { CodexSource.saveProxy([]) }
        }
        // See `ClaudeQuotaProvider.fetchSnapshot(now:)` for why a proxy failure
        // is not this provider's answer: the local Codex session is a separate
        // credential, and a 429 on the proxy's account token must not hide a
        // reading the local one can supply.
        var proxyFailure: UnavailableReason?
        if let proxyConfig {
            do {
                return try await fetchSnapshotViaProxy(config: proxyConfig, localID: localID, localToken: localToken, now: now)
            } catch let error as ProviderError {
                proxyFailure = error.reason
            } catch {
                // Transport or connection failure: fall through to the direct
                // token with nothing to report yet.
            }
        }

        guard let token = localToken else {
            return unavailable(proxyFailure ?? .notConfigured)
        }
        let source = CodexSource.identity(accountID ?? localID, fallback: "local")
        guard !AccountVisibility.hidden().contains(source) else {
            if let proxyFailure, proxyFailure != .notConfigured { return unavailable(proxyFailure) }
            return unavailable(CodexSource.allHidden)
        }
        // An excluded route never attempted a read and has no failure to report.
        if proxyFailure == CodexSource.allHidden { proxyFailure = nil }
        let direct: QuotaSnapshot
        do {
            direct = try await fetchSnapshotDirect(token: token, localID: localID, now: now)
        } catch let error as ProviderError {
            return unavailable(proxyFailure ?? error.reason)
        }
        guard direct.status.confidence == .measured else {
            return unavailable(proxyFailure ?? direct.status.unavailableReason ?? .badResponse)
        }
        return direct
    }

    private func fetchSnapshotViaProxy(config: CLIProxyConfig, localID: String?, localToken: String?, now: Date) async throws -> QuotaSnapshot {
        let (response, account) = try await CLIProxyClient.fetchCodexUsage(config: config, now: now)
        let host = config.url.host ?? "proxy"
        let accountPlan = account.idToken?.chatgptPlanType ?? account.idToken?.planType
        var snapshot = makeSnapshot(
            response: response,
            accountPlan: accountPlan,
            accountID: account.idToken?.chatgptAccountId,
            cliSource: "CLI Proxy (\(host))",
            now: now
        )
        snapshot.codexSourceID = CodexSource.proxy(account)?.id
        // The proxy's usage call carries only the count. The credit expiries
        // come from a second endpoint; read it with this Mac's own token when
        // one exists, because the management API does not expose that path.
        if (snapshot.resetCreditsAvailable ?? 0) > 0,
           account.idToken?.chatgptAccountId != nil || !AccountVisibility.hidden().contains(CodexSource.identity(localID, fallback: "local")),
           let direct = localToken {
            snapshot.resetCreditExpiries = await fetchResetCreditExpiries(
                token: direct, accountID: account.idToken?.chatgptAccountId)
        }
        return snapshot
    }

    private func fetchSnapshotDirect(token: String, localID: String?, now: Date) async throws -> QuotaSnapshot {
        let accountID = self.accountID ?? localID
        var headers: [String: String] = [:]
        if let accountID { headers["chatgpt-account-id"] = accountID }

        let (data, http) = try await QuotaHTTP.get(
            url: "https://chatgpt.com/backend-api/wham/usage",
            headers: headers,
            auth: .bearer(token)
        )
        if let reason = QuotaHTTP.failureReason(
            for: http.statusCode,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After")) {
            return unavailable(reason)
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            return unavailable(.badResponse)
        }
        let expiries = (response.rate_limit_reset_credits?.available_count ?? 0) > 0
            ? await fetchResetCreditExpiries(token: token, accountID: accountID)
            : []
        return makeSnapshot(
            response: response,
            accountPlan: nil,
            accountID: accountID,
            resetCreditExpiries: expiries,
            cliSource: "Codex ChatGPT login",
            now: now
        )
    }

    /// The usage payload carries only the *count* of banked reset credits;
    /// their expiries live on a separate endpoint. Read it only when the count
    /// says there is something to describe, and treat any failure as "no
    /// expiry published" rather than costing the quota reading.
    private func fetchResetCreditExpiries(
        token: String, accountID: String?
    ) async -> [Date?] {
        var headers = ["Accept": "application/json"]
        if let accountID { headers["chatgpt-account-id"] = accountID }
        guard let result = try? await QuotaHTTP.get(
            url: Self.resetCreditsURL, headers: headers, auth: .bearer(token)),
            (200...299).contains(result.1.statusCode),
            let details = try? JSONDecoder().decode(ResetCreditDetails.self, from: result.0)
        else { return [] }
        return details.credits
            .filter { ($0.status ?? "available") == "available" }
            .map { $0.expiresAt.flatMap(CLIProxyClient.parseResetDate) }
    }

    func makeSnapshot(
        response: Response,
        accountPlan: String?,
        accountID: String? = nil,
        resetCreditExpiries: [Date?] = [],
        cliSource: String,
        now: Date = Date()
    ) -> QuotaSnapshot {
        // Both windows are real subscription limits: `primary_window` is the
        // 5-hour session window and `secondary_window` the weekly one. Showing
        // only the first — under a label that named neither — is how a weekly
        // quota came to be drawn as "PLAN" with the 5-hour window missing.
        let windows = [response.rate_limit?.primary_window, response.rate_limit?.secondary_window]
            .compactMap { $0 }
            .compactMap { Self.reading($0, now: now) }
        guard let worst = windows.map(\.used).max() else { return unavailable(.badResponse) }

        // Badge and urgency both come from the fullest window, so the menu bar
        // and the row can never disagree about which limit is binding.
        let urgency: Urgency = worst > 0.90 ? .critical : worst > 0.70 ? .warning : .none
        // An unread plan is nil, not the vendor's name wearing a tier's
        // clothes. `shortPlanName` renders nil as nothing at all.
        let accountKey = OpenAIAccountPreferences.accountKey(for: accountID)
        let preferences = accountKey.flatMap(accountPreferences)
        let plan = (preferences ?? OpenAIAccountPreferences()).planName(reported: response.plan_type ?? accountPlan)

        // The vendor's own count, or nil when the payload carried none —
        // never 0 standing in for "not reported".
        let resetCredits = response.rate_limit_reset_credits?.available_count
        let applicableCredits = response.rate_limit_reset_credits?.applicable_available_count

        var snapshot = QuotaSnapshot(
            id: vendorId.rawValue, vendorId: vendorId, displayName: displayName,
            category: category, metric: .subscription(tierName: plan ?? displayName, renewalDate: nil),
            status: .measured(urgency), resetsAt: windows.first?.reset, lastUpdated: now,
            auxiliaryInfo: Self.auxiliaryInfo(resetCredits: resetCredits, applicable: applicableCredits),
            row1: windows[safe: 0].map { Self.row($0, now: now) },
            row2: windows[safe: 1].map { Self.row($0, now: now) },
            badgeText: "\(Int(((1 - worst) * 100).rounded()))% left", planName: plan,
            cliSource: cliSource
        )
        snapshot.resetCreditsAvailable = resetCredits
        snapshot.resetCreditsApplicable = applicableCredits
        snapshot.resetCreditExpiries = resetCreditExpiries
        snapshot.openAIAccountKey = accountKey
        snapshot.codexSourceID = CodexSource.identity(accountID, fallback: "local")
        snapshot.apiCredits = Self.apiCredits(from: response.credits, grant: preferences?.creditGrant)
        return snapshot
    }

    /// The usage credit balance carried by the subscription, or none at all.
    ///
    /// `credits.balance` arrives as a **count of credits**, which is the unit
    /// OpenAI's own console prints it in ("62,500 credits remaining · Current
    /// balance"). The comment on `Response.Credits` used to refuse to show it
    /// at all because the unit was unverified; the unit is now known from the
    /// vendor's own display, so it is shown in that unit and only that unit —
    /// never reformatted as money, never divided by 100, never put in a
    /// dollar-denominated `CurrencyBasis`.
    ///
    /// Three ways this yields no entry, each an absence rather than a figure:
    /// the payload carried no `credits` block, it said `has_credits: false`
    /// (the account holds none), or the balance was missing/unparseable. A
    /// wrong number is worse than no number: `0` is never substituted.
    /// `unlimited: true` is the vendor saying the account is not metered by
    /// this figure, so it is *said*, not counted — a count there would have to
    /// be invented.
    static func apiCredits(from credits: Response.Credits?, grant: OpenAICreditGrant? = nil) -> [APICreditEntry] {
        guard let credits else { return [] }
        if credits.unlimited == true {
            return [APICreditEntry(
                id: "openai.api-credits",
                vendorId: .openai,
                label: "Usage credits",
                metric: .credits(remaining: nil, unitName: "credits"),
                source: "Codex usage payload · credits.unlimited"
            )]
        }
        // An explicit "no credits" is the vendor stating the account is empty
        // of them; it is not a figure either, so nothing is drawn.
        guard credits.has_credits != false else { return [] }
        guard let count = creditCount(credits.balance) else { return [] }
        return [APICreditEntry(
            id: "openai.api-credits",
            vendorId: .openai,
            label: "Usage credits",
            metric: .credits(remaining: count, unitName: "credits"),
            source: "Codex usage payload · credits.balance",
            creditGrant: grant
        )]
    }

    /// A nonnegative published decimal, never rounded to a whole credit.
    /// Compare the canonical text too: Decimal's parser can accept a prefix
    /// or round an amount beyond its precision, neither of which is a reading.
    static func creditCount(_ raw: String?) -> Decimal? {
        guard let raw else { return nil }
        let text = raw.trimmed
        guard text.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN, value >= 0 else { return nil }
        // The grammar requires a whole-number component, including for fractions.
        let parts = text.split(separator: ".")
        let whole = parts[0].drop(while: { $0 == "0" })
        let fraction = parts.count == 2 ? String(parts[1].reversed().drop(while: { $0 == "0" }).reversed()) : ""
        let canonical = (whole.isEmpty ? "0" : String(whole)) + (fraction.isEmpty ? "" : "." + fraction)
        return NSDecimalNumber(decimal: value).stringValue == canonical ? value : nil
    }

    /// The row's note. Mentions banked reset credits only when OpenAI
    /// reported at least one: "0 banked" is noise on every account that never
    /// had any, and an absent count says nothing at all. The redeemable count
    /// is added only when positive, for the same reason.
    static func auxiliaryInfo(resetCredits: Int?, applicable: Int? = nil) -> String {
        let base = "Live ChatGPT subscription quota"
        guard let count = resetCredits, count > 0 else { return base }
        var text = "\(base) · \(count) reset credit\(count == 1 ? "" : "s") banked"
        if let applicable, applicable > 0 {
            text += " · \(applicable) redeemable now"
        }
        return text
    }

    private struct Reading {
        let used: Double
        let reset: Date?
        let label: String
        /// Pro-rata share of the window elapsed, or nil when OpenAI published
        /// no window length to measure it against.
        let pace: Double?
        let windowSeconds: Double?
    }

    private static func reading(_ window: Response.RateLimit.Window, now: Date = Date()) -> Reading? {
        guard let percent = window.used_percent, (0...100).contains(percent) else { return nil }
        let reset = window.reset_at.map { Date(timeIntervalSince1970: $0) }
        return Reading(
            used: percent / 100,
            reset: reset,
            label: label(forWindowSeconds: window.limit_window_seconds),
            pace: window.limit_window_seconds.flatMap {
                DualBarMetrics.proRataPace(resetsAt: reset, windowLength: $0, now: now)
            },
            windowSeconds: window.limit_window_seconds
        )
    }

    /// Names a window from the length the vendor reports rather than from its
    /// position in the payload. A hardcoded label cannot survive OpenAI adding,
    /// reordering, or resizing a window — and a mislabelled window is a wrong
    /// number in the only place that explains what the bar means.
    static func label(forWindowSeconds seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "PLAN" }
        let hours = seconds / 3600
        if hours < 1 { return "\(Int((seconds / 60).rounded()))M" }
        if hours < 24 { return "\(Int(hours.rounded()))H" }
        let days = hours / 24
        if days < 7 { return "\(Int(days.rounded()))D" }
        if days < 28 { return "WK" }
        return "MO"
    }

    private static func row(_ reading: Reading, now: Date = Date()) -> DualBarMetrics {
        DualBarMetrics(
            primaryFraction: reading.used, expectedPaceFraction: reading.pace,
            label: reading.label,
            usedText: "\(Int((reading.used * 100).rounded()))% used",
            resetText: reading.reset.map { resetText($0, now: now) },
            resetsAt: reading.reset, windowLength: reading.windowSeconds
        )
    }

    private static func resetText(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "Resets \(formatter.localizedString(for: date, relativeTo: now))"
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Any-string coding key, for payload blocks decoded field by field.
struct LenientKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Field readers that accept the shapes a vendor plausibly sends for one
/// value — a number as a JSON number or as a string, a flag as a bool or as
/// "true"/"1" — and yield nil for anything else. Never a default: an
/// unrecognised value is "not reported", not zero or false.
extension KeyedDecodingContainer where Key == LenientKey {
    func lenientInt(_ name: String) -> Int? {
        let key = LenientKey(stringValue: name)
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key),
           value.isFinite, value.rounded() == value, abs(value) < Double(Int32.max) {
            return Int(value)
        }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return Int(text.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// A finite number from a JSON number or a numeric string. Never a default:
    /// a value of an unrecognised type is "not reported", not 0.
    func lenientDouble(_ name: String) -> Double? {
        let key = LenientKey(stringValue: name)
        if let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite {
            return value
        }
        if let text = try? decodeIfPresent(String.self, forKey: key),
           let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite {
            return value
        }
        return nil
    }

    func lenientBool(_ name: String) -> Bool? {
        let key = LenientKey(stringValue: name)
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value == 1 ? true : value == 0 ? false : nil
        }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            switch text.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    func lenientString(_ name: String) -> String? {
        let key = LenientKey(stringValue: name)
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Decimal.self, forKey: key) { return "\(value)" }
        return nil
    }

    /// A money amount, from a JSON number or a numeric string. Anything else
    /// — including a non-finite value — is "not reported", never 0.
    func lenientDecimal(_ name: String) -> Decimal? {
        let key = LenientKey(stringValue: name)
        if let value = try? decodeIfPresent(Decimal.self, forKey: key) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX"))
        }
        return nil
    }
}
