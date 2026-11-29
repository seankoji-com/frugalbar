import CoreFoundation
import Foundation

/// The current monthly grant shown on Google's Benefits page.
public struct GoogleDeveloperGrant: Equatable, Sendable {
    public struct Account: Codable, Equatable, Sendable {
        public let email: String
        public let billingID: String
    }

    public let account: Account
    public let currency: String
    public let total: Decimal
    public let remaining: Decimal
    public let expiresAt: Date

    public enum Failure: Error, Equatable, Sendable {
        case signIn, wrongAccount, noGrant, unapplied, expired, invalid, offline, timedOut
        case rateLimited(until: Date)
        case unavailable(until: Date)

        public var message: String {
            switch self {
            case .signIn: "Sign in on the Benefits page."
            case .wrongAccount: "The Google sign-in or billing account changed. Verify the account to reconnect."
            case .noGrant: "Google reported no current grant."
            case .unapplied: "Apply the grant to a billing account on the Benefits page."
            case .expired: "Google reported an expired grant."
            case .invalid: "Google returned an unexpected response."
            case .offline: "Could not reach Google Benefits."
            case .timedOut: "The Google Benefits read timed out."
            case .rateLimited(let until): "Google is rate limiting requests. Try again after \(until.formatted())."
            case .unavailable(let until): "Google Benefits is unavailable. Try again after \(until.formatted())."
            }
        }

        var retryAt: Date? {
            switch self {
            case .rateLimited(let until), .unavailable(let until): until
            default: nil
            }
        }

        public var keepsLastReading: Bool {
            switch self {
            case .offline, .timedOut, .rateLimited, .unavailable: true
            default: false
            }
        }

        static func http(_ status: Int, retryAfter: String?, now: Date) -> Self? {
            switch status {
            case 200: nil
            case 300..<400, 401, 403: .signIn
            case 429:
                .rateLimited(until: retryDate(retryAfter, now: now) ?? now.addingTimeInterval(120))
            case 503: retryDate(retryAfter, now: now).map { .unavailable(until: $0) } ?? .offline
            case 500..<600: .offline
            default: .invalid
            }
        }

        private static func retryDate(_ header: String?, now: Date) -> Date? {
            if let date = QuotaHTTP.retryAfterDate(secondsHeader: header, now: now) { return date }
            guard let header else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            guard let date = formatter.date(from: header), date > now else { return nil }
            return min(date, now.addingTimeInterval(QuotaHTTP.maximumRetryAfter))
        }
    }

    // Wire layout documented by CodexBar PR 5035. A batchexecute response
    // has an XSSI preamble, followed by length lines and JSON envelope lines.
    static func decode(_ response: String, email: String, expected: Account?, now: Date) throws(Failure) -> Self {
        guard !email.isEmpty, expected.map({ $0.email == email }) ?? true else { throw .wrongAccount }
        guard response.utf8.count <= 1_000_000 else { throw .invalid }
        let lines = response.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == ")]}'" else { throw .invalid }
        var result: String?
        var expectsChunk = false
        for line in lines.dropFirst().map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !line.isEmpty {
            if !expectsChunk {
                guard line.utf8.allSatisfy({ (48...57).contains($0) }) else { throw .invalid }
                expectsChunk = true
                continue
            }
            // Google and test clients count framing newlines differently.
            // Parse each complete JSON line and require one matching result.
            guard let chunk = jsonArray(line) else { throw .invalid }
            expectsChunk = false
            for case let entry as [Any] in chunk
            where entry.first as? String == "wrb.fr" && entry.dropFirst().first as? String == "Ro0AYc" {
                guard result == nil, entry.count > 2, let payload = entry[2] as? String else { throw .invalid }
                result = payload
            }
        }
        guard !expectsChunk, let result, let payload = jsonArray(result) else { throw .invalid }
        guard let list = payload.first, !(list is NSNull) else { throw .noGrant }
        guard let benefits = list as? [[Any]] else { throw .invalid }
        let grants = benefits.filter { $0.first.flatMap(integer) == 19 }
        guard !grants.isEmpty else { throw .noGrant }
        guard grants.count == 1 else { throw .invalid }
        guard let rawOffer = grants[0].dropFirst(9).first, !(rawOffer is NSNull) else { throw .unapplied }
        guard let offer = rawOffer as? [Any] else { throw .invalid }
        guard offer.count > 6, !(offer[6] is NSNull) else { throw .unapplied }
        guard let billing = offer[6] as? [Any], billing.count >= 3,
              let billingPath = billing[2] as? String,
              let total = money(billing[0]), let remaining = money(billing[1]),
              total.currency == remaining.currency, total.amount > 0,
              remaining.amount <= total.amount else { throw .invalid }
        let prefix = "billingAccounts/"
        let billingID = billingPath.hasPrefix(prefix) ? String(billingPath.dropFirst(prefix.count)) : billingPath
        guard billingID.range(of: #"^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$"#, options: .regularExpression) != nil else {
            throw .invalid
        }
        let account = Account(email: email, billingID: billingID)
        guard expected.map({ $0 == account }) ?? true else { throw .wrongAccount }
        guard let expiry = offer[1] as? [Any], let seconds = expiry.first.flatMap(integer),
              (1...253_402_300_799).contains(seconds) else { throw .invalid }
        let nanos = expiry.count > 1 ? integer(expiry[1]) : 0
        guard let nanos, (0..<1_000_000_000).contains(nanos) else { throw .invalid }
        let expiresAt = Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1_000_000_000)
        guard expiresAt > now else { throw .expired }
        // The vendor's signed Money can describe an overdrawn grant. There
        // are no credits left to use in that case.
        return Self(account: account, currency: total.currency, total: total.amount,
                    remaining: max(remaining.amount, 0), expiresAt: expiresAt)
    }

    private static func jsonArray(_ text: String) -> [Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any]
    }

    private static func integer(_ field: Any) -> Int64? {
        guard let number = field as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int64(exactly: number.doubleValue),
              (-9_007_199_254_740_991...9_007_199_254_740_991).contains(value) else { return nil }
        return value
    }

    private static func money(_ field: Any) -> (currency: String, amount: Decimal)? {
        guard let fields = field as? [Any], let code = fields.first as? String,
              code.utf8.count == 3, code.utf8.allSatisfy({ (65...90).contains($0) }),
              let units = moneyPart(fields, 1), let nanos = moneyPart(fields, 2),
              (-999_999_999...999_999_999).contains(nanos),
              units == 0 || nanos == 0 || (units > 0) == (nanos > 0) else { return nil }
        return (code, Decimal(units) + Decimal(nanos) / 1_000_000_000)
    }

    private static func moneyPart(_ fields: [Any], _ index: Int) -> Int64? {
        guard fields.count > index, !(fields[index] is NSNull) else { return 0 }
        return integer(fields[index])
    }
}

struct GoogleDeveloperGrantPoll {
    private static let automaticInterval: TimeInterval = 30 * 60
    private static let userInterval: TimeInterval = 30
    private var readAt: Date?
    private var userReadAt: Date?

    var nextUserRead: Date? { userReadAt?.addingTimeInterval(Self.userInterval) }

    func allowsRead(force: Bool, now: Date) -> Bool {
        let next = force ? nextUserRead : readAt?.addingTimeInterval(Self.automaticInterval)
        return next.map { $0 <= now } ?? true
    }

    mutating func recordRead(force: Bool, now: Date) {
        readAt = now
        if force { userReadAt = now }
    }
}
