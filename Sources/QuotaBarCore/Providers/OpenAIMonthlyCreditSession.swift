import Foundation
import Observation
import WebKit

public enum OpenAIMonthlyCreditStatus: Sendable, Equatable {
    case awaitingBilling, noCurrentGrant, grantsSpent, readFailed

    public var label: String {
        switch self {
        case .awaitingBilling: "Waiting for billing"
        case .noCurrentGrant: "No current monthly grant"
        case .grantsSpent: "All grants used"
        case .readFailed: "Billing read failed"
        }
    }

    public var detail: String {
        switch self {
        case .awaitingBilling: "Sign in and open Credit grants for the organisation that receives the monthly API benefit."
        case .noCurrentGrant: "No current monthly API grant matched the selected billing organisation. Check the organisation in Credit grants."
        case .grantsSpent: "Every credit grant listed for the selected billing organisation is used up, so $0.00 is left. Check the organisation in Credit grants if you expected a monthly grant."
        case .readFailed: "Open the billing connection and reload Credit grants to check the sign-in."
        }
    }
}

/// What one billing-session pass produced. `didRead` separates a valid reading
/// that found no current grant (clear the row) from a pass that never observed
/// the page (keep the last known grant).
public struct OpenAIMonthlyCreditRead: Sendable, Equatable {
    public let credit: OpenAIMonthlyCredit?
    public let didRead: Bool
    public let status: OpenAIMonthlyCreditStatus?

    public init(credit: OpenAIMonthlyCredit?, didRead: Bool, status: OpenAIMonthlyCreditStatus? = nil) {
        self.credit = credit
        self.didRead = didRead
        self.status = status
    }
}

/// An opt-in signed-in view of the OpenAI Platform billing page. The page
/// chooses the active organization and makes its own credit-grants request;
/// this session observes only that JSON response, then reloads the page at
/// most every five minutes. It never reads headers, cookies or a session
/// token, and it never writes anything to the account.
@MainActor
@Observable
public final class OpenAIMonthlyCreditSession: NSObject, WKScriptMessageHandler {
    public static let shared = OpenAIMonthlyCreditSession()
    private static let preferenceKey = "openai.monthlyCredit.webSessionEnabled"
    static let billingURL = URL(string:
        "https://platform.openai.com/settings/organization/billing/credit-grants")!
    public private(set) var webView: WKWebView!
    private var state = OpenAIMonthlyCreditSessionState()
    private var pendingRead: ClaudeMonthlyCreditEvaluation?
    private var pendingCompletion: (@MainActor @Sendable (String?) -> Void)?
    public var connectionGeneration: String? { isEnabled ? state.generation.uuidString : nil }
    public var isEnabled: Bool { CredentialStore.preferences.bool(forKey: Self.preferenceKey) }
    public var credit: OpenAIMonthlyCredit? { state.credit }
    public var status: OpenAIMonthlyCreditStatus? { state.status }

    private func reading(didRead: Bool) -> OpenAIMonthlyCreditRead {
        OpenAIMonthlyCreditRead(credit: credit, didRead: didRead, status: status)
    }

    private override init() {
        super.init()
        let content = WKUserContentController()
        // The page performs its normal authenticated request. Only the
        // credit-grant figures cross into Swift, never headers or cookies.
        content.addUserScript(WKUserScript(source: observerSource,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(self, name: "openAIMonthlyCredit")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = content
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
    }

    public func connect() {
        let connectionWasEnabled = isEnabled
        CredentialStore.preferences.set(true, forKey: Self.preferenceKey)
        let shouldLoad = state.openConnection(alreadyEnabled: connectionWasEnabled,
            hasPage: webView.url != nil)
        if !connectionWasEnabled { resetScripts() }
        if shouldLoad { loadBillingPage() }
    }

    public func disconnect() {
        CredentialStore.preferences.set(false, forKey: Self.preferenceKey)
        webView.stopLoading()
        reset()
        // WebKit owns the session data. Signing out on the Platform page uses
        // OpenAI's own logout flow; we never enumerate its cookies.
    }

    private var observerSource: String {
        Self.observer.replacingOccurrences(of: "__SESSION_GENERATION__", with: state.generation.uuidString)
    }

    private func loadBillingPage() {
        webView.load(URLRequest(url: Self.billingURL))
    }

    private func reset() {
        pendingCompletion?(nil)
        pendingCompletion = nil
        pendingRead?.finish(nil)
        pendingRead = nil
        state.reset()
        resetScripts()
    }

    private func resetScripts() {
        let content = webView.configuration.userContentController
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: observerSource,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    public func read(now: Date, expectedPeriodEnd: Date? = nil) async -> OpenAIMonthlyCreditRead {
        guard !TestHost.isActive, !Task.isCancelled, isEnabled else {
            return OpenAIMonthlyCreditRead(credit: nil, didRead: false)
        }
        state.setExpectedPeriodEnd(expectedPeriodEnd)
        state.expireCredit(now: now)
        // A page observation is a reading with its own time. Reuse it for the
        // same five minutes the platform connection uses, so a 120 s quota
        // loop does not reload a billing page every cycle.
        if let attemptedAt = state.attemptedAt, now.timeIntervalSince(attemptedAt) < 300 {
            return reading(didRead: state.hasObserved)
        }
        guard pendingRead == nil else {
            return reading(didRead: state.hasObserved)
        }
        // The first observation is the page's own request. Never reload over a
        // sign-in the user is still completing; only a page that has already
        // answered once is refreshed on a schedule.
        guard state.hasObserved else {
            if webView.url == nil { loadBillingPage() }
            return reading(didRead: false)
        }
        if webView.url == nil {
            loadBillingPage()
            return reading(didRead: true)
        }
        // Never reload over a sign-in the user is completing on another host.
        guard webView.url?.scheme == "https", webView.url?.host == "platform.openai.com" else {
            state.markRefreshFailed()
            return reading(didRead: true)
        }
        let generation = state.generation
        let evaluation = ClaudeMonthlyCreditEvaluation()
        pendingRead = evaluation
        defer { if pendingRead === evaluation { pendingRead = nil } }
        let payload = await evaluation.value { complete in
            self.pendingCompletion = complete
            self.webView.reload()
        }
        defer { pendingCompletion = nil }
        guard !Task.isCancelled, isEnabled, state.generation == generation else {
            return OpenAIMonthlyCreditRead(credit: nil, didRead: false)
        }
        let didRead = payload != nil || state.hasObserved
        state.completeRead(payload: payload, now: now)
        guard state.generation == generation else {
            return OpenAIMonthlyCreditRead(credit: nil, didRead: false)
        }
        return reading(didRead: didRead)
    }

    public func userContentController(_ userContentController: WKUserContentController,
                                      didReceive message: WKScriptMessage) {
        guard isEnabled, message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == "platform.openai.com",
              let body = message.body as? [String: String],
              body["generation"] == state.generation.uuidString,
              let payload = body["payload"] else { return }
        state.observe(payload: payload, now: Date())
        pendingCompletion?(payload)
        pendingCompletion = nil
    }

    /// The page's request shape is private and can change. Match the endpoint
    /// by its billing/credit path and project only the published grant
    /// figures, so nothing else from the billing payload is retained.
    private static let observer = #"""
    (() => {
      const generation = "__SESSION_GENERATION__";
      const send = (payload) => {
        try {
          window.webkit.messageHandlers.openAIMonthlyCredit.postMessage({generation, payload});
        } catch (_) {}
      };
      const project = (p) => {
        if (!p || typeof p !== 'object') return null;
        const list = (summary) => Array.isArray(summary?.grants) ? summary.grants
          : Array.isArray(summary?.grants?.data) ? summary.grants.data
          : summary?.object === 'credit_summary' && summary.grants == null ? [] : null;
        const grants = list(p) ?? list(p.credit_summary) ?? list(p.data) ?? list(p.summary);
        if (!grants) return null;
        const keep = (g) => ({
          grant_amount: g.grant_amount ?? g.amount ?? g.granted_amount,
          used_amount: g.used_amount ?? g.used,
          remaining_amount: g.remaining_amount ?? g.remaining ?? g.available_amount ?? g.available,
          effective_at: g.effective_at ?? g.effective ?? g.starts_at ?? g.start_at,
          expires_at: g.expires_at ?? g.expires ?? g.expiration ?? g.end_at,
          grant_type: g.grant_type, source: g.source, description: g.description,
          name: g.name, type: g.type
        });
        return JSON.stringify({grants: (grants || []).map(keep)});
      };
      const looksLikeCredit = (url) => {
        const parsed = new URL(url, location.href);
        return (parsed.origin === 'https://platform.openai.com' || parsed.origin === 'https://api.openai.com')
          && /credit/i.test(parsed.pathname) && /billing|grant/i.test(parsed.pathname);
      };
      const originalFetch = window.fetch;
      window.fetch = async function(...args) {
        const response = await originalFetch.apply(this, args);
        try {
          const url = response.url || (args[0] && args[0].url) || String(args[0] || '');
          if (response.ok && looksLikeCredit(url)) {
            const type = response.headers.get('content-type') || '';
            if (type.includes('json')) {
              const payload = project(await response.clone().json());
              if (payload) send(payload);
            }
          }
        } catch (_) {}
        return response;
      };
      const open = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url, ...rest) {
        this.addEventListener('load', () => {
          try {
            const responseURL = this.responseURL || String(url);
            if (this.status < 200 || this.status >= 300 || !looksLikeCredit(responseURL)) return;
            const type = this.getResponseHeader('content-type') || '';
            if (!type.includes('json')) return;
            const payload = project(JSON.parse(this.responseText));
            if (payload) send(payload);
          } catch (_) {}
        });
        return open.call(this, method, url, ...rest);
      };
    })();
    """#
}

/// The credit-grant read has its own freshness and connection lifetime. A
/// quota failure cannot make an old grant current after reconnection.
struct OpenAIMonthlyCreditSessionState {
    private(set) var generation = UUID()
    var credit: OpenAIMonthlyCredit?
    var attemptedAt: Date?
    var hasObserved = false
    var expectedPeriodEnd: Date?
    var lastPayload: String?
    private var didFail = false
    /// The last valid summary listed grants and every one was used up. Cleared by
    /// any later summary that does not say so.
    private var grantsSpent = false

    var status: OpenAIMonthlyCreditStatus? {
        guard credit == nil else { return nil }
        if didFail { return .readFailed }
        guard hasObserved else { return .awaitingBilling }
        return grantsSpent ? .grantsSpent : .noCurrentGrant
    }

    mutating func reset() { self = Self() }

    /// Opening an enabled connection is inspection, not reconnection.
    mutating func openConnection(alreadyEnabled: Bool, hasPage: Bool) -> Bool {
        if !alreadyEnabled { reset() }
        return !alreadyEnabled || !hasPage
    }

    mutating func markRefreshFailed() {
        didFail = true
        credit?.refreshFailed = true
    }

    mutating func expireCredit(now: Date) {
        if let end = credit?.periodEnd, end <= now { credit = nil }
    }

    /// The subscription cycle end arrives shortly after the page's first
    /// observation. Re-decode the last payload when it changes so a grant seen
    /// before the date is not lost until the next reload.
    mutating func setExpectedPeriodEnd(_ value: Date?) {
        // A failed subscription lookup is not evidence that the cycle end
        // changed. Keep the last known date so a transient metadata failure
        // cannot turn an unlabelled, already-measured grant into "no grant".
        guard let value else { return }
        guard expectedPeriodEnd != value else { return }
        expectedPeriodEnd = value
        // A replay is not a new billing response: it cannot make a failed refresh
        // current again, so it leaves the failure in place.
        if let lastPayload { apply(payload: lastPayload, now: Date(), isReplay: true) }
    }

    mutating func observe(payload: String, now: Date) {
        hasObserved = true
        attemptedAt = now
        lastPayload = payload
        apply(payload: payload, now: now)
    }

    mutating func completeRead(payload: String?, now: Date) {
        attemptedAt = now
        guard let payload else {
            markRefreshFailed()
            return
        }
        lastPayload = payload
        apply(payload: payload, now: now)
    }

    private mutating func apply(payload: String, now: Date, isReplay: Bool = false) {
        guard let data = payload.data(using: .utf8) else {
            markRefreshFailed()
            return
        }
        do {
            // A valid summary with no current monthly grant means the grant is
            // gone or expired: clear the row rather than keep a figure the
            // vendor no longer publishes.
            credit = try OpenAIMonthlyCredit.decode(data, now: now,
                expectedPeriodEnd: expectedPeriodEnd)
            grantsSpent = credit == nil && OpenAIMonthlyCredit.allGrantsUsed(in: data)
            if !isReplay { didFail = false }
            // A replay under a failed refresh keeps the credit it finds marked stale.
            if isReplay && didFail { credit?.refreshFailed = true }
        } catch {
            markRefreshFailed()
        }
    }
}
