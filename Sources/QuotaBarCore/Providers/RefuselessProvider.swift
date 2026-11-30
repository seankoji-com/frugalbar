import Foundation

/// Refuseless prepaid credit provider — `GET https://api.refuseless.com/v1/credits`.
///
/// Contract, from the vendor's own reference (docs.refuseless.com/api/credits):
///  - Authenticated with `Authorization: Bearer abl_…`. The call is free and
///    places no hold; it is limited to 60 reads a minute per key.
///  - `balance` is the paid credit on the account, in USD (`unit` is always
///    `"usd"`, up to six decimal places). Promo credit and plan allowances are
///    not counted, so a request can still succeed at a zero balance.
///  - `available` is `balance` minus in-flight holds, **capped by the key's
///    own budget**. It describes what one key can start, not what the account
///    holds, so it is not this row's figure: drawing it under an account-credit
///    label would put a key cap in the wrong place — the OpenRouter mistake
///    this codebase already corrected.
///
/// Like DeepSeek's, this is a balance and never a gauge: there is no cap and no
/// window, so `limit` stays nil and nothing is drawn against a denominator.
public final class RefuselessProvider: QuotaProvider, Sendable {

    public let vendorId: VendorIdentifier = .refuseless
    public var displayName: String { vendorId.displayName }
    public let category: MetricCategory = .apiSpendAndCredits

    private let apiKey: String?

    public init(apiKey: String? = nil) {
        self.apiKey = apiKey
    }

    public func fetchSnapshot() async throws -> QuotaSnapshot {
        guard let key = await credential(injected: apiKey, for: .refuseless) else {
            return unavailable(.notConfigured)
        }

        let (data, http) = try await QuotaHTTP.get(
            url: "https://api.refuseless.com/v1/credits",
            headers: ["Accept": "application/json"],
            auth: .bearer(key)
        )

        if let reason = Self.failureReason(
            status: http.statusCode,
            body: data,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After")
        ) {
            return unavailable(reason)
        }

        guard let decoded = Self.parse(data) else {
            return unavailable(.badResponse)
        }
        return Self.snapshot(from: decoded, provider: self)
    }

    // MARK: - Failure mapping

    /// The vendor's standard error body: `{"error": {"code": …, "message": …}}`.
    /// Only the code is read, and only against the fixed lists below — a vendor
    /// string never reaches a snapshot.
    struct ErrorResponse: Decodable, Sendable {
        struct Detail: Decodable, Sendable { let code: String? }
        let error: Detail
    }

    /// The 401 codes the vendor documents (docs.refuseless.com/authentication):
    /// each one says the key itself is unusable.
    static let credentialCodes: Set<String> = [
        "missing_api_key", "invalid_key_format", "invalid_key", "key_revoked", "key_expired",
    ]

    /// The 403 codes the vendor documents: the key is fine, the *account*
    /// cannot be used. Fixing the key does not help, so these are not a
    /// credential verdict.
    static let accountCodes: [String: String] = [
        "email_unverified": "Verify your email in the Refuseless console",
        "account_deleted": "This Refuseless account was deleted",
        "member_inactive": "Your Refuseless workspace membership is inactive",
    ]

    /// What the row says when a gateway or firewall answered instead of the
    /// API. A bare `curl` and FrugalBar's own request were both answered with
    /// Cloudflare's "Attention Required" page on 30 Nov 2026; reporting that as
    /// "credential rejected" sent the owner to check a key that was fine.
    static let webPageRemedy = "Refuseless did not answer in its API's format — its firewall may be blocking this app"

    /// Maps a response to a failure, or nil when it is a 2xx to decode.
    ///
    /// A 401 or 403 is a verdict on the key or account only when the body is
    /// the vendor's own JSON error **and names one of its documented codes**.
    /// A page that is not that error, an HTML block page above all, came from
    /// something in front of the API and says nothing about the credential. An
    /// error in the vendor's shape with an unknown code, or none, is not a
    /// verdict either: calling it one would tell the owner to retype a key that
    /// may be fine, and `credentialRejected` skips the poll floor, so it would
    /// repeat every cycle. That is an unexpected response.
    static func failureReason(status: Int, body: Data, retryAfter: String?, now: Date = Date()) -> UnavailableReason? {
        if (200...299).contains(status) { return nil }
        if status == 429 {
            // Throttled on a metadata read: an absent reading, not a quota.
            return .rateLimited(retryAfter: QuotaHTTP.retryAfterDate(secondsHeader: retryAfter, now: now))
        }
        if status == 401 || status == 403 {
            guard let error = try? JSONDecoder().decode(ErrorResponse.self, from: body) else {
                return .unsupported(webPageRemedy)
            }
            // The documented pairing, status and code together: a 401 code says
            // the key is unusable, a 403 code says the account is. A code under
            // the other status is not documented, so it is not a verdict either
            // (`403 invalid_key` would otherwise tell the owner to retype a key
            // the vendor accepted).
            if let code = error.error.code {
                if status == 401, credentialCodes.contains(code) { return .credentialRejected }
                if status == 403, let remedy = accountCodes[code] { return .unsupported(remedy) }
            }
            return .badResponse
        }
        return QuotaHTTP.failureReason(for: status, retryAfter: retryAfter, now: now)
    }

    // MARK: - Response shape

    /// A decimal the vendor sends as a JSON number (`69.999906`), decoded as
    /// `Decimal`, never `Double`: six decimal places round-trip as themselves.
    ///
    /// A quoted string is **not** accepted. The documented type is a number,
    /// and `Decimal(string:)` reads a numeric prefix: `"1,234.50"` would have
    /// been saved as `1` and drawn as a fresh $1.00 balance. A body that stops
    /// matching the contract is a bad response, not a guess at its meaning.
    struct DecimalValue: Decodable, Sendable {
        let decimalValue: Decimal?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Decimal.self), number.isFinite {
                decimalValue = number
            } else {
                decimalValue = nil
            }
        }
    }

    struct CreditsResponse: Decodable, Sendable {
        let object: String?
        let balance: DecimalValue?
        let unit: String?
    }

    static func parse(_ data: Data) -> CreditsResponse? {
        try? JSONDecoder().decode(CreditsResponse.self, from: data)
    }

    /// Builds the snapshot from a decoded body. Split from the network call so
    /// every branch is tested without one, with an explicit `now`.
    static func snapshot(
        from response: CreditsResponse,
        provider: RefuselessProvider,
        now: Date = Date()
    ) -> QuotaSnapshot {
        // Each of these is required, none assumed: the endpoint is only trusted
        // when it says it is the credits object, and a unit other than USD is
        // never converted or guessed — it is not a reading.
        guard response.object == "credits",
              response.unit?.trimmed.lowercased() == "usd",
              let balance = response.balance?.decimalValue,
              balance >= 0
        else {
            return provider.unavailable(.badResponse)
        }

        return QuotaSnapshot(
            id: provider.vendorId.rawValue,
            vendorId: provider.vendorId,
            displayName: provider.displayName,
            category: provider.category,
            // The balance is this row's one figure: `spent` stays nil so no
            // second figure prints under a label it does not carry.
            metric: .currency(balance: balance, limit: nil, spent: nil, currencyCode: "USD"),
            status: .measured(lowBalanceUrgency(balance)),
            resetsAt: nil,
            lastUpdated: now,
            auxiliaryInfo: "Account credit balance · paid credit only, promo and plan allowance not counted",
            row1: nil,
            row2: nil,
            badgeText: "\(MoneyText.format(balance, code: "USD")) credit",
            planName: nil,
            cliSource: "REFUSELESS_API_KEY / auth.json",
            currencyBasis: .accountCredit
        )
    }

    /// Low-balance floors in dollars: a UI band, not a measured allowance — the
    /// vendor publishes no cap to measure against. Same bands as DeepSeek's USD
    /// row and OpenRouter's credit row.
    static func lowBalanceUrgency(_ balance: Decimal) -> Urgency {
        balance < 1 ? .critical : balance < 5 ? .warning : .none
    }
}
