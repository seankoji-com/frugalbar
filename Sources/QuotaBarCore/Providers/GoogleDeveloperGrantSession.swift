import Foundation
import Observation
import WebKit

@MainActor
@Observable
public final class GoogleDeveloperGrantSession: NSObject, WKNavigationDelegate {
    private struct Connection: Codable {
        let account: GoogleDeveloperGrant.Account
        let index: Int
    }

    private struct Reply: Decodable {
        let status: Int?
        let retryAfter: String?
        let email: String?
        let body: String?
        let failure: String?
    }

    public static let shared = GoogleDeveloperGrantSession()
    private static let benefits = URL(string: "https://me.developers.google.com/benefits")!
    private static let profile = UUID(uuidString: "EDD3E457-CDF5-4F17-A022-89A55BE16845")!
    private static let defaultsKey = "googleDeveloperGrantConnection"

    public private(set) var reading: GoogleDeveloperGrant?
    public private(set) var failure: GoogleDeveloperGrant.Failure?
    public private(set) var candidate: GoogleDeveloperGrant?
    public private(set) var verificationFailure: GoogleDeveloperGrant.Failure?
    public private(set) var isReading = false
    public private(set) var isVerifying = false
    public private(set) var isDisconnecting = false
    public var account: GoogleDeveloperGrant.Account? { connection?.account }
    public var nextAllowedRead: Date? { [retryFailure?.retryAt, poll.nextUserRead].compactMap { $0 }.max() }

    private var connection: Connection?
    private var candidateIndex: Int?
    private var isManaging = false
    private var poll = GoogleDeveloperGrantPoll()
    private var retryFailure: GoogleDeveloperGrant.Failure?
    private var operation = UUID()
    private var page = UUID()
    private var pendingPage: WKNavigation?
    private var pageWaiter: ClaudeMonthlyCreditEvaluation?
    private var evaluation: ClaudeMonthlyCreditEvaluation?
    private var pageFailure: GoogleDeveloperGrant.Failure?
    @ObservationIgnored private var browser: WKWebView?
    @ObservationIgnored private var automaticRefresh: Task<Void, Never>?

    private override init() {
        if !TestHost.isActive, let data = CredentialStore.preferences.data(forKey: Self.defaultsKey) {
            connection = try? JSONDecoder().decode(Connection.self, from: data)
        }
        super.init()
    }

    public var webView: WKWebView {
        if let browser { return browser }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = TestHost.isActive ? .nonPersistent() : WKWebsiteDataStore(forIdentifier: Self.profile)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        browser = view
        return view
    }

    public func beginManaging() {
        guard !TestHost.isActive, !isDisconnecting else { return }
        cancelRead()
        isManaging = true
        verificationFailure = nil
        reading = nil
        failure = nil
        poll = GoogleDeveloperGrantPoll()
        openBenefits(at: connection?.index)
    }

    public func endManaging() {
        guard isManaging else { return }
        isManaging = false
        cancelRead()
        candidate = nil
        verificationFailure = nil
    }

    public func openBenefits() {
        openBenefits(at: nil)
    }

    private func openBenefits(at index: Int?) {
        guard isManaging, !isVerifying else { return }
        if let retryFailure, let retryAt = retryFailure.retryAt, retryAt > Date() {
            verificationFailure = retryFailure
            return
        }
        verificationFailure = nil
        navigate(to: Self.benefitsURL(index: index))
    }

    public func verify() async {
        guard isManaging, !isVerifying else { return }
        candidate = nil
        verificationFailure = nil
        if let retryFailure, let retryAt = retryFailure.retryAt, retryAt > Date() {
            verificationFailure = retryFailure
            return
        }
        guard !webView.isLoading, let index = Self.accountIndex(webView.url) else {
            verificationFailure = .signIn
            return
        }
        let captured = operation
        isVerifying = true
        let result = await loadAndRead(index: index, expected: nil)
        guard captured == operation else { return }
        isVerifying = false
        guard !Task.isCancelled else { return }
        rememberRetry(result)
        switch result {
        case .success(let grant):
            candidate = grant
            candidateIndex = index
        case .failure(let failure): verificationFailure = failure
        }
    }

    public func connect() -> Bool {
        guard isManaging, let candidate, let candidateIndex, candidate.expiresAt > Date(),
              !webView.isLoading, Self.accountIndex(webView.url) == candidateIndex else { return false }
        let next = Connection(account: candidate.account, index: candidateIndex)
        guard let data = try? JSONEncoder().encode(next) else { return false }
        CredentialStore.preferences.set(data, forKey: Self.defaultsKey)
        connection = next
        reading = candidate
        failure = nil
        poll.recordRead(force: false, now: Date())
        return true
    }

    public func disconnect() async {
        guard !TestHost.isActive, !isDisconnecting else { return }
        isDisconnecting = true
        cancelAutomaticRefresh()
        endManaging()
        cancelRead()
        connection = nil
        reading = nil
        failure = nil
        poll = GoogleDeveloperGrantPoll()
        CredentialStore.preferences.removeObject(forKey: Self.defaultsKey)
        browser?.loadHTMLString("", baseURL: nil)
        await WKWebsiteDataStore(forIdentifier: Self.profile).removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        isDisconnecting = false
    }

    public func scheduleRefresh() {
        guard automaticRefresh == nil, account != nil, !CredentialStore.hiddenProviders.contains(.gemini) else { return }
        automaticRefresh = Task { [weak self] in
            guard let self else { return }
            await self.refresh()
            if !Task.isCancelled { self.automaticRefresh = nil }
        }
    }

    public func applyMonitoringPreference() {
        if CredentialStore.hiddenProviders.contains(.gemini) {
            cancelAutomaticRefresh()
            if isReading { cancelRead() }
            reading = nil
            failure = nil
            poll = GoogleDeveloperGrantPoll()
        } else {
            scheduleRefresh()
        }
    }

    private func cancelAutomaticRefresh() {
        automaticRefresh?.cancel()
        automaticRefresh = nil
    }

    public func refresh(force: Bool = false) async {
        guard let connection, !isReading, !isManaging, !isDisconnecting, !Task.isCancelled,
              !CredentialStore.hiddenProviders.contains(.gemini) else { return }
        let now = Date()
        if let retryFailure, let retryAt = retryFailure.retryAt, retryAt > now {
            failure = retryFailure
            return
        }
        guard poll.allowsRead(force: force, now: now) else { return }
        let captured = operation
        isReading = true
        let result = await loadAndRead(index: connection.index, expected: connection.account)
        guard captured == operation else { return }
        isReading = false
        guard !Task.isCancelled, !CredentialStore.hiddenProviders.contains(.gemini) else { return }
        rememberRetry(result)
        poll.recordRead(force: force, now: Date())
        switch result {
        case .success(let grant):
            reading = grant
            failure = nil
        case .failure(let failure):
            if !failure.keepsLastReading { reading = nil }
            self.failure = failure
        }
    }

    private func loadAndRead(index: Int, expected: GoogleDeveloperGrant.Account?) async
        -> Result<GoogleDeveloperGrant, GoogleDeveloperGrant.Failure> {
        let captured = operation
        let waiter = ClaudeMonthlyCreditEvaluation()
        pageWaiter = waiter
        let loaded = await waiter.value(waitForTimeout: { try await Task.sleep(for: .seconds(12)) }) { _ in
            self.navigate(to: Self.benefitsURL(index: index))
        }
        guard captured == operation, !Task.isCancelled else { return .failure(.timedOut) }
        pageWaiter = nil
        guard loaded != nil else {
            pendingPage = nil
            browser?.stopLoading()
            return .failure(.timedOut)
        }
        if let pageFailure { return .failure(pageFailure) }
        guard loaded == "loaded" else { return .failure(.signIn) }
        guard let pageIndex = Self.accountIndex(webView.url) else { return .failure(.signIn) }
        guard pageIndex == index else { return .failure(.wrongAccount) }
        guard expected == nil || !CredentialStore.hiddenProviders.contains(.gemini) else { return .failure(.timedOut) }
        let document = page
        let result = await read(index: index, expected: expected)
        return document == page ? result : .failure(.wrongAccount)
    }

    private func rememberRetry(_ result: Result<GoogleDeveloperGrant, GoogleDeveloperGrant.Failure>) {
        if case .failure(let failure) = result, failure.retryAt != nil { retryFailure = failure }
    }

    private func cancelRead() {
        operation = UUID()
        pendingPage = nil
        pageWaiter?.finish(nil)
        pageWaiter = nil
        evaluation?.finish(nil)
        evaluation = nil
        browser?.stopLoading()
        isReading = false
        isVerifying = false
    }

    private func navigate(to url: URL) {
        pageFailure = nil
        pendingPage = webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    private static func benefitsURL(index: Int?) -> URL {
        guard let index else { return benefits }
        return benefits.appending(queryItems: [URLQueryItem(name: "authuser", value: String(index))])
    }

    static func accountIndex(_ url: URL?) -> Int? {
        guard let url, url.scheme == "https", url.host == benefits.host,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let selection = query.filter { $0.name == "authuser" }
        guard selection.count <= 1 else { return nil }
        let path = url.pathComponents
        if path == ["/", "benefits"] {
            return selection.isEmpty ? 0 : selection.first.flatMap { $0.value }.flatMap(index)
        }
        if path.count == 4, path[1] == "u", path[3] == "benefits", let value = index(path[2]),
           selection.isEmpty || selection.first.flatMap({ $0.value }).flatMap(index) == value { return value }
        return nil
    }

    private static func index(_ string: String) -> Int? {
        guard !string.isEmpty, string.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(string)
    }

    public func webView(_ view: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        page = UUID()
        candidate = nil
        pageFailure = nil
        if navigation !== pendingPage { pageWaiter?.finish("replaced") }
    }

    public func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, Self.accountIndex(response.response.url) != nil,
           let http = response.response as? HTTPURLResponse {
            pageFailure = GoogleDeveloperGrant.Failure.http(
                http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"), now: Date())
            if let pageFailure, pageFailure.retryAt != nil { retryFailure = pageFailure }
        }
        return .allow
    }

    public func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation === pendingPage { pageWaiter?.finish("loaded") }
    }

    public func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation)
    }

    public func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation)
    }

    private func navigationFailed(_ navigation: WKNavigation?) {
        guard navigation === pendingPage else { return }
        pageFailure = .offline
        pageWaiter?.finish("failed")
    }

    private func read(index: Int, expected: GoogleDeveloperGrant.Account?) async
        -> Result<GoogleDeveloperGrant, GoogleDeveloperGrant.Failure> {
        let current = operation
        let evaluation = ClaudeMonthlyCreditEvaluation()
        self.evaluation = evaluation
        let arguments: [String: Any] = ["accountIndex": index, "expectedEmail": expected?.email ?? ""]
        let text = await evaluation.value(waitForTimeout: { try await Task.sleep(for: .seconds(10)) }) { complete in
            self.webView.callAsyncJavaScript(Self.request, arguments: arguments, in: nil, in: .defaultClient) { result in
                let payload = (try? result.get()) as? String
                Task { @MainActor in complete(payload) }
            }
        }
        guard current == operation else { return .failure(.timedOut) }
        self.evaluation = nil
        guard let text else { return .failure(.timedOut) }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(text.utf8)) else { return .failure(.invalid) }
        switch reply.failure {
        case "signIn": return .failure(.signIn)
        case "wrongAccount": return .failure(.wrongAccount)
        case "offline": return .failure(.offline)
        case "timedOut": return .failure(.timedOut)
        case nil: break
        default: return .failure(.invalid)
        }
        guard let status = reply.status else { return .failure(.invalid) }
        let now = Date()
        if let failure = GoogleDeveloperGrant.Failure.http(status, retryAfter: reply.retryAfter, now: now) {
            return .failure(failure)
        }
        guard let body = reply.body, let email = reply.email else { return .failure(.invalid) }
        do throws(GoogleDeveloperGrant.Failure) {
            return .success(try GoogleDeveloperGrant.decode(body, email: email, expected: expected, now: now))
        } catch {
            return .failure(error)
        }
    }

    // The selected Benefits document supplies the token. Cookies and the
    // token stay in the isolated WebKit profile and never cross the bridge.
    private static let request = #"""
    const send = (fields) => JSON.stringify(fields);
    const origin = "https://me.developers.google.com";
    if (location.origin !== origin) return send({failure: "signIn"});
    const field = (script, key) => {
      const match = script.match(new RegExp('"' + key + '":\\s*("(?:[^"\\\\]|\\\\.)*")'));
      return match ? JSON.parse(match[1]) : "";
    };
    const script = [...document.scripts].find((script) =>
      script.text.includes("WIZ_global_data") && script.text.includes('"SNlM0e"'));
    const token = field(script?.text || "", "SNlM0e");
    const email = field(script?.text || "", "oPEP7c");
    if (!token || !/^[^\s@]+@[^\s@]+$/.test(email) || email.length > 254) return send({failure: "signIn"});
    if (expectedEmail && email !== expectedEmail) return send({failure: "wrongAccount"});
    const endpoint = new URL("/_/GoogleDeveloperProfile/data/batchexecute", origin);
    endpoint.search = new URLSearchParams({
      rpcids: "Ro0AYc", "source-path": "/benefits", hl: "en", authuser: String(accountIndex), rt: "c",
    });
    const body = new URLSearchParams({"f.req": JSON.stringify([[["Ro0AYc", "[]", null, "generic"]]]), at: token});
    const abort = new AbortController();
    const timer = setTimeout(() => abort.abort(), 8000);
    try {
      const response = await fetch(endpoint, {
        method: "POST", body, credentials: "same-origin", redirect: "manual", cache: "no-store",
        referrer: origin + "/benefits", signal: abort.signal,
      });
      if (response.type === "opaqueredirect") return send({failure: "signIn"});
      const result = {status: response.status, retryAfter: response.headers.get("Retry-After")};
      if (response.status === 200) {
        const body = await response.text();
        if (body.length > 1000000) return send({failure: "invalid"});
        result.body = body;
        result.email = email;
      }
      return send(result);
    } catch (error) {
      return send({failure: abort.signal.aborted ? "timedOut" : "offline"});
    } finally {
      clearTimeout(timer);
    }
    """#
}
