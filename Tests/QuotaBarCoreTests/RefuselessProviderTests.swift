import Testing
import Foundation
@testable import QuotaBarCore

// MARK: - File-local HTTP stub

/// Answers every request to api.refuseless.com with a responder and records
/// each request, so a test can prove the provider actually reached the stub.
private final class RefuselessStub: URLProtocol {
    struct Stubbed: Sendable {
        let status: Int
        let body: Data
        var headers: [String: String] = [:]
    }

    nonisolated(unsafe) private static var responder: (@Sendable (URLRequest) -> Stubbed)?
    nonisolated(unsafe) private static var _requests: [URLRequest] = []
    private static let lock = NSLock()

    static func install(_ responder: @escaping @Sendable (URLRequest) -> Stubbed) {
        lock.withLock {
            Self.responder = responder
            _requests = []
        }
    }

    static var requests: [URLRequest] { lock.withLock { _requests } }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefuselessStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "api.refuseless.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let responder: (@Sendable (URLRequest) -> Stubbed)? = Self.lock.withLock {
            Self._requests.append(request)
            return Self.responder
        }
        guard let stub = responder?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// The vendor's documented example response (docs.refuseless.com/api/credits).
private let documentedBody = """
{"object":"credits","balance":69.999906,"reserved":0,"available":69.999906,\
"key_limit":null,"key_spent":0,"key_spent_since":null,"unit":"usd","updated_at":1794268661}
"""

/// What Cloudflare answered to both a bare `curl` and FrugalBar's own request.
private let cloudflarePage = """
<!DOCTYPE html><html lang="en-US"><head><title>Attention Required! | Cloudflare</title></head>\
<body><h1>Sorry, you have been blocked</h1></body></html>
"""

@Suite("Refuseless provider", .serialized)
struct RefuselessProviderTests {

    private let key = "abl_test_key_0123456789"

    private func fetch(
        status: Int = 200,
        body: String,
        headers: [String: String] = [:],
        apiKey: String? = nil
    ) async throws -> QuotaSnapshot {
        RefuselessStub.install { _ in
            .init(status: status, body: Data(body.utf8), headers: headers)
        }
        let session = RefuselessStub.makeSession()
        defer { session.finishTasksAndInvalidate() }
        return try await QuotaHTTP.$session.withValue(session) {
            try await RefuselessProvider(apiKey: apiKey ?? key).fetchSnapshot()
        }
    }

    private func balance(of snapshot: QuotaSnapshot) -> Decimal? {
        if case .currency(let balance, _, _, _) = snapshot.metric { return balance }
        return nil
    }

    // MARK: Request

    @Test("reads GET /v1/credits with the key as a bearer token, and the stub was hit")
    func requestShape() async throws {
        _ = try await fetch(body: documentedBody)
        let requests = RefuselessStub.requests
        try #require(requests.count == 1, "the provider never reached the stub")
        let request = requests[0]
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.refuseless.com/v1/credits")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)")
        // The key travels in a header only — never in the URL.
        #expect(request.url?.query == nil)
        #expect(request.url?.absoluteString.contains(key) == false)
    }

    @Test("an empty key is not configured and sends nothing")
    func emptyKeyIsNotConfigured() async throws {
        RefuselessStub.install { _ in .init(status: 200, body: Data(documentedBody.utf8)) }
        let session = RefuselessStub.makeSession()
        defer { session.finishTasksAndInvalidate() }
        let snapshot = try await QuotaHTTP.$session.withValue(session) {
            try await RefuselessProvider(apiKey: "").fetchSnapshot()
        }
        #expect(snapshot.status == .unavailable(.notConfigured))
        #expect(RefuselessStub.requests.isEmpty)
    }

    // MARK: The reading

    @Test("the documented example reads as the account's USD credit balance")
    func documentedExample() async throws {
        let snapshot = try await fetch(body: documentedBody)
        #expect(snapshot.vendorId == .refuseless)
        #expect(snapshot.id == "refuseless")
        #expect(snapshot.currencyBasis == .accountCredit)
        guard case .currency(let balance, let limit, let spent, let code) = snapshot.metric else {
            Issue.record("expected a currency metric, got \(snapshot.metric)")
            return
        }
        // Six decimal places survive as themselves — not a Double's neighbour.
        #expect(balance == Decimal(string: "69.999906"))
        #expect(code == "USD")
        // A balance has no cap and no spend figure: nothing to draw a gauge
        // against, nothing to print under a second label.
        #expect(limit == nil)
        #expect(spent == nil)
        #expect(snapshot.status == .measured(.none))
        #expect(snapshot.consumptionFraction == nil)
        #expect(snapshot.badgeText == "$70.00 credit")
    }

    @Test("the figure is balance, not available — available carries the key's own cap")
    func balanceNotAvailable() async throws {
        let body = """
        {"object":"credits","balance":50.25,"reserved":1,"available":3,"key_limit":3,\
        "key_spent":9,"key_spent_since":null,"unit":"usd","updated_at":1794268661}
        """
        let snapshot = try await fetch(body: body)
        #expect(balance(of: snapshot) == Decimal(string: "50.25"))
    }

    @Test("a real zero balance is a measured zero, drawn critical — not an absence")
    func zeroIsAReading() async throws {
        let snapshot = try await fetch(body: #"{"object":"credits","balance":0,"unit":"usd"}"#)
        #expect(balance(of: snapshot) == 0)
        #expect(snapshot.status == .measured(.critical))
    }

    @Test("low-balance bands are on the absolute dollar balance",
          arguments: [
            ("0.99", Urgency.critical), ("1", Urgency.warning),
            ("4.99", Urgency.warning), ("5", Urgency.none), ("69.99", Urgency.none),
          ])
    func lowBalanceBands(amount: String, expected: Urgency) async throws {
        let snapshot = try await fetch(body: #"{"object":"credits","balance":\#(amount),"unit":"usd"}"#)
        #expect(snapshot.status == .measured(expected))
    }

    @Test("the credential never reaches a snapshot field")
    func keyNeverInSnapshot() async throws {
        let snapshot = try await fetch(body: documentedBody)
        let fields = [snapshot.badgeText, snapshot.auxiliaryInfo, snapshot.cliSource, snapshot.planName]
            .compactMap { $0 }
        #expect(!fields.contains { $0.contains(key) })
    }

    // MARK: Things that are not a reading

    @Test("a unit other than USD is never converted or guessed",
          arguments: [
            #"{"object":"credits","balance":10,"unit":"eur"}"#,
            #"{"object":"credits","balance":10,"unit":"credits"}"#,
            #"{"object":"credits","balance":10}"#,
          ])
    func unitMustBeUSD(body: String) async throws {
        #expect(try await fetch(body: body).status == .unavailable(.badResponse))
    }

    @Test("a body that is not the credits object is a bad response, never a balance",
          arguments: [
            #"{"object":"list","balance":10,"unit":"usd"}"#,
            #"{"balance":10,"unit":"usd"}"#,
            #"{"object":"credits","unit":"usd"}"#,
            #"{"object":"credits","balance":null,"unit":"usd"}"#,
            #"{"object":"credits","balance":-1,"unit":"usd"}"#,
            #"{"object":"credits","balance":"not a number","unit":"usd"}"#,
            // `Decimal(string:)` reads a numeric prefix, so these would have been
            // saved as 1, 30 and 12.5: the documented type is a number.
            #"{"object":"credits","balance":"1,234.50","unit":"usd"}"#,
            #"{"object":"credits","balance":"30abc","unit":"usd"}"#,
            #"{"object":"credits","balance":"12.50","unit":"usd"}"#,
            #"{"object":"credits","balance":true,"unit":"usd"}"#,
            "[]",
            "",
          ])
    func malformedBodies(body: String) async throws {
        let snapshot = try await fetch(body: body)
        #expect(snapshot.status == .unavailable(.badResponse))
        #expect(snapshot.status.confidence != .measured)
    }

    // MARK: Failures

    @Test("each documented 401 code is a rejected credential",
          arguments: ["missing_api_key", "invalid_key_format", "invalid_key", "key_revoked", "key_expired"])
    func unauthorized(code: String) async throws {
        let body = #"{"error":{"code":"\#(code)","message":"x","type":"authentication_error"}}"#
        #expect(try await fetch(status: 401, body: body).status == .unavailable(.credentialRejected))
    }

    @Test("an error in the vendor's shape with no code or an unknown one is not a verdict on the key",
          arguments: [
            (401, #"{"error":{}}"#),
            (403, #"{"error":{}}"#),
            (401, #"{"error":{"code":"something_new","message":"x"}}"#),
            (403, #"{"error":{"code":"something_new","message":"x"}}"#),
            (401, #"{"error":{"code":null}}"#),
            // A documented code under the other status is not a documented pair.
            (403, #"{"error":{"code":"invalid_key"}}"#),
            (403, #"{"error":{"code":"key_revoked"}}"#),
            (401, #"{"error":{"code":"email_unverified"}}"#),
            (401, #"{"error":{"code":"account_deleted"}}"#),
          ])
    func unrecognisedAuthErrorIsNotACredentialVerdict(status: Int, body: String) async throws {
        let snapshot = try await fetch(status: status, body: body)
        #expect(snapshot.status != .unavailable(.credentialRejected))
        #expect(snapshot.status == .unavailable(.badResponse))
    }

    @Test("a 403 for an unusable account is not a credential verdict",
          arguments: ["email_unverified", "account_deleted", "member_inactive"])
    func accountProblem(code: String) async throws {
        let body = #"{"error":{"code":"\#(code)","message":"x","type":"permission_error"}}"#
        let snapshot = try await fetch(status: 403, body: body)
        #expect(snapshot.status != .unavailable(.credentialRejected))
        #expect(snapshot.status == .unavailable(.unsupported(RefuselessProvider.accountCodes[code]!)))
    }

    @Test("a JSON body that is not the vendor's error shape is a firewall's answer, not a verdict on the key")
    func foreignJSONIsNotACredentialVerdict() async throws {
        let snapshot = try await fetch(status: 403, body: #"{"message":"Forbidden"}"#)
        #expect(snapshot.status == .unavailable(.unsupported(RefuselessProvider.webPageRemedy)))
    }

    @Test("Cloudflare's HTML 403 is a firewall, not a rejected key",
          arguments: [403, 401])
    func firewallPageIsNotACredentialVerdict(status: Int) async throws {
        let snapshot = try await fetch(status: status, body: cloudflarePage, headers: ["Content-Type": "text/html"])
        #expect(snapshot.status != .unavailable(.credentialRejected))
        #expect(snapshot.status == .unavailable(.unsupported(RefuselessProvider.webPageRemedy)))
        #expect(snapshot.status.confidence != .measured)
    }

    @Test("a 429 keeps the vendor's Retry-After")
    func rateLimitedKeepsRetryAfter() {
        let now = Date(timeIntervalSince1970: 1_790_330_400)
        let reason = RefuselessProvider.failureReason(
            status: 429, body: Data(), retryAfter: "30", now: now)
        #expect(reason == .rateLimited(retryAfter: now.addingTimeInterval(30)))
    }

    @Test("a 429 with no Retry-After carries no instant, never an invented one")
    func rateLimitedWithoutInstruction() {
        let reason = RefuselessProvider.failureReason(status: 429, body: Data(), retryAfter: nil)
        #expect(reason == .rateLimited(retryAfter: nil))
    }

    @Test("a gateway failure is a bad response, not a quota")
    func gatewayDown() async throws {
        let body = #"{"error":{"code":"gateway_down","message":"x","type":"api_error"}}"#
        #expect(try await fetch(status: 503, body: body).status == .unavailable(.badResponse))
    }

    @Test("every 2xx is left to the decoder")
    func successIsNotAFailure() {
        #expect(RefuselessProvider.failureReason(status: 200, body: Data(), retryAfter: nil) == nil)
    }
}
