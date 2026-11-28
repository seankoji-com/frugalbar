import Foundation
import Testing
@testable import QuotaBarCore

@Suite
@MainActor
struct ClaudeConsoleCreditTests {
    private static let now = Date(timeIntervalSince1970: 1_788_220_800)  // 1 Sep 2026 UTC
    private static let firstID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private static let secondID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    private static let organization = ClaudeConsoleOrganization(id: firstID, name: "Example API")

    // Synthetic wire examples follow the CodexBar Console contract at a26ca57b518667a659d69524c473af2735069612.
    @Test func balanceUsesPublishedScaleAndKeepsASignedOrZeroNumber() throws {
        let response = try credit(#"{"amount":9007199254740991,"currency":"USD","balance":{"credits":{"exponent":4}}}"#)
        #expect(response.balance == Decimal(string: "900719925474.0991"))
        #expect(response.money(response.balance) == "$900719925474.0991")
        let zero = try credit(#"{"amount":0}"#)
        #expect(zero.balance == 0 && zero.money(zero.balance) == "$0.00")
        let negative = try credit(#"{"amount":-10,"currency":"JPY","balance":{"credits":{"exponent":0}}}"#)
        #expect(negative.balance == -10 && negative.money(negative.balance) == "-10 JPY")
    }

    @Test(arguments: [#"{}"#, #"{"amount":null}"#, #"{"amount":true}"#, #"{"amount":"0"}"#,
                      #"{"amount":0.1}"#, #"{"amount":9007199254740990.1}"#, #"{"amount":9007199254740992}"#,
                      #"{"amount":1e300}"#, #"{"amount":1,"currency":""}"#, #"{"amount":1,"currency":3}"#,
                      #"{"amount":1,"balance":{"credits":{"exponent":5}}}"#,
                      #"{"amount":1,"balance":{"credits":{"exponent":0.25}}}"#])
    func invalidOrMissingBalanceNeverBecomesZero(_ payload: String) {
        #expect(throws: ClaudeConsoleFailure.unexpectedResponse) { try credit(payload) }
    }

    @Test func rejectsWrongOrganizationEcho() {
        let payload = #"{"amount":0,"organization_uuid":"\#(Self.secondID.uuidString)"}"#
        #expect(throws: ClaudeConsoleFailure.organizationMissing) { try credit(payload) }
    }

    @Test func subscriptionGrantUsesItsOwnAmountsAndDisappearsAtExpiry() throws {
        let response = try credit("""
            {"amount":15950,"currency":"USD","promo_tranches":[
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":10950,
               "granted_amount_minor_units":20000,"currency":"USD","expires_at":"2026-10-01T00:00:00Z"},
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":0,
               "granted_amount_minor_units":20000,"expires_at":"2026-09-30T00:00:00Z"},
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":9000,
               "granted_amount_minor_units":20000,"expires_at":"2026-08-31T00:00:00Z"},
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":9000,
               "granted_amount_minor_units":20000,"expires_at":"soon"},
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":9000,
               "granted_amount_minor_units":20000,"expires_at":"2026-09-10T00:00:00Zjunk"},
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":9000,
               "granted_amount_minor_units":20000,"expires_at":"2026-06-99T00:00:00Z"},
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":9000,
               "granted_amount_minor_units":20000,"currency":"AUD","expires_at":"2026-09-15T00:00:00Z"}
            ],"tranches":[
              {"program_id":"subscription_api_credit","remaining_amount_minor_units":5000,
               "granted_amount_minor_units":7500,"expires_at":"2026-10-02T00:00:00.000Z"},
              {"program_id":"api_credits","remaining_amount_minor_units":5000,
               "granted_amount_minor_units":10000,"expires_at":"2026-09-25T00:00:00Z"}
            ]}
            """)
        #expect(response.balance == Decimal(string: "159.50"))
        let exhausted = try #require(response.subscriptionGrant(at: Self.now))
        #expect(exhausted.remaining == 0 && exhausted.original == 200)
        let first = try #require(response.subscriptionGrant(at: exhausted.expiresAt))
        #expect(first.remaining == Decimal(string: "109.50") && first.original == 200)
        let next = try #require(response.subscriptionGrant(at: first.expiresAt))
        #expect(next.remaining == 50 && next.original == 75)
        #expect(response.subscriptionGrant(at: next.expiresAt) == nil)
    }

    @Test func verifiesEvenOneChoiceBeforePinningAndNeverSubstitutesAnOrganization() async throws {
        let mock = Stub()
        mock.directory = apiDirectory([Self.firstID])
        let monitor = makeMonitor(mock)
        monitor.refreshIfNeeded(force: true)
        #expect(mock.calls.isEmpty)
        #expect(monitor.beginManaging())
        await monitor.verifyOrganizations()
        #expect(monitor.choices.map(\.id) == [Self.firstID])
        #expect(monitor.organization == nil && monitor.reading == nil)
        #expect(mock.calls == [.organizations])
        #expect(await !monitor.connect(Self.secondID))
        #expect(await monitor.connect(Self.firstID))
        #expect(mock.calls == [.organizations, .organizations, .credits(Self.firstID)])
        #expect(mock.creditPage == mock.page)
        #expect(monitor.reading?.balance == 0)
        monitor.endManaging()

        mock.directory = apiDirectory([Self.secondID])
        monitor.refreshIfNeeded(force: true)
        await monitor.waitForPoll()
        #expect(mock.calls.last == .organizations)
        #expect(monitor.organization?.id == Self.firstID)
        #expect(monitor.reading == nil && monitor.failure == .organizationMissing)
    }

    @Test func keepsTheLastAuthorizedReadingOnlyOnTransientFailureAndHonorsRetryAfter() async throws {
        let mock = Stub()
        mock.directory = apiDirectory([Self.firstID, Self.secondID])
        let monitor = makeMonitor(mock)
        #expect(monitor.beginManaging())
        await monitor.verifyOrganizations()
        // Both candidates intentionally share a display name.
        #expect(await monitor.connect(Self.secondID))
        #expect(mock.calls.last == .credits(Self.secondID))
        monitor.endManaging()

        mock.credits = .response(status: 429, data: Data("{\"amount\":100}".utf8), retryAfter: "180")
        monitor.refreshIfNeeded(force: true)
        await monitor.waitForPoll()
        #expect(monitor.failure == .rateLimited(Self.now.addingTimeInterval(180)))
        #expect(monitor.reading?.balance == 0 && monitor.isStale)
        let requests = mock.calls.count
        mock.now += 179
        monitor.refreshIfNeeded(force: true)
        #expect(mock.calls.count == requests && !monitor.isBusy)

        mock.now += 1
        mock.credits = .response(status: 403, data: Data(), retryAfter: nil)
        monitor.refreshIfNeeded(force: true)
        await monitor.waitForPoll()
        #expect(monitor.failure == .billingDenied && monitor.reading == nil && !monitor.isStale)
        #expect(mock.calls.count == requests + 2)
        monitor.refreshIfNeeded()
        #expect(!monitor.isBusy)
    }

    @Test func failedOrganizationChangeLeavesTheExistingLinkEligibleForRefresh() async throws {
        let mock = Stub()
        mock.directory = apiDirectory([Self.firstID, Self.secondID])
        let monitor = makeMonitor(mock)
        #expect(monitor.beginManaging())
        await monitor.verifyOrganizations()
        #expect(await monitor.connect(Self.firstID))
        monitor.endManaging()

        #expect(monitor.beginManaging())
        await monitor.verifyOrganizations()
        let healthy = mock.credits
        mock.credits = .response(status: 403, data: Data(), retryAfter: nil)
        #expect(await !monitor.connect(Self.secondID))
        #expect(monitor.organization?.id == Self.firstID)
        #expect(monitor.managementFailure == .billingDenied && monitor.failure == nil)
        #expect(monitor.choices.map(\.id) == [Self.firstID, Self.secondID])

        mock.credits = healthy
        monitor.endManaging()
        await monitor.waitForPoll()
        #expect(mock.calls.last == .credits(Self.firstID))
        #expect(monitor.reading?.organization.id == Self.firstID && monitor.managementFailure == nil)
    }

    @Test func coalescesPollingAndDiscardsInFlightReadWhenHiddenOrDisconnected() async throws {
        let mock = Stub()
        mock.directory = apiDirectory([Self.firstID])
        let monitor = makeMonitor(mock)
        #expect(monitor.beginManaging())
        await monitor.verifyOrganizations()
        #expect(await monitor.connect(Self.firstID))
        monitor.endManaging()

        let hiddenRead = Gate()
        mock.gate = hiddenRead
        monitor.refreshIfNeeded(force: true)
        await hiddenRead.waitForArrival()
        let requests = mock.calls.count
        monitor.refreshIfNeeded(force: true)
        #expect(mock.calls.count == requests && monitor.isBusy)
        mock.enabled = false
        monitor.refreshIfNeeded(force: true)
        #expect(monitor.reading == nil && !monitor.isEnabled)
        hiddenRead.release()
        await monitor.waitForPoll()
        #expect(monitor.reading == nil && mock.calls.count == requests)

        let disconnectedRead = Gate()
        mock.gate = disconnectedRead
        mock.enabled = true
        monitor.refreshIfNeeded()
        await disconnectedRead.waitForArrival()
        let disconnect = Task { await monitor.disconnect() }
        while monitor.organization != nil { await Task.yield() }
        disconnectedRead.release()
        await disconnect.value
        #expect(monitor.organization == nil && monitor.reading == nil)
        #expect(mock.defaults.dictionaryRepresentation().keys.contains("QuotaBarClaudeConsoleOrganization") == false)
    }

    @Test func rejectsInsecureOrNearMatchOriginsAndRecognizesRetryDate() throws {
        let origin = ClaudeConsoleWebSession.isConsoleURL
        #expect(origin(URL(string: "https://platform.claude.com:443/settings/billing")!))
        for url in ["http://platform.claude.com", "https://platform.claude.com:444", "https://platform.claude.com.example.org",
                    "https://platform.claude.com@example.org", "https://user@platform.claude.com"] {
            #expect(!origin(URL(string: url)!))
        }
        let epoch = Date(timeIntervalSince1970: 0)
        let response = OpenDesignResult.response(status: 429, data: Data(), retryAfter: "Thu, 01 Jan 1970 00:01:00 GMT")
        #expect(throws: ClaudeConsoleFailure.rateLimited(epoch.addingTimeInterval(60))) {
            try ClaudeConsoleAPI.Resource.organizations.data(from: response, now: epoch)
        }
        let unavailable = OpenDesignResult.response(status: 503, data: Data(), retryAfter: "60")
        #expect(throws: ClaudeConsoleFailure.serverUnavailable(retryAfter: epoch.addingTimeInterval(60))) {
            try ClaudeConsoleAPI.Resource.organizations.data(from: unavailable, now: epoch)
        }
    }

    private func credit(_ json: String) throws -> ClaudeConsoleCredit {
        try ClaudeConsoleAPI.credit(from: Data(json.utf8), organization: Self.organization, now: Self.now)
    }

    private func apiDirectory(_ ids: [UUID]) -> Data {
        let api = ids.map { ["uuid": $0.uuidString, "name": "Same name", "capabilities": ["api"]] }
        let chat: [String: Any] = ["uuid": UUID().uuidString, "name": "Chat account", "capabilities": ["chat"]]
        return try! JSONSerialization.data(withJSONObject: [chat] + api)
    }

    private func makeMonitor(_ mock: Stub) -> ClaudeConsoleCreditMonitor {
        ClaudeConsoleCreditMonitor(defaults: mock.defaults, now: { mock.now }, enabled: { mock.enabled }, request: mock.request)
    }

    @MainActor
    private final class Stub {
        private let suite = "ClaudeConsoleTests.\(UUID())"
        lazy var defaults = UserDefaults(suiteName: suite)!
        var now = ClaudeConsoleCreditTests.now
        var enabled = true
        var directory = Data()
        var credits = OpenDesignResult.response(status: 200, data: Data(#"{"amount":0}"#.utf8), retryAfter: nil)
        var calls: [ClaudeConsoleAPI.Resource] = []
        let page = UUID()
        var creditPage: UUID?
        var gate: Gate?

        func request(_ resource: ClaudeConsoleAPI.Resource, onPage: UUID?) async -> ClaudeConsoleAPI.Response {
            calls.append(resource)
            switch resource {
            case .organizations:
                return .init(wire: .response(status: 200, data: directory, retryAfter: nil), page: page)
            case .credits:
                creditPage = onPage
                await gate?.park()
                return .init(wire: credits, page: page)
            }
        }

        deinit { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    }

    @MainActor
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var arrived: CheckedContinuation<Void, Never>?

        func park() async {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                arrived?.resume()
                arrived = nil
            }
        }

        func waitForArrival() async {
            if continuation == nil { await withCheckedContinuation { arrived = $0 } }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }
}
