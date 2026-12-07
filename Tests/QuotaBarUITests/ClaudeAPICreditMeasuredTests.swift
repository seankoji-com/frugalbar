import Foundation
import Testing
@testable import QuotaBarCore
@testable import QuotaBarUI

/// The Claude "API Credit" line (owner, 7 Dec 2026): the claude.ai billing page
/// publishes only the monthly amount and the next grant date, so the line's
/// calendar position is the even-use tick, and the fill is the used share the
/// Console measured for the same subscription grant. A $200 balance reads 0%
/// used and $0 reads 100%, never a figure the line did not receive.
@Suite
@MainActor
struct ClaudeAPICreditMeasuredTests {
    private let organization = ClaudeConsoleOrganization(
        id: UUID(uuidString: "00000000-0000-4000-8000-000000000010")!, name: "Example API")
    private let now = ISO8601DateFormatter().date(from: "2026-09-20T00:00:00Z")!

    @Test("The Console's measured grant fills the line; the calendar is its even-use tick")
    func fillFromConsoleGrant() throws {
        let full = WalletPresentation(snapshots: [try snapshot()], now: now,
                                      console: try console(remaining: 20000))
        let line = try #require(full.rows.first { $0.title == "API Credit" })
        #expect(line.figure == "$200.00 left")
        #expect(line.tone == .normal)
        guard case .credit(let meter)? = line.meter else {
            Issue.record("The API Credit line has no measured meter"); return
        }
        #expect(meter.primaryFraction == 0)
        // The even-use tick sits where the billing month is.
        let elapsed = try #require(MetricRowPresentation(snapshot: try snapshot(), now: now).monthlyCredit?.fraction)
        let tick = try #require(meter.paceMarker)
        #expect(abs(tick - elapsed) < 0.01)

        let spent = WalletPresentation(snapshots: [try snapshot()], now: now,
                                       console: try console(remaining: 0))
        let spentLine = try #require(spent.rows.first { $0.title == "API Credit" })
        #expect(spentLine.figure == "$0.00 left")
        #expect(spentLine.tone == .exhausted)
        guard case .credit(let spentMeter)? = spentLine.meter else {
            Issue.record("The spent API Credit line has no measured meter"); return
        }
        #expect(spentMeter.primaryFraction == 1)
        #expect(spentLine.spoken.contains("100% used"))
        #expect(!spentLine.spoken.contains("unavailable"))
        // One grant, one line: the Console's own grant line is not drawn twice.
        #expect(!spent.rows.contains { $0.title == "Claude Console subscription API grant" })
        #expect(spent.rows.contains { $0.title.hasPrefix("Claude Console total balance") })
    }

    @Test("Without a matching Console grant the line keeps its calendar meter and no fill")
    func noMatchNoFill() throws {
        let alone = WalletPresentation(snapshots: [try snapshot()], now: now)
        let line = try #require(alone.rows.first { $0.title == "API Credit" })
        guard case .elapsed? = line.meter else {
            Issue.record("Without a Console reading the line must stay a calendar meter"); return
        }
        #expect(line.figure == "$200.00 grant")

        // A different grant amount is not evidence of the same grant.
        let other = WalletPresentation(snapshots: [try snapshot(amount: "100")], now: now,
                                       console: try console(remaining: 0))
        let otherLine = try #require(other.rows.first { $0.title == "API Credit" })
        guard case .elapsed? = otherLine.meter else {
            Issue.record("A grant of another amount must not fill the line"); return
        }
        #expect(other.rows.contains { $0.title == "Claude Console subscription API grant" })

        // Same program, amount and dates, but claude.ai's link names another
        // organisation: that organisation's grant, never evidence of this one.
        for linked in [["00000000-0000-4000-8000-0000000000ff"], []] {
            let otherOrg = WalletPresentation(snapshots: [try snapshot(linkedOrganizations: linked)], now: now,
                                              console: try console(remaining: 0))
            guard case .elapsed? = otherOrg.rows.first(where: { $0.title == "API Credit" })?.meter else {
                Issue.record("A grant claude.ai's link does not name must not fill the line"); return
            }
            #expect(otherOrg.rows.contains { $0.title == "Claude Console subscription API grant" })
        }

        // A balance with no subscription grant says nothing about this grant.
        let bare = WalletPresentation(snapshots: [try snapshot()], now: now,
                                      console: try console(remaining: nil))
        guard case .elapsed? = bare.rows.first(where: { $0.title == "API Credit" })?.meter else {
            Issue.record("A Console balance alone must not fill the line"); return
        }
    }

    @Test("A carried-over Console reading tags the line as a last reading")
    func staleConsole() throws {
        let stale = WalletPresentation(snapshots: [try snapshot()], now: now,
                                       console: try console(remaining: 0), consoleFailure: .offline)
        let line = try #require(stale.rows.first { $0.title == "API Credit" })
        #expect(line.tag == "last reading")
        #expect(line.tone == .exhausted)
    }

    @Test("A signed-out claude.ai session is a line that says so, never a vanished one")
    func signedOutLine() throws {
        #expect(!WalletPresentation(snapshots: [], now: now).rows.contains { $0.id == "claude.monthly-credit.signed-out" })
        let wallet = WalletPresentation(snapshots: [], now: now, claudeWebSignedOut: true)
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
        let wallet = WalletPresentation(snapshots: [try snapshot()], now: now,
                                        console: try console(remaining: 0), claudeWebSignedOut: true)
        let apiCredit = wallet.rows.filter { $0.title == "API Credit" }
        #expect(apiCredit.count == 1)
        #expect(apiCredit.first?.id == "claude.monthly-credit.signed-out")
        #expect(apiCredit.first?.figure == "Signed out")
        #expect(wallet.rows.contains { $0.title == "Claude Console subscription API grant" })
        #expect(wallet.rows.contains { $0.title.hasPrefix("Claude Console total balance") })
    }

    /// `linkedOrganizations`: the UUIDs claude.ai's link-state payload named.
    /// Defaults to the connected Console organisation, upper-cased as a
    /// vendor might send it.
    private func snapshot(amount: String = "200",
                          linkedOrganizations: [String] = ["00000000-0000-4000-8000-000000000010"]) throws -> QuotaSnapshot {
        let ids = linkedOrganizations.map { "\"\($0.uppercased())\"" }.joined(separator: ",")
        let credit = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"\#(amount)","next_grant_at":"2026-10-01T00:00:00Z","org_uuids":[\#(ids)]}"#.utf8),
            now: now))
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        snapshot.monthlyAPICredit = credit
        return snapshot
    }

    /// `remaining` nil: a balance with no subscription grant tranche.
    private func console(remaining: Int?) throws -> ClaudeConsoleCredit {
        let tranches = remaining.map {
            #"[{"program_id":"subscription_api_credit","granted_amount_minor_units":20000,"remaining_amount_minor_units":\#($0),"granted_at":"2026-09-01T00:00:00Z","expires_at":"2026-10-01T00:00:00Z"}]"#
        } ?? "[]"
        let json = #"{"amount":\#(remaining ?? 0),"currency":"USD","promo_tranches":\#(tranches)}"#
        return try ClaudeConsoleAPI.credit(from: Data(json.utf8), organization: organization, now: now)
    }
}
