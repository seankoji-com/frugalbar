import Foundation

public struct ClaudeConsoleOrganization: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String?

    public var displayName: String { name ?? "Unnamed organization" }
}

public struct ClaudeConsoleCredit: Equatable, Sendable {
    public struct Grant: Equatable, Sendable {
        public let remaining: Decimal
        public let original: Decimal
        public let grantedAt: Date?
        public let expiresAt: Date
    }

    public let organization: ClaudeConsoleOrganization
    public let balance: Decimal
    public let currency: String
    public let exponent: Int
    public let measuredAt: Date
    fileprivate let grants: [Grant]

    public func subscriptionGrant(at now: Date) -> Grant? {
        let current = grants.filter { $0.expiresAt > now && ($0.grantedAt.map { $0 <= now } ?? true) }
        return current.first { $0.remaining > 0 } ?? current.first
    }

    public func money(_ amount: Decimal) -> String {
        MoneyText.format(amount, code: currency, fractionDigits: exponent)
    }
}

public enum ClaudeConsoleFailure: Error, Equatable, Sendable {
    case signInRequired, noAPIOrganization, organizationMissing, billingDenied
    case offline, timedOut, rateLimited(Date), serverUnavailable(retryAfter: Date?), unexpectedResponse

    public var headline: String {
        switch self {
        case .signInRequired: "Console sign-in required"
        case .noAPIOrganization: "No Console API organization"
        case .organizationMissing: "Selected organization is unavailable"
        case .billingDenied: "Console billing access denied"
        case .offline: "Could not reach Claude Console"
        case .timedOut: "Claude Console timed out"
        case .rateLimited: "Claude Console rate limited"
        case .serverUnavailable: "Claude Console is temporarily unavailable"
        case .unexpectedResponse: "Unexpected Claude Console response"
        }
    }

    public var remedy: String {
        switch self {
        case .signInRequired: "Open Console sign-in and sign in again."
        case .noAPIOrganization: "Sign in to an account with a Claude Console API organization."
        case .organizationMissing: "Sign in to the linked organization or explicitly connect another one."
        case .billingDenied: "Ask the organization owner for billing access, then refresh."
        case .offline: "Check your connection and try again."
        case .timedOut, .serverUnavailable(nil): "Try refreshing later."
        case .rateLimited(let until), .serverUnavailable(.some(let until)):
            "Refresh available after \(until.formatted(date: .abbreviated, time: .shortened))."
        case .unexpectedResponse: "Try again. If it persists, check the balance in Claude Console."
        }
    }

    var preservesReading: Bool {
        switch self {
        case .offline, .timedOut, .rateLimited, .serverUnavailable: true
        default: false
        }
    }

    var requiresUserAction: Bool {
        switch self {
        case .signInRequired, .noAPIOrganization, .organizationMissing, .billingDenied: true
        default: false
        }
    }

    var retryAfter: Date? {
        switch self {
        case .rateLimited(let retryAfter), .serverUnavailable(.some(let retryAfter)): retryAfter
        default: nil
        }
    }
}

// Independent implementation of the Console contract observed by CodexBar at
// a26ca57b518667a659d69524c473af2735069612 (docs/claudeplatform.md and claudeplatform.ts).
enum ClaudeConsoleAPI {
    struct Response {
        let wire: OpenDesignResult
        var page: UUID? = nil
    }

    enum Resource: Equatable {
        case organizations
        case credits(UUID)

        var path: String {
            switch self {
            case .organizations: "/api/organizations"
            case .credits(let id): "/api/organizations/\(id.uuidString.lowercased())/prepaid/credits"
            }
        }

        func data(from response: OpenDesignResult, now: Date) throws(ClaudeConsoleFailure) -> Data {
            switch response {
            case .failure(.timedOut): throw .timedOut
            case .failure(.offline): throw .offline
            case .failure(.credentialRejected): throw .signInRequired
            case .failure: throw .unexpectedResponse
            case .response(200, let data, _): return data
            case .response(401, _, _): throw .signInRequired
            case .response(403, _, _): throw self == .organizations ? .signInRequired : .billingDenied
            case .response(404, _, _) where self != .organizations: throw .organizationMissing
            case .response(429, _, let value):
                throw .rateLimited(ClaudeConsoleAPI.retryAfter(value, now: now) ?? now.addingTimeInterval(120))
            case .response(500...599, _, let value):
                throw .serverUnavailable(retryAfter: ClaudeConsoleAPI.retryAfter(value, now: now))
            case .response: throw .unexpectedResponse
            }
        }
    }

    private struct DirectoryEntry: Decodable {
        let capabilities: [String]?
        let uuid: UUID?
        let name: String?

        enum CodingKeys: String, CodingKey { case capabilities, uuid, name }

        init(from decoder: Decoder) throws {
            let entry = try decoder.container(keyedBy: CodingKeys.self)
            capabilities = try? entry.decode([String].self, forKey: .capabilities)
            uuid = try? entry.decode(UUID.self, forKey: .uuid)
            name = (try? entry.decode(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func organizations(from data: Data) throws(ClaudeConsoleFailure) -> [ClaudeConsoleOrganization] {
        guard let entries = try? JSONDecoder().decode([DirectoryEntry].self, from: data) else {
            throw .unexpectedResponse
        }
        var ids = Set<UUID>()
        var organizations: [ClaudeConsoleOrganization] = []
        for entry in entries where entry.capabilities?.contains("api") == true {
            guard let id = entry.uuid, ids.insert(id).inserted else { throw .unexpectedResponse }
            organizations.append(ClaudeConsoleOrganization(id: id, name: entry.name.flatMap { $0.isEmpty ? nil : $0 }))
        }
        guard !organizations.isEmpty else { throw .noAPIOrganization }
        return organizations
    }

    private struct Credits: Decodable {
        struct Scale: Decodable {
            struct Units: Decodable { let exponent: Decimal? }
            let credits: Units?
        }

        struct Tranche: Decodable {
            let program_id: String?
            let remaining_amount_minor_units: Decimal?
            let granted_amount_minor_units: Decimal?
            let granted_at: String?
            let expires_at: String?
            let currency: String?

            enum CodingKeys: String, CodingKey {
                case program_id, remaining_amount_minor_units, granted_amount_minor_units, granted_at, expires_at, currency
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                program_id = try c.decodeIfPresent(String.self, forKey: .program_id)
                remaining_amount_minor_units = try c.decodeIfPresent(Decimal.self, forKey: .remaining_amount_minor_units)
                granted_amount_minor_units = try c.decodeIfPresent(Decimal.self, forKey: .granted_amount_minor_units)
                granted_at = try? c.decodeIfPresent(String.self, forKey: .granted_at)
                expires_at = try c.decodeIfPresent(String.self, forKey: .expires_at)
                currency = try c.decodeIfPresent(String.self, forKey: .currency)
            }
        }

        let amount: Decimal
        let currency: String?
        let balance: Scale?
        let organization_uuid: UUID?
        let promo_tranches: [Tranche]?
        let tranches: [Tranche]?
    }

    static func credit(from data: Data, organization: ClaudeConsoleOrganization, now: Date)
        throws(ClaudeConsoleFailure) -> ClaudeConsoleCredit {
        guard let wire = try? JSONDecoder().decode(Credits.self, from: data), let balance = whole(wire.amount) else {
            throw .unexpectedResponse
        }
        if let returnedID = wire.organization_uuid, returnedID != organization.id { throw .organizationMissing }
        // CodexBar documented the Console defaults for absent currency and scale.
        let code = wire.currency ?? "USD"
        guard code.utf8.count == 3, code.utf8.allSatisfy({ (65...90).contains($0) }),
              let exponent = whole(wire.balance?.credits?.exponent ?? 2), (0...4).contains(exponent) else {
            throw .unexpectedResponse
        }
        let divisor = [1, 10, 100, 1_000, 10_000][Int(exponent)]
        let grants = ((wire.promo_tranches ?? []) + (wire.tranches ?? [])).compactMap { tranche -> ClaudeConsoleCredit.Grant? in
            guard tranche.program_id == "subscription_api_credit", (tranche.currency ?? code) == code,
                  let original = tranche.granted_amount_minor_units.flatMap(whole),
                  let remaining = tranche.remaining_amount_minor_units.flatMap(whole),
                  original > 0, remaining >= 0, original >= remaining,
                  let timestamp = tranche.expires_at, let expiry = date(timestamp), expiry > now else { return nil }
            return .init(remaining: Decimal(remaining) / Decimal(divisor),
                         original: Decimal(original) / Decimal(divisor),
                         grantedAt: tranche.granted_at.flatMap(date), expiresAt: expiry)
        }.sorted { $0.expiresAt < $1.expiresAt }
        return ClaudeConsoleCredit(organization: organization, balance: Decimal(balance) / Decimal(divisor),
                                   currency: code, exponent: Int(exponent), measuredAt: now, grants: grants)
    }

    private static func whole(_ amount: Decimal) -> Int64? {
        let limit = Decimal(9_007_199_254_740_991 as Int64)
        guard !amount.isNaN, amount >= -limit, amount <= limit else { return nil }
        let number = NSDecimalNumber(decimal: amount).int64Value
        return Decimal(number) == amount ? number : nil
    }

    private static func date(_ value: String) -> Date? {
        // The ISO parser accepts trailing text and normalizes invalid calendar days.
        guard value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])/#) != nil else {
            return nil
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.calendar = Calendar(identifier: .gregorian)
        day.timeZone = TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        guard day.date(from: String(value.prefix(10))) != nil else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private static func retryAfter(_ header: String?, now: Date) -> Date? {
        let value = header?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let delay = QuotaHTTP.retryAfterDate(secondsHeader: value, now: now) { return delay }
        if let value {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            if let date = formatter.date(from: value), date > now {
                return min(date, now.addingTimeInterval(QuotaHTTP.maximumRetryAfter))
            }
        }
        return nil
    }
}
