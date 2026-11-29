import Foundation
import Testing
@testable import QuotaBarCore

@Suite("Google Developer Program grant")
struct GoogleDeveloperGrantTests {
    // Synthetic wire fixture following the public contract in CodexBar PR 5035.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let email = "grant@example.test"
    private let account = GoogleDeveloperGrant.Account(email: "grant@example.test", billingID: "000000-AAAAAA-BBBBBB")

    @Test func manualAndAutomaticReadsUseSeparateClocks() {
        var poll = GoogleDeveloperGrantPoll()
        #expect(poll.allowsRead(force: false, now: now))
        poll.recordRead(force: false, now: now)
        #expect(!poll.allowsRead(force: false, now: now.addingTimeInterval(1)))
        #expect(poll.allowsRead(force: true, now: now.addingTimeInterval(1)))

        let manual = now.addingTimeInterval(2)
        poll.recordRead(force: true, now: manual)
        #expect(!poll.allowsRead(force: true, now: manual.addingTimeInterval(29)))
        #expect(poll.allowsRead(force: true, now: manual.addingTimeInterval(30)))
        #expect(!poll.allowsRead(force: false, now: manual.addingTimeInterval(1799)))
        #expect(poll.allowsRead(force: false, now: manual.addingTimeInterval(1800)))
    }

    private func envelope(_ rows: [String]) -> String {
        let inner = "[[" + rows.joined(separator: ",") + "]]"
        let wrapper: [[String]] = [["wrb.fr", "ignored", "[]"], ["wrb.fr", "Ro0AYc", inner]]
        let chunk = String(decoding: try! JSONSerialization.data(withJSONObject: wrapper), as: UTF8.self)
        let other = #"[[ "di", 42 ]]"#
        return ")]}'\n\n\(other.utf8.count)\n\(other)\n\(chunk.utf8.count)\n\(chunk)\n"
    }

    private func credit(billing: String = #"[["AUD",14],["AUD",8,125000000],"billingAccounts/000000-AAAAAA-BBBBBB"]"#,
                        expires: String = "[1800000060,0]") -> String {
        "[19,null,null,null,null,null,null,null,null,[null,\(expires),null,null,null,null,\(billing)]]"
    }

    @Test func readsOnlyTheCurrentGrantAndPreservesPublishedMoney() throws {
        let response = envelope(["[18]", credit()])
        let grant = try GoogleDeveloperGrant.decode(response, email: email, expected: account, now: now)
        #expect(grant.account == account)
        #expect(grant.currency == "AUD")
        #expect(grant.total == 14)
        #expect(grant.remaining == Decimal(string: "8.125"))
        #expect(grant.expiresAt == now.addingTimeInterval(60))
    }

    @Test func aPublishedZeroIsDistinctFromAnUnreadableBalance() throws {
        let response = envelope([credit(billing: #"[["USD",100],["USD"],"000000-AAAAAA-BBBBBB"]"#)])
        let grant = try GoogleDeveloperGrant.decode(response, email: email, expected: nil, now: now)
        #expect(grant.remaining == 0)
    }

    @Test func aPublishedOverdrawnGrantHasNoCreditLeft() throws {
        let response = envelope([credit(billing: #"[["AUD",14],["AUD",0,-500000000],"000000-AAAAAA-BBBBBB"]"#)])
        let grant = try GoogleDeveloperGrant.decode(response, email: email, expected: nil, now: now)
        #expect(grant.remaining == 0)
    }

    @Test func wrongSignInAndWrongBillingAccountRejectTheRead() {
        let response = envelope([credit()])
        #expect(throws: GoogleDeveloperGrant.Failure.wrongAccount) {
            try GoogleDeveloperGrant.decode(response, email: "other@example.test", expected: account, now: now)
        }
        let wrongBilling = GoogleDeveloperGrant.Account(email: email, billingID: "000000-CCCCCC-DDDDDD")
        #expect(throws: GoogleDeveloperGrant.Failure.wrongAccount) {
            try GoogleDeveloperGrant.decode(response, email: email, expected: wrongBilling, now: now)
        }
    }

    @Test func missingUnappliedAndExpiredGrantsCarryDifferentStatuses() {
        for (rows, failure) in [
            (["[18]"], GoogleDeveloperGrant.Failure.noGrant),
            ([credit(billing: "null")], .unapplied),
            ([credit(expires: "[1800000000,0]")], .expired),
        ] {
            #expect(throws: failure) {
                try GoogleDeveloperGrant.decode(envelope(rows), email: email, expected: nil, now: now)
            }
        }
    }

    @Test(arguments: [
        #"[["AUD",14],["USD",8],"000000-AAAAAA-BBBBBB"]"#,
        #"[["AUD",14],["AUD",15],"000000-AAAAAA-BBBBBB"]"#,
        #"[["AUD",14],["AUD",1,-500000000],"000000-AAAAAA-BBBBBB"]"#,
        #"[["AUD",14],["AUD",false],"000000-AAAAAA-BBBBBB"]"#,
        #"[["AUD",14],["AUD",8,1000000000],"000000-AAAAAA-BBBBBB"]"#,
        #"[["AUD",14],["AUD",8],""]"#,
    ])
    func invalidMoneyOrBillingIsRejected(billing: String) {
        #expect(throws: GoogleDeveloperGrant.Failure.invalid) {
            try GoogleDeveloperGrant.decode(envelope([credit(billing: billing)]), email: email, expected: nil, now: now)
        }
    }

    @Test func rejectsBrokenEnvelopesAndAmbiguousGrants() {
        for response in [
            envelope([credit(), credit()]), envelope([credit()]) + "\n10\n",
            ")]}'\n\n9\n[not-json", ")]}'\n\n20\n[[ \"di\", 42 ]]",
            ")]}'\n\n40\n[[\"wrb.fr\",\"Ro0AYc\",null,null,null,[3],\"generic\"]]",
            envelope([credit(expires: "null")]),
        ] {
            #expect(throws: GoogleDeveloperGrant.Failure.invalid) {
                try GoogleDeveloperGrant.decode(response, email: email, expected: nil, now: now)
            }
        }
    }

    @Test func classifiesHTTPBeforeDecodingAndHonoursRetryAfter() {
        typealias Failure = GoogleDeveloperGrant.Failure
        #expect(Failure.http(200, retryAfter: nil, now: now) == nil)
        #expect(Failure.http(403, retryAfter: nil, now: now) == .signIn)
        #expect(Failure.http(404, retryAfter: nil, now: now) == .invalid)
        #expect(Failure.http(429, retryAfter: "30", now: now) == .rateLimited(until: now.addingTimeInterval(30)))
        #expect(Failure.http(429, retryAfter: "0", now: now) == .rateLimited(until: now.addingTimeInterval(120)))
        let midnight = Date(timeIntervalSince1970: 1_800_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let retry = midnight.addingTimeInterval(45)
        #expect(Failure.http(503, retryAfter: formatter.string(from: retry), now: midnight) == .unavailable(until: retry))
    }

    @Test(arguments: [
        ("https://me.developers.google.com/benefits", 0),
        ("https://me.developers.google.com/benefits?authuser=1", 1),
        ("https://me.developers.google.com/u/2/benefits?authuser=2", 2),
        ("https://me.developers.google.com/u/2/benefits?authuser=3", nil),
        ("https://me.developers.google.com/benefits?authuser=1&authuser=2", nil),
        ("https://me.developers.google.com/benefits?authuser", nil),
        ("https://accounts.google.com/benefits", nil),
        ("https://me.developers.google.com:444/benefits", nil),
        ("https://me.developers.google.com/other", nil),
    ] as [(String, Int?)])
    @MainActor func recognizesOnlyAnUnambiguousBenefitsPage(url: String, index: Int?) {
        #expect(GoogleDeveloperGrantSession.accountIndex(URL(string: url)) == index)
    }
}
