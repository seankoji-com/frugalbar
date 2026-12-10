import Foundation
import Testing
@testable import QuotaBarCore
@testable import QuotaBarUI

/// The Claude "API Credit" line when claude.ai has ended the billing session
/// (owner, 7 Dec 2026): it says "Signed out" with the sign-in step instead of
/// vanishing, and it replaces any credit the session cached before the
/// sign-out. The Console's own lines are another sign-in and stay.
@Suite
@MainActor
struct ClaudeAPICreditSignedOutTests {
    private let organization = ClaudeConsoleOrganization(
        id: UUID(uuidString: "00000000-0000-4000-8000-000000000010")!, name: "Example API")
    private let now = ISO8601DateFormatter().date(from: "2026-09-20T00:00:00Z")!

    @Test("A signed-out claude.ai session is a line that says so, never a vanished one")
    func signedOutLine() throws {
        #expect(!WalletPresentation(snapshots: [], now: now).rows.contains { $0.id == "claude.monthly-credit.signed-out" })
        let wallet = WalletPresentation(snapshots: [], now: now, claudeWeb: .signedOut)
        let line = try #require(wallet.rows.first { $0.id == "claude.monthly-credit.signed-out" })
        #expect(line.title == "API Credit")
        #expect(line.figure == "Signed out")
        #expect(line.tone == .unknown)
        #expect(line.meter == nil)
        #expect(line.detail?.contains("Sign in to claude.ai again") == true)
        #expect(line.spoken.contains("signed out"))
    }

    @Test("A confirmed sign-out replaces a cached claude.ai credit; the Console's lines stay")
    func signedOutOutranksCachedCredit() throws {
        let signedIn = WalletPresentation(snapshots: [try snapshot()], now: now, console: try console(remaining: 0))
        // Signed in with a Console reading, the entitlement and the balance are
        // one line: the balance is the figure and the balance line is not repeated.
        #expect(signedIn.rows.filter { $0.title == "API Credit" }.map(\.figure) == ["$0.00"])
        #expect(!signedIn.rows.contains { $0.title.hasPrefix("Claude Console total balance") })

        let wallet = WalletPresentation(snapshots: [try snapshot()], now: now,
                                        console: try console(remaining: 0), claudeWeb: .signedOut)
        let apiCredit = wallet.rows.filter { $0.title == "API Credit" }
        #expect(apiCredit.count == 1)
        #expect(apiCredit.first?.id == "claude.monthly-credit.signed-out")
        #expect(apiCredit.first?.figure == "Signed out")
        #expect(wallet.rows.contains { $0.title == "Claude Console subscription API grant" })
        #expect(wallet.rows.contains { $0.title.hasPrefix("Claude Console total balance") })
    }

    @Test("A credit is drawn only while the session vouches for the identity it carries")
    func creditNeedsTheSessionsVouch() throws {
        let accountA: Set<String> = ["account|a|org"], accountB: Set<String> = ["account|b|org"]
        func apiCredit(_ status: ClaudeWebStatus) throws -> [String?] {
            WalletPresentation(snapshots: [try snapshot(identities: accountA)], now: now, claudeWeb: status)
                .rows.filter { $0.title == "API Credit" }.map(\.figure)
        }
        #expect(try apiCredit(.notTracked) == ["$200.00 grant"])
        #expect(try apiCredit(.signedIn(identities: accountA, acceptedAfter: 4)) == ["$200.00 grant"])
        // Signed in again as another account, or not yet verified: the copy
        // from the earlier session is not drawn.
        #expect(try apiCredit(.signedIn(identities: accountB, acceptedAfter: 4)).isEmpty)
        #expect(try apiCredit(.signedIn(identities: nil, acceptedAfter: 4)).isEmpty)
        // The same account signed out and back in after this copy was read
        // (observation 5): it is from the earlier session and is not drawn.
        #expect(try apiCredit(.signedIn(identities: accountA, acceptedAfter: 5)).isEmpty)
        #expect(try apiCredit(.signedOut) == ["Signed out"])
    }

    private func snapshot(identities: Set<String>? = nil) throws -> QuotaSnapshot {
        var credit = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2026-10-01T00:00:00Z"}"#.utf8),
            now: now))
        credit.webIdentities = identities
        credit.observation = 5
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        snapshot.monthlyAPICredit = credit
        return snapshot
    }

    private func console(remaining: Int) throws -> ClaudeConsoleCredit {
        let tranches = #"[{"program_id":"subscription_api_credit","granted_amount_minor_units":20000,"remaining_amount_minor_units":\#(remaining),"granted_at":"2026-09-01T00:00:00Z","expires_at":"2026-10-01T00:00:00Z"}]"#
        let json = #"{"amount":\#(remaining),"currency":"USD","promo_tranches":\#(tranches)}"#
        return try ClaudeConsoleAPI.credit(from: Data(json.utf8), organization: organization, now: now)
    }
}
