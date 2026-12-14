import AppKit
import SwiftUI
import Testing
import Vision
@testable import QuotaBarCore
@testable import QuotaBarUI

@Suite
@MainActor
struct ClaudeConsoleWalletTests {
    private let organization = ClaudeConsoleOrganization(
        id: UUID(uuidString: "00000000-0000-4000-8000-000000000010")!, name: "Example API")
    private let now = Date(timeIntervalSince1970: 1_788_220_800)

    @Test func walletShowsReportedTotalAndGrantWithoutQuotaOrHistory() throws {
        let credit = try readCredit(amount: 17840)
        let fresh = WalletPresentation(snapshots: [], now: now, console: credit)
        #expect(fresh.rows.map(\.figure) == ["$178.40", "$83.40 left"])
        #expect(fresh.rows.first?.title == "Claude Console total balance · Example API")
        #expect(fresh.rows.last?.detail == "US$200")
        #expect(fresh.rows.first?.meter == nil)
        #expect(fresh.rows.allSatisfy { $0.snapshotID.isEmpty && $0.balanceSeriesID == nil })
        guard case .credit(let meter)? = fresh.rows.last?.meter else {
            Issue.record("The grant has no credit meter"); return
        }
        #expect(abs((meter.primaryFraction ?? 0) - 0.583) < 0.0001)
        #expect(meter.paceMarker != nil)
        let undated = WalletPresentation(snapshots: [], now: now,
                                        console: try readCredit(amount: 17840, dated: false))
        guard case .credit(let undatedMeter)? = undated.rows.last?.meter else {
            Issue.record("The undated grant has no credit meter"); return
        }
        #expect(undatedMeter.primaryFraction == meter.primaryFraction)
        #expect(undatedMeter.paceMarker == nil)
        #expect(fresh.rows.allSatisfy { $0.tag == nil })

        let spent = WalletPresentation(snapshots: [], now: now, console: try readCredit(amount: 0, remaining: 0))
        #expect(spent.rows.last?.figure == "$0.00 left")
        #expect(spent.rows.last?.tone == .exhausted)
        if case .credit(let spentMeter)? = spent.rows.last?.meter {
            #expect(spentMeter.primaryFraction == 1)
        } else {
            Issue.record("The spent grant has no credit meter")
        }

        let expiry = try #require(credit.subscriptionGrant(at: now)?.expiresAt)
        let stale = WalletPresentation(snapshots: [], now: expiry, console: credit, consoleFailure: .offline)
        #expect(stale.rows.count == 1)
        #expect(stale.rows.first?.tag == "last reading" && stale.rows.first?.spoken.contains("Could not reach") == true)
        let unavailable = WalletPresentation(snapshots: [], now: now, consoleOrganization: organization,
                                             consoleFailure: .signInRequired)
        #expect(unavailable.rows.count == 1)
        let failed = try #require(unavailable.rows.first)
        #expect(failed.figure == nil && failed.detail?.contains("sign in again") == true)
        #expect(WalletPresentation(snapshots: [], now: now, consoleFailure: .signInRequired).rows.isEmpty)
    }

    private func claudeSnapshot(grantAmount: Decimal = 200, nextGrantAt: Date? = nil,
                                refreshFailed: Bool = false) -> QuotaSnapshot {
        var snapshot = QuotaSnapshot(
            id: "claude", vendorId: .claude, displayName: "Claude", category: .aiSubscriptions,
            metric: .subscription(tierName: nil, renewalDate: nil), status: .measured(.none),
            resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        var credit = ClaudeMonthlyCredit(amountUSD: grantAmount, nextGrantAt: nextGrantAt, measuredAt: now)
        credit.refreshFailed = refreshFailed
        snapshot.monthlyAPICredit = credit
        return snapshot
    }

    /// The monthly entitlement and the pinned Console balance are one Wallet
    /// line (owner, 10 Dec 2026): the balance is the figure, the entitlement sits
    /// under the name, and the meter stays elapsed billing time.
    @Test func monthlyGrantAndConsoleBalanceShareOneLine() throws {
        let dated = claudeSnapshot(nextGrantAt: now.addingTimeInterval(5 * 86_400))
        let merged = WalletPresentation(snapshots: [dated], now: now, console: try readCredit(amount: 0, grant: false))
        #expect(merged.rows.count == 1)
        let row = try #require(merged.rows.first)
        #expect(row.title == "API Credit")
        #expect(row.figure == "$0.00" && row.figureRole == "balance" && row.tone == .exhausted)
        #expect(row.detail == "US$200")
        #expect(row.snapshotID == "claude" && row.tag == nil)
        // Neither "grant" nor "unavailable" is left to contradict the balance.
        #expect(row.spoken.contains("Example API") && row.spoken.contains("$0.00"))
        #expect(row.spoken.contains("$200.00 monthly API grant"))
        #expect(!row.spoken.contains("unavailable"))
        // Five days from the next grant of a 28-31 day month: about 83% elapsed.
        guard case .elapsed(let fraction, _, _, _, let caption)? = row.meter else {
            Issue.record("The merged line lost its elapsed meter"); return
        }
        #expect(fraction > 0.8 && fraction < 0.86)
        #expect(caption?.hasSuffix("elapsed") == true)

        // A positive balance is an ordinary figure, an overdrawn one is signed and red.
        let funded = WalletPresentation(snapshots: [dated], now: now, console: try readCredit(amount: 17840, grant: false))
        #expect(funded.rows.first?.figure == "$178.40" && funded.rows.first?.tone == .normal)
        let overdrawn = WalletPresentation(snapshots: [dated], now: now, console: try readCredit(amount: -150, grant: false))
        #expect(overdrawn.rows.first?.tone == .negative && overdrawn.rows.first?.figure == "-$1.50")
    }

    @Test func mergedLineKeepsTheMeasuredGrantAndSaysWhenEitherReadFailed() throws {
        let snapshot = claudeSnapshot()
        // A current Console grant is the same allowance (owner, 14 Dec 2026): its
        // measured spend meter and even-use tick ride the merged line, with no
        // second line and no calendar meter.
        let withGrant = WalletPresentation(snapshots: [snapshot], now: now, console: try readCredit(amount: 17840))
        #expect(withGrant.rows.map(\.id) == ["claude#console"])
        #expect(withGrant.rows.map(\.figure) == ["$178.40"])
        let merged = try #require(withGrant.rows.first)
        #expect(merged.detail == "US$200")
        #expect(merged.spoken.contains("expires"))
        guard case .credit(let grantMeter)? = merged.meter else {
            Issue.record("The merged line lost the grant's spend meter"); return
        }
        #expect(abs((grantMeter.primaryFraction ?? 0) - 0.583) < 0.0001)
        #expect(grantMeter.paceMarker != nil)
        #expect(merged.spoken.contains("Subscription grant"))

        // The Console read failing keeps its last figure and tags the merged line.
        let stale = WalletPresentation(snapshots: [snapshot], now: now,
                                       console: try readCredit(amount: 0, grant: false), consoleFailure: .offline)
        #expect(stale.rows.count == 1 && stale.rows.first?.tag == "last reading")
        #expect(stale.rows.first?.spoken.contains("Could not reach") == true)

        // The entitlement's own read failing tags it too, with a fresh Console reading.
        let staleGrant = WalletPresentation(snapshots: [claudeSnapshot(refreshFailed: true)], now: now,
                                            console: try readCredit(amount: 0, grant: false))
        #expect(staleGrant.rows.count == 1 && staleGrant.rows.first?.tag == "last reading")
        #expect(staleGrant.rows.first?.spoken.contains("Could not reach") == false)
    }

    /// Review findings on the merged line with a measured grant (14 Dec 2026).
    @Test func mergedLineWithAMeasuredGrantStaysHonest() throws {
        // A spent grant stripes its meter; a funded balance is not red.
        let spent = WalletPresentation(snapshots: [claudeSnapshot()], now: now,
                                       console: try readCredit(amount: 17840, remaining: 0))
        let spentRow = try #require(spent.rows.first)
        #expect(spentRow.tone == .normal && spentRow.figure == "$178.40")
        guard case .credit(let spentMeter)? = spentRow.meter else {
            Issue.record("The spent grant lost its meter"); return
        }
        #expect(spentMeter.primaryFraction == 1)

        // A Console failure dims the measured meter the way the standalone grant's is.
        let stale = WalletPresentation(snapshots: [claudeSnapshot()], now: now,
                                       console: try readCredit(amount: 17840), consoleFailure: .offline)
        #expect(stale.rows.first?.statusNote == "Last reading" && stale.rows.first?.tag == "last reading")
        let fresh = WalletPresentation(snapshots: [claudeSnapshot()], now: now, console: try readCredit(amount: 17840))
        #expect(fresh.rows.first?.statusNote == nil)

        // The calendar meter is not drawn, so its elapsed share and date are not spoken.
        let dated = WalletPresentation(
            snapshots: [claudeSnapshot(nextGrantAt: now.addingTimeInterval(5 * 86_400))], now: now,
            console: try readCredit(amount: 17840))
        let spoken = try #require(dated.rows.first?.spoken)
        #expect(!spoken.contains("elapsed") && !spoken.contains("next credit"))
        #expect(spoken.contains("Subscription grant") && spoken.contains("expires"))
    }

    /// A grant's subtext keeps every published digit; only a whole amount is shortened.
    @Test func grantSubtextKeepsPublishedPrecision() throws {
        #expect(WalletPresentation.grantAmountText(200, code: "USD") { _ in "$200.0000" } == "US$200")
        #expect(WalletPresentation.grantAmountText(200, code: "USD") { _ in "$200.0001" } == "US$200.0001")
        #expect(WalletPresentation.grantAmountText(100.5, code: "USD") == "US$100.50")

        // And the Wallet passes the Console's own scale: exponent 4, $200.0001.
        let json = #"{"amount":1784000,"currency":"USD","balance":{"credits":{"exponent":4}},"promo_tranches":[{"program_id":"subscription_api_credit","granted_amount_minor_units":2000001,"remaining_amount_minor_units":1000000,"expires_at":"2026-10-01T00:00:00Z"}]}"#
        let credit = try ClaudeConsoleAPI.credit(from: Data(json.utf8), organization: organization, now: now)
        let wallet = WalletPresentation(snapshots: [claudeSnapshot()], now: now, console: credit)
        #expect(wallet.rows.first?.detail == "US$200.0001")
    }

    /// With no Console figure there is nothing to merge: the entitlement keeps
    /// its own line, and a Console failure keeps its own (the remedy has to be
    /// drawn somewhere).
    @Test func withoutAConsoleReadingTheEntitlementKeepsItsOwnLine() throws {
        let snapshot = claudeSnapshot()
        let alone = WalletPresentation(snapshots: [snapshot], now: now)
        #expect(alone.rows.map(\.figure) == ["$200.00 grant"])
        #expect(alone.rows.first?.detail == nil)
        let failed = WalletPresentation(snapshots: [snapshot], now: now, consoleOrganization: organization,
                                        consoleFailure: .signInRequired)
        #expect(failed.rows.count == 2)
        #expect(failed.rows.first?.figure == "$200.00 grant")
        #expect(failed.rows.last?.figure == nil && failed.rows.last?.detail?.contains("sign in again") == true)
    }

    /// A confirmed claude.ai sign-out draws no entitlement, so there is nothing
    /// to merge the balance into: it keeps its own line beside the signed-out one.
    @Test func signedOutBillingSessionLeavesTheBalanceOnItsOwnLine() throws {
        let wallet = WalletPresentation(snapshots: [claudeSnapshot()], now: now,
                                        console: try readCredit(amount: 0, grant: false), claudeWeb: .signedOut)
        #expect(wallet.rows.map(\.id) == ["claude.monthly-credit.signed-out", "claude.console.balance"])
        #expect(wallet.rows.map(\.figure) == ["Signed out", "$0.00"])
    }

    @Test func nativeWalletAndSettingsFixtures() async throws {
        let full = WalletPresentation(snapshots: [], now: now, console: try readCredit(amount: 17840))
        let zero = WalletPresentation(snapshots: [], now: now, console: try readCredit(amount: 0, grant: false),
                                      consoleFailure: .offline)
        let spent = WalletPresentation(snapshots: [], now: now, console: try readCredit(amount: 0, remaining: 0))
        #expect(zero.rows.map(\.figure) == ["$0.00"] && zero.rows.first?.tag == "last reading")
        for (name, wallet) in [("console-wallet", full), ("console-wallet-stale-zero", zero),
                               ("console-wallet-spent", spent)] {
            let host = NSHostingView(rootView: WalletSection(presentation: wallet, now: now)
                .padding(12).frame(width: PopoverRootView.popoverWidth).background(Theme.surface))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame.size = host.fittingSize
            #expect(host.frame.width == PopoverRootView.popoverWidth && host.frame.height > 40)
            try save(host, name: name)
        }

        guard ProcessInfo.processInfo.environment["FRUGALBAR_CONSOLE_FIXTURE_DIR"] != nil else { return }
        let suite = "ClaudeConsoleWalletTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = ClaudeConsoleCreditMonitor(defaults: defaults, now: { now }) { resource, _ in
            let json: String
            switch resource {
            case .organizations:
                json = #"[{"uuid":"\#(organization.id.uuidString)","name":"Example API","capabilities":["api"]}]"#
            case .credits: json = #"{"amount":17840}"#
            }
            return .init(wire: .response(status: 200, data: Data(json.utf8), retryAfter: nil))
        }
        #expect(monitor.beginManaging())
        await monitor.verifyOrganizations()
        #expect(monitor.organization == nil && monitor.choices.count == 1)
        try renderSettings(ClaudeConsoleConnectionView(monitor: monitor), width: 760, height: 620, name: "console-choose")
        #expect(await monitor.connect(organization.id))
        monitor.endManaging()
        try renderSettings(Form { ClaudeConsoleSettingsSection(monitor: monitor) }.formStyle(.grouped),
                           width: 600, height: 270, name: "console-settings")
    }

    @Test func storePollPublishesConsoleReadingsAndFailuresInTheNativePopover() async throws {
        let suite = "ClaudeConsolePopoverTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = ConsoleFixture(id: organization.id)
        let setting = ClaudeConsoleCreditMonitor(defaults: defaults, request: fixture.request)
        #expect(setting.beginManaging())
        await setting.verifyOrganizations()
        #expect(await setting.connect(organization.id))
        setting.endManaging()

        // Start with the saved pin and no in-memory balance, as on a relaunch.
        let monitor = ClaudeConsoleCreditMonitor(defaults: defaults, enabled: { fixture.isEnabled }, request: fixture.request)
        let other = try #require(GlanceFixtures.batchWithWallet.first { $0.vendorId == .openrouter })
        let manager = QuotaManager(providerFactory: { [FixtureProvider(snapshot: other)] }, displayPreferences: { .default })
        let store = QuotaStore(manager: manager, claudeConsole: monitor)
        await store.load()
        await monitor.waitForPoll()
        #expect(store.snapshots.map(\.id) == [other.id])
        let current = try await popoverText(store, name: "console-popover")
        #expect(current.contains("$178.40") && current.contains("OpenRouter"))

        fixture.status = 401
        await store.forceRefresh(allowInteractiveUnlock: true)
        await monitor.waitForPoll()
        let failed = try await popoverText(store, name: "console-popover-sign-in-required")
        #expect(failed.localizedCaseInsensitiveContains("Console sign-in required"))
        #expect(!failed.contains("$178.40"))

        fixture.isEnabled = false
        await store.applyProviderPreferences()
        #expect(!monitor.isEnabled)
        let hidden = try await popoverText(store, name: "console-popover-hidden")
        #expect(!hidden.localizedCaseInsensitiveContains("Claude Console"))
    }

    @Test func popoverSaysTheClaudeBillingSessionIsSignedOut() async throws {
        let other = try #require(GlanceFixtures.batchWithWallet.first { $0.vendorId == .openrouter })
        let manager = QuotaManager(providerFactory: { [FixtureProvider(snapshot: other)] }, displayPreferences: { .default })
        let store = QuotaStore(manager: manager, claudeWebStatus: { .signedOut })
        await store.load()
        let text = try await popoverText(store, name: "claude-billing-signed-out")
        #expect(text.contains("Signed out"))
        let signedIn = QuotaStore(manager: manager)
        await signedIn.load()
        #expect(!(try await popoverText(signedIn, name: "claude-billing-signed-in")).contains("Signed out"))
    }

    @Test func everyLoadAndRefreshAsksTheClaudeSessionToRecheckItsSignIn() async throws {
        final class Counter { var calls = 0 }
        let counter = Counter()
        let other = try #require(GlanceFixtures.batchWithWallet.first { $0.vendorId == .openrouter })
        let manager = QuotaManager(providerFactory: { [FixtureProvider(snapshot: other)] }, displayPreferences: { .default })
        let store = QuotaStore(manager: manager, claudeWebRecheck: { counter.calls += 1 })
        await store.load()
        #expect(counter.calls == 1)
        await store.forceRefresh()
        #expect(counter.calls == 2)
        await store.applyProviderPreferences()
        #expect(counter.calls == 3)
    }

    private func popoverText(_ store: QuotaStore, name: String) async throws -> String {
        let host = NSHostingView(rootView: PopoverRootView(store: store, availableHeightProvider: { 800 })
            .environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame.size = CGSize(width: PopoverRootView.popoverWidth, height: 480)
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        let bitmap = try capture(host)
        try save(bitmap, name: name)
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try #require(bitmap.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private struct FixtureProvider: QuotaProvider {
        let snapshot: QuotaSnapshot
        var vendorId: VendorIdentifier { snapshot.vendorId }
        var displayName: String { snapshot.displayName }
        var category: MetricCategory { snapshot.category }
        var instanceID: String { snapshot.id }
        func fetchSnapshot() async throws -> QuotaSnapshot { snapshot }
    }

    @MainActor
    private final class ConsoleFixture {
        let id: UUID
        var status = 200
        var isEnabled = true

        init(id: UUID) { self.id = id }

        func request(_ resource: ClaudeConsoleAPI.Resource, onPage: UUID?) async -> ClaudeConsoleAPI.Response {
            switch resource {
            case .organizations:
                let json = #"[{"uuid":"\#(id.uuidString)","name":"Example API","capabilities":["api"]}]"#
                return .init(wire: .response(status: 200, data: Data(json.utf8), retryAfter: nil))
            case .credits:
                return .init(wire: .response(status: status, data: Data(#"{"amount":17840}"#.utf8), retryAfter: nil))
            }
        }
    }

    private func readCredit(amount: Int, grant: Bool = true, dated: Bool = true, remaining: Int = 8340) throws -> ClaudeConsoleCredit {
        let grantedAt = dated ? #","granted_at":"2026-08-22T00:00:00Z""# : ""
        let tranches = grant ? #"[{"program_id":"subscription_api_credit","granted_amount_minor_units":20000,"remaining_amount_minor_units":\#(remaining),"expires_at":"2026-10-01T00:00:00Z"\#(grantedAt)}]"# : "[]"
        let json = #"{"amount":\#(amount),"currency":"USD","promo_tranches":\#(tranches)}"#
        return try ClaudeConsoleAPI.credit(from: Data(json.utf8), organization: organization, now: now)
    }

    private func renderSettings<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String) throws {
        let host = NSHostingView(rootView: view.frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: .aqua)
        host.frame.size = CGSize(width: width, height: height)
        try save(host, name: name)
    }

    private func save(_ host: NSView, name: String) throws {
        guard ProcessInfo.processInfo.environment["FRUGALBAR_CONSOLE_FIXTURE_DIR"] != nil else { return }
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try save(capture(host), name: name)
    }

    private func capture(_ host: NSView) throws -> NSBitmapImageRep {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func save(_ bitmap: NSBitmapImageRep, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["FRUGALBAR_CONSOLE_FIXTURE_DIR"] else { return }
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
