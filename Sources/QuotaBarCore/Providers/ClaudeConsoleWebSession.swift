import Foundation
import WebKit

/// The Console sign-in lives in an app-owned WebKit profile. Swift receives
/// only the status, Retry-After and successful JSON needed for the billing read.
@MainActor
final class ClaudeConsoleWebSession: NSObject, WKNavigationDelegate {
    private static let origin = URL(string: "https://platform.claude.com")!
    private static let profile = UUID(uuidString: "A2A8A23F-5355-4350-B545-83BF0F1410EA")!

    private(set) lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.profile)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        return view
    }()

    private var pageWaiter: ClaudeMonthlyCreditEvaluation?
    private var navigationID = UUID()
    private var readGeneration = UUID()
    private var navigationFailure: UnavailableReason?
    private var isSigningIn = false

    func openSignIn() {
        guard !TestHost.isActive else { return }
        isSigningIn = true
        if !isOnConsole || navigationFailure != nil { loadConsole() }
    }

    func reloadSignIn() {
        guard !TestHost.isActive, isSigningIn else { return }
        loadConsole()
    }

    func closeSignIn() {
        isSigningIn = false
        if webView.isLoading && !isOnConsole { webView.stopLoading() }
    }

    func invalidatePendingReads() {
        readGeneration = UUID()
        pageWaiter?.finish(nil)
    }

    func clearSignIn() async {
        guard !TestHost.isActive else { return }
        isSigningIn = false
        webView.stopLoading()
        _ = webView.loadHTMLString("", baseURL: nil)
        await webView.configuration.websiteDataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    private var isOnConsole: Bool {
        guard let url = webView.url else { return false }
        return Self.isConsoleURL(url)
    }

    nonisolated static func isConsoleURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "platform.claude.com" && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil
    }

    private func loadConsole() {
        navigationFailure = nil
        webView.load(URLRequest(url: Self.origin))
    }

    private func waitForConsole() async -> UnavailableReason? {
        if !webView.isLoading && isOnConsole && navigationFailure == nil { return nil }
        if !isSigningIn && !webView.isLoading { loadConsole() }
        if webView.isLoading {
            let waiter = ClaudeMonthlyCreditEvaluation()
            pageWaiter = waiter
            _ = await waiter.value(waitForTimeout: { try await Task.sleep(for: .seconds(5)) }) { _ in }
            pageWaiter = nil
        }
        if let navigationFailure { return navigationFailure }
        if webView.isLoading { return .timedOut }
        return isOnConsole ? nil : .credentialRejected
    }

    func request(_ resource: ClaudeConsoleAPI.Resource, onPage: UUID?) async -> ClaudeConsoleAPI.Response {
        guard !TestHost.isActive else { return .init(wire: .failure(.notConfigured)) }
        let started = readGeneration
        if let onPage, onPage != navigationID || !isOnConsole || webView.isLoading {
            return .init(wire: .failure(navigationFailure ?? (isOnConsole ? .timedOut : .credentialRejected)))
        }
        if let failure = await waitForConsole() { return .init(wire: .failure(failure)) }
        guard started == readGeneration else { return .init(wire: .failure(.notConfigured)) }
        let page = navigationID
        let text = await ClaudeMonthlyCreditEvaluation().value(
            waitForTimeout: { try await Task.sleep(for: .seconds(9)) }
        ) { complete in
            self.webView.callAsyncJavaScript(Self.get, arguments: ["path": resource.path], in: nil, in: .defaultClient) { result in
                let value = (try? result.get()) as? String
                Task { @MainActor in complete(value) }
            }
        }
        guard page == navigationID, isOnConsole, !webView.isLoading else {
            return .init(wire: .failure(navigationFailure ?? (isOnConsole ? .timedOut : .credentialRejected)))
        }
        if text == "timeout" { return .init(wire: .failure(.timedOut)) }
        return .init(wire: OpenDesignWebSession.result(fromProjection: text), page: page)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        // Background redirects to a sign-in origin require the visible flow.
        if action.targetFrame?.isMainFrame == true && !Self.isConsoleURL(url) && !isSigningIn && url.absoluteString != "about:blank" {
            navigationFailure = .credentialRejected
            pageWaiter?.finish(nil)
            decisionHandler(.cancel)
        } else if url.scheme == "https" || url.absoluteString == "about:blank" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationID = UUID()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationFailure = nil
        pageWaiter?.finish(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }

    private func navigationFailed(_ error: Error) {
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == URLError.cancelled.rawValue { return }
        navigationFailure = .offline
        pageWaiter?.finish(nil)
    }

    private static let get = #"""
    const origin = 'https://platform.claude.com';
    if (location.origin !== origin ||
        !/^\/api\/organizations(?:\/[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\/prepaid\/credits)?$/.test(path)) {
      return JSON.stringify({status: 0});
    }
    const target = new URL(path, origin);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 7000);
    try {
      const response = await fetch(target, {method: 'GET', credentials: 'same-origin', redirect: 'manual',
        cache: 'no-store', headers: {Accept: 'application/json'}, signal: controller.signal});
      if (response.type === 'opaqueredirect') return JSON.stringify({status: 401});
      if (response.url !== target.href) return JSON.stringify({status: 0});
      return JSON.stringify({status: response.status, retryAfter: response.headers.get('Retry-After'),
        body: response.status === 200 ? await response.text() : ''});
    } catch (error) {
      if (error?.name === 'AbortError') return 'timeout';
      return JSON.stringify({transport: true});
    } finally { clearTimeout(timer); }
    """#
}
