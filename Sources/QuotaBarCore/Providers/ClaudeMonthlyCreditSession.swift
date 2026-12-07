import Foundation
import WebKit

/// An opt-in Claude web session owned by WebKit. No cookie/token extraction,
/// credential copying, or organisation-link mutation. The billing component
/// selects the active organisation and publishes its own GET query; we observe
/// only that response, then refresh the same query at most every five minutes.
@MainActor
public final class ClaudeMonthlyCreditSession: NSObject, WKScriptMessageHandler {
    public static let shared = ClaudeMonthlyCreditSession()
    private static let preferenceKey = "claude.monthlyCredit.webSessionEnabled"
    public private(set) var webView: WKWebView!
    private var state = ClaudeMonthlyCreditSessionState()
    private var pendingRead: ClaudeMonthlyCreditEvaluation?
    public var connectionGeneration: String? { isEnabled ? state.generation.uuidString : nil }
    public var isEnabled: Bool { CredentialStore.preferences.bool(forKey: Self.preferenceKey) }

    private override init() {
        super.init()
        let content = WKUserContentController()
        // The web page performs its normal authenticated request. Only the
        // monthly entitlement fields cross into Swift, never headers/cookies.
        content.addUserScript(WKUserScript(source: observerSource,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(self, name: "monthlyCredit")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = content
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
    }

    public func connect() {
        let connectionWasEnabled = isEnabled
        CredentialStore.preferences.set(true, forKey: Self.preferenceKey)
        let shouldLoad = state.openConnection(alreadyEnabled: connectionWasEnabled, hasPage: webView.url != nil)
        if !connectionWasEnabled { resetScripts() }
        if shouldLoad {
            webView.load(URLRequest(url: URL(string: "https://claude.ai/settings/billing")!))
        }
    }

    public func disconnect() {
        CredentialStore.preferences.set(false, forKey: Self.preferenceKey)
        webView.stopLoading()
        reset()
        // WebKit owns the session data. Signing out in the connection window
        // uses Claude's own logout flow; we never enumerate its cookies.
    }

    private var observerSource: String {
        Self.observer.replacingOccurrences(of: "__SESSION_GENERATION__", with: state.generation.uuidString)
    }

    private func reset() {
        pendingRead?.finish(nil)
        pendingRead = nil
        // A row already waiting on the old read still gets that read's
        // result, which `performRead` turns into nil once disabled; new rows
        // start afresh.
        sharedRead = CoalescedRead()
        state.reset()
        resetScripts()
    }

    private func resetScripts() {
        let content = webView.configuration.userContentController
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: observerSource,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// The OAuth-row identity of the credit on screen: the account verified to
    /// have published it, paired with the organisation its billing query
    /// names. Read by Settings to say why the credit is drawn under no row.
    public var webIdentities: Set<String>? { isEnabled ? state.webIdentities : nil }

    /// What the Wallet may draw from this session: "Signed out" when claude.ai
    /// said no one is signed in, otherwise only a credit that carries the
    /// identity this session currently vouches for (`ClaudeWebStatus`).
    public var webStatus: ClaudeWebStatus {
        guard isEnabled else { return .notTracked }
        return state.signedOut == true
            ? .signedOut
            : .signedIn(identities: state.webIdentities, acceptedAfter: state.credibleAfter)
    }

    private var sharedRead = CoalescedRead<ClaudeMonthlyCredit?>()

    /// Every Claude row asks for the credit in the same poll. A row that asks
    /// while a read is in flight waits for that read's result rather than
    /// taking the cached credit, so two rows can never be handed different
    /// observations (one the old account's, one the new) in one poll.
    public func read(now: Date) async -> ClaudeMonthlyCredit? {
        guard !TestHost.isActive, !Task.isCancelled, isEnabled else { return nil }
        // The connection this read was asked for. The shared read runs in a
        // task queued after this check, so a Disconnect can land in between.
        let generation = state.generation
        return await sharedRead.run { await self.performRead(now: now, generation: generation) }
    }

    /// Called on every popover load and refresh. Checks the sign-in through
    /// the shared read when its cadence allows, whatever the verdict
    /// (including the unknown one after a relaunch), so the line reflects the
    /// session even when no Claude quota poll reaches this session (a locked
    /// vault, discovery failing). A hidden Claude is not read at all.
    public func recheckSignInIfDue(now: Date) {
        guard !TestHost.isActive, isEnabled, !CredentialStore.hiddenProviders.contains(.claude),
              state.accountCheckDue(now: now) else { return }
        Task { _ = await read(now: now) }
    }

    private func performRead(now: Date, generation: UUID) async -> ClaudeMonthlyCredit? {
        // Checked again where the work starts, before any WebKit request.
        guard isEnabled, state.isCurrent(generation) else { return nil }
        _ = await readCredit(now: now)
        guard !Task.isCancelled else { return nil }
        return lastRead()
    }

    /// The credit from the last read that completed, with its identity, and
    /// without starting a read. A row whose wait for an in-flight read runs
    /// out takes this instead of dropping the line for a poll.
    public func lastRead() -> ClaudeMonthlyCredit? {
        guard !TestHost.isActive, isEnabled else { return nil }
        // Credit and identity are taken from the state at one instant, with
        // no suspension between, so they describe the same read.
        guard var credit = state.credit else { return nil }
        credit.webIdentities = state.webIdentities
        return credit
    }

    private func readCredit(now: Date) async -> ClaudeMonthlyCredit? {
        // One step per read, chosen once: a billing query that arrives while
        // the account check runs waits for the next poll, so the two requests
        // never stack inside one row's enrichment deadline.
        let onClaudePage = !webView.isLoading && webView.url?.scheme == "https" && webView.url?.host == "claude.ai"
        let query: String
        switch state.nextStep(now: now, onClaudePage: onClaudePage, pageLoaded: webView.url != nil,
                              readInFlight: pendingRead != nil) {
        case .cached:
            return state.credit
        case .loadPage:
            // Loading is not a read: the next poll asks who is signed in.
            webView.load(URLRequest(url: URL(string: "https://claude.ai/settings/billing")!))
            return state.credit
        case .accountCheck:
            state.noteAccountCheck(at: now)
            // Disconnected, reconnected or cancelled while it ran: nil.
            guard await checkAccount() else { return nil }
            return state.credit
        case .billing(let billingQuery):
            query = billingQuery
        }
        state.attemptedAt = now
        guard webView.url?.scheme == "https", webView.url?.host == "claude.ai" else {
            state.credit?.refreshFailed = true
            return state.credit
        }
        let generation = state.generation
        // The bracketed read asks the account too.
        state.noteAccountCheck(at: now)
        let evaluation = ClaudeMonthlyCreditEvaluation()
        pendingRead = evaluation
        defer { if pendingRead === evaluation { pendingRead = nil } }
        let text = await evaluation.value { complete in
            self.webView.callAsyncJavaScript(Self.refreshQuery,
                arguments: ["query": query], in: nil, in: .page) { result in
                    let text: String?
                    if case .success(let value) = result { text = value as? String }
                    else { text = nil }
                    // Only the Sendable projection crosses to the actor, not
                    // WebKit's Result<Any, Error> on older SDK annotations.
                    Task { @MainActor in complete(text) }
                }
        }
        guard !Task.isCancelled, isEnabled else { return nil }
        state.completeRead(text: text, query: query, generation: generation, now: now)
        guard state.generation == generation else { return nil }
        return state.credit
    }

    /// False when the connection was disabled, replaced or the task cancelled
    /// while the check ran; the caller then stops rather than read on.
    private func checkAccount() async -> Bool {
        let generation = state.generation
        let evaluation = ClaudeMonthlyCreditEvaluation()
        pendingRead = evaluation
        defer { if pendingRead === evaluation { pendingRead = nil } }
        let text = await evaluation.value { complete in
            self.webView.callAsyncJavaScript(Self.accountQuery, arguments: [:], in: nil, in: .page) { result in
                let text: String?
                if case .success(let value) = result { text = value as? String }
                else { text = nil }
                Task { @MainActor in complete(text) }
            }
        }
        guard !Task.isCancelled, isEnabled, state.generation == generation else { return false }
        state.recordAccountCheck(text)
        return true
    }

    /// The signed-in account alone, projected to its UUID; `{signedOut:true}`
    /// only when claude.ai itself says the session is not authenticated: a
    /// 401, or a 403 whose JSON error is an `authentication_error` or names
    /// `account_session_invalid`. A firewall page, a malformed body, another
    /// denial or a failed request is no answer.
    private static let accountQuery = #"""
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 4000);
    try {
      const r = await fetch('/api/account', {credentials: 'same-origin', signal: controller.signal});
      if (r.status === 401) return JSON.stringify({signedOut: true});
      if (r.status === 403) {
        let e = null;
        try { const p = await r.json(); e = p && p.error; } catch (_) {}
        const ended = !!e && (e.type === 'authentication_error'
          || (!!e.details && e.details.error_code === 'account_session_invalid'));
        return JSON.stringify(ended ? {signedOut: true} : {});
      }
      if (!r.ok) return JSON.stringify({});
      const p = await r.json();
      const a = (p && p.account) || p || {};
      return JSON.stringify(typeof a.uuid === 'string' ? {uuid: a.uuid} : {});
    } catch (_) {
      return JSON.stringify({});
    } finally { clearTimeout(timer); }
    """#

    // One page evaluation reads the signed-in account, then billing, then the
    // account again. The credit is attributed to an account only when both
    // account reads agree, so a sign-in change during the read cannot pass
    // one account's credit off as another's. The account is projected to its
    // UUID (no email, name or cookie). JavaScript aborts its own fetches; the
    // native gate also handles a hung WebKit process.
    private static let refreshQuery = #"""
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 4000);
    const who = async () => {
      try {
        const r = await fetch('/api/account', {credentials: 'same-origin', signal: controller.signal});
        if (r.status === 401) return {signedOut: true};
        if (r.status === 403) {
          // Only claude.ai's own "not authenticated" error is a sign-out.
          let e = null;
          try { const p = await r.json(); e = p && p.error; } catch (_) {}
          const ended = !!e && (e.type === 'authentication_error'
            || (!!e.details && e.details.error_code === 'account_session_invalid'));
          return ended ? {signedOut: true} : null;
        }
        if (!r.ok) return null;
        const p = await r.json();
        const a = (p && p.account) || p || {};
        return typeof a.uuid === 'string' ? {uuid: a.uuid} : null;
      } catch (_) { return null; }
    };
    try {
      const before = await who();
      let billing;
      try {
        // Marked as FrugalBar's own, so the passive observer below does not
        // report it as the page's fetch and clear the verification this
        // read is about to establish.
        const r = await fetch(query, {credentials: 'same-origin', signal: controller.signal, frugalbarOwnRead: true});
        if (!r.ok) billing = {_retryAfter: r.headers.get('Retry-After') || ''};
        else {
          const p = await r.json();
          billing = {status:p.status,monthly_credit_usd:p.monthly_credit_usd,
            next_grant_at:p.next_grant_at,grant_due:p.grant_due,grants_held_reason:p.grants_held_reason};
        }
      } catch (_) { billing = {_failed: true}; }
      const after = await who();
      return JSON.stringify({before, after, billing});
    } finally { clearTimeout(timer); }
    """#

    public func userContentController(_ userContentController: WKUserContentController,
                                      didReceive message: WKScriptMessage) {
        guard isEnabled, message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == "claude.ai",
              let body = message.body as? [String: String],
              body["generation"] == state.generation.uuidString,
              let path = body["query"], let url = URL(string: "https://claude.ai" + path),
              url.host == "claude.ai", url.path == "/api/quirky-lollipop/link-state",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.queryItems?.contains(where: { $0.name == "include_candidates" && $0.value == "false" }) == true,
              let text = body["payload"] else { return }
        state.observe(text: text, query: path, retryAfter: body["retryAfter"], now: Date())
    }

    private static let observer = #"""
    (() => {
      const generation = "__SESSION_GENERATION__";
      const original = window.fetch;
      window.fetch = async function(...args) {
        const response = await original.apply(this, args);
        if (args[1] && args[1].frugalbarOwnRead === true) return response;
        try {
          const u = new URL(response.url);
          if (u.origin === 'https://claude.ai' && u.pathname === '/api/quirky-lollipop/link-state'
              && u.searchParams.get('include_candidates') === 'false') {
            if (response.ok) {
              const p = await response.clone().json();
              const payload = JSON.stringify({status: p.status, monthly_credit_usd: p.monthly_credit_usd,
                next_grant_at: p.next_grant_at, grant_due: p.grant_due, grants_held_reason: p.grants_held_reason});
              window.webkit.messageHandlers.monthlyCredit.postMessage({generation, query: u.pathname + u.search, payload});
            } else {
              window.webkit.messageHandlers.monthlyCredit.postMessage({generation, query: u.pathname + u.search, payload: '{"_failed":true}', retryAfter: response.headers.get('Retry-After') || ''});
            }
          }
        } catch (_) {}
        return response;
      };
    })();
    """#
}

/// The entitlement has its own freshness and connection lifetime. A quota
/// failure cannot make an old billing completion current after reconnection.
struct ClaudeMonthlyCreditSessionState {
    private(set) var generation = UUID()
    var query: String?
    var credit: ClaudeMonthlyCredit?
    var attemptedAt: Date?
    var retryNotBefore: Date?
    /// The account verified to have published `credit`: both account reads
    /// around the billing read that produced it named this account.
    private(set) var verifiedAccount: String?
    /// A credit arrived through the page's own fetch, with no account read
    /// around it; the next read verifies it without waiting out the throttle.
    private(set) var verificationPending = false
    /// What claude.ai last told FrugalBar's own account reads: true when one
    /// answered that no one is signed in, false when one named an account. Nil
    /// until such a read answered; a read that got no answer leaves it as it
    /// was, because silence is not a sign-out.
    ///
    /// Only FrugalBar's own reads (`accountQuery`, `refreshQuery`) set it. They
    /// run one at a time (`pendingRead`), so the order they finish is the order
    /// they asked, and nothing else needs ordering. The page's own billing
    /// traffic never sets it: an earlier design ordered both sources by
    /// timestamps and then by a page sequence, and every scheme could be
    /// reversed (a slow message bridge, a wall-clock step, a navigation). A
    /// billing answer only asks for a fresh account check (`observe`).
    private(set) var signedOut: Bool?

    /// When the last account check started. One cadence gates both checks:
    /// at most once a minute, so a sign-in in Settings clears "Signed out" even
    /// while billing reads are throttled or backing off (the account endpoint
    /// is not the billing one). A clock that stepped back allows a check rather
    /// than parking the cadence until it catches up.
    private(set) var accountCheckedAt: Date?

    func accountCheckAllowed(now: Date, interval: TimeInterval = 60) -> Bool {
        guard let accountCheckedAt else { return true }
        return now < accountCheckedAt || now.timeIntervalSince(accountCheckedAt) >= interval
    }

    /// An account check that runs ahead of the billing throttle and any
    /// billing `Retry-After`, which apply to billing, not to the account
    /// endpoint. Once a minute while signed out, so a sign-in clears the line;
    /// every five minutes otherwise, so a session that ends during a long
    /// billing backoff still turns into "Signed out".
    func accountCheckDue(now: Date) -> Bool {
        accountCheckAllowed(now: now, interval: signedOut == true ? 60 : 300)
    }

    /// Whether a billing read may run now: a query is known and neither the
    /// vendor's Retry-After nor the five-minute throttle holds it back.
    func billingReadAllowed(now: Date) -> Bool {
        guard query != nil else { return false }
        if let retryNotBefore, now < retryNotBefore { return false }
        if !verificationPending, let attemptedAt, now.timeIntervalSince(attemptedAt) < 300 { return false }
        return true
    }

    /// The standalone account check runs only when it is due and the billing
    /// read cannot run; otherwise the billing read's own account reads are the
    /// check, so the two never stack inside one row's enrichment deadline.
    func standaloneAccountCheckDue(now: Date) -> Bool {
        accountCheckDue(now: now) && !billingReadAllowed(now: now)
    }

    /// What one read does. Exactly one step per read.
    enum ReadStep: Equatable {
        /// Nothing to ask: return the credit already held.
        case cached
        /// The page has never loaded; loading is not a read.
        case loadPage
        /// Ask `/api/account` alone.
        case accountCheck
        /// The bracketed billing read, whose own account reads are the check.
        case billing(String)
    }

    /// The sign-in is checked on its own cadence, ahead of the billing
    /// throttle and any billing `Retry-After`: those govern billing, and behind
    /// them a sign-out could go unseen for a day. When the billing read may run,
    /// its bracket is the check. An ended session lands on claude.ai's sign-in
    /// page, whose billing component never publishes a query; the standalone
    /// check is then what says why the line is missing.
    func nextStep(now: Date, onClaudePage: Bool, pageLoaded: Bool, readInFlight: Bool) -> ReadStep {
        if readInFlight { return .cached }
        if standaloneAccountCheckDue(now: now), onClaudePage { return .accountCheck }
        if let query, billingReadAllowed(now: now) { return .billing(query) }
        return query == nil && !pageLoaded ? .loadPage : .cached
    }

    mutating func noteAccountCheck(at now: Date) { accountCheckedAt = now }

    /// True while `generation` is still this connection's.
    func isCurrent(_ generation: UUID) -> Bool { self.generation == generation }

    /// `accountQuery`'s answer when the page never published a billing query
    /// (after a relaunch with an ended session it never does).
    mutating func recordAccountCheck(_ text: String?) {
        let read = text?.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        recordSignIn(reads: [read])
    }

    /// `reads` in the order they were made; the last definitive one decides
    /// the verdict. Any sign-out among them, or a different account signed
    /// in, also forgets the credit and its verified account, even when a later
    /// read in the same bracket names the same account again: the session that
    /// produced the credit ended, and only a fresh verified billing read may
    /// bring a credit back.
    private mutating func recordSignIn(reads: [Any?]) {
        let signedOutSeen = reads.contains { ($0 as? [String: Any])?["signedOut"] as? Bool == true }
        if signedOutSeen || Self.contradicts(verifiedAccount, reads: reads) { forgetCredit() }
        for read in reads.reversed() {
            if (read as? [String: Any])?["signedOut"] as? Bool == true { signedOut = true; return }
            if Self.account(read) != nil { signedOut = false; return }
        }
    }

    private mutating func forgetCredit() {
        credit = nil
        verifiedAccount = nil
        verificationPending = false
        credibleAfter = observationCounter
    }

    /// Credits accepted at or before this observation belong to a session
    /// that has since signed out, changed account or disconnected. A copy
    /// cached in a snapshot keeps its identities, so the identities alone
    /// cannot tell it from a fresh read of the same account; this can.
    private(set) var credibleAfter = 0

    /// The identity of the credit on screen: its verified account paired with
    /// the organisation its billing query names. Nil unless both are known.
    var webIdentities: Set<String>? {
        guard credit != nil, let verifiedAccount, let query,
              let org = Self.organization(inQuery: query) else { return nil }
        let identities = ClaudeMonthlyCreditBinding.webIdentities(accountUUID: verifiedAccount, organizationUUIDs: [org])
        return identities.isEmpty ? nil : identities
    }

    static func organization(inQuery query: String) -> String? {
        URLComponents(string: "https://claude.ai" + query)?.queryItems?
            .first { $0.name == "organization_uuid" }?.value
    }

    /// Numbers billing results in the order they were accepted. Survives a
    /// reconnect so a later observation always carries a larger number.
    private(set) var observationCounter = 0

    mutating func reset() {
        let counter = observationCounter
        self = Self()
        observationCounter = counter
        // A reconnect is a new session: nothing accepted before it is current.
        credibleAfter = counter
    }

    /// Opening an enabled connection is inspection, not reconnection.
    mutating func openConnection(alreadyEnabled: Bool, hasPage: Bool) -> Bool {
        if !alreadyEnabled { reset() }
        return !alreadyEnabled || !hasPage
    }

    /// The page's own billing fetch. Nothing says who was signed in when it
    /// ran, so a credit it replaces is unattributed until verified.
    mutating func observe(text: String, query: String, retryAfter: String?, now: Date) {
        if self.query != query { credit = nil; verifiedAccount = nil }
        self.query = query
        attemptedAt = now
        retryNotBefore = QuotaHTTP.retryAfterDate(secondsHeader: retryAfter, now: now)
        if apply(text: text, now: now) {
            verifiedAccount = nil
            verificationPending = true
            // A decoded linked entitlement while signed out suggests a new
            // sign-in. It is not itself a verdict (it cannot be ordered against
            // FrugalBar's own reads); it only lets the next poll ask at once.
            if credit != nil, signedOut == true { accountCheckedAt = nil }
        }
    }

    /// FrugalBar's own read: `{before, after, billing}` from `refreshQuery`.
    mutating func completeRead(text: String?, query: String, generation: UUID, now: Date) {
        guard self.generation == generation else { return }
        let envelope = text?.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        // The account answers are about the session, not the billing view, so
        // they count even when the page has since switched billing query.
        recordSignIn(reads: [envelope?["before"], envelope?["after"]])
        guard self.query == query else { return }
        // A bare billing projection (no envelope) carries no account reads.
        let billing = envelope?["billing"] as? [String: Any] ?? (envelope?["before"] == nil ? envelope : nil)
        let billingText = envelope?["billing"] == nil && envelope?["before"] == nil
            ? text
            : billing.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                .flatMap { String(data: $0, encoding: .utf8) }
        retryNotBefore = QuotaHTTP.retryAfterDate(secondsHeader: billing?["_retryAfter"] as? String, now: now)
        let before = Self.account(envelope?["before"]), after = Self.account(envelope?["after"])
        // Both reads around the billing read named the same account.
        let consistent = before != nil && before == after ? before : nil
        if apply(text: billingText, now: now) {
            verifiedAccount = consistent
        } else if Self.contradicts(verifiedAccount, reads: [envelope?["before"], envelope?["after"]]) {
            // The billing read failed, so the credit on screen is the earlier
            // one, now marked stale. It loses its account only when a read
            // shows someone else, or no one, signed in. A read that simply
            // did not answer (a timeout, a network failure) is no evidence of
            // a change: dropping the attribution then hid the line until a
            // later read happened to succeed.
            verifiedAccount = nil
        }
        verificationPending = false
    }

    /// True when an account read names a different account than `verified`,
    /// or says no one is signed in. An unanswered read contradicts nothing.
    static func contradicts(_ verified: String?, reads: [Any?]) -> Bool {
        guard let verified else { return false }
        return reads.contains { read in
            if let object = read as? [String: Any], object["signedOut"] as? Bool == true { return true }
            // Only a well-formed account is an answer; a malformed one is none.
            guard let uuid = account(read) else { return false }
            return uuid.lowercased() != verified.lowercased()
        }
    }

    static func account(_ value: Any?) -> String? {
        guard let object = value as? [String: Any], let uuid = object["uuid"] as? String,
              UUID(uuidString: uuid) != nil else { return nil }
        return uuid
    }

    /// Applies a billing projection. True when it replaced the credit
    /// (including with "no entitlement"); false when the read failed and the
    /// previous credit was kept, marked stale.
    @discardableResult
    private mutating func apply(text: String?, now: Date) -> Bool {
        guard let data = text?.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["_retryAfter"] == nil, body["_failed"] == nil else {
            credit?.refreshFailed = true
            return false
        }
        do {
            credit = try ClaudeMonthlyCredit.decode(data, now: now)
            observationCounter += 1
            credit?.observation = observationCounter
            return true
        } catch {
            credit?.refreshFailed = true
            return false
        }
    }
}

/// What the Wallet may draw from the claude.ai billing session.
public enum ClaudeWebStatus: Equatable, Sendable {
    /// No session is connected (or tests that do not model one): draw what
    /// the snapshots carry.
    case notTracked
    /// claude.ai said no one is signed in: draw "Signed out", never a credit.
    case signedOut
    /// Draw a credit only when it carries exactly these identities (the
    /// account and organisation the session currently vouches for) and was
    /// accepted after `acceptedAfter` (`ClaudeMonthlyCredit.observation`), the
    /// last sign-out, account change or reconnect. Nil identities means it
    /// vouches for none yet, so no credit is drawn. A copy cached in a
    /// snapshot before a sign-out fails one test or the other, even when the
    /// same account signs back in.
    case signedIn(identities: Set<String>?, acceptedAfter: Int)
}

/// First completion wins, including cancellation and timeout. WebKit can call
/// back after either; it must never resume a continuation twice or hold the
/// provider in flight forever. Tests inject the timeout without a real clock.
@MainActor
final class ClaudeMonthlyCreditEvaluation {
    private var continuation: CheckedContinuation<String?, Never>?
    private var resolved = false

    func finish(_ text: String?) {
        guard !resolved else { return }
        resolved = true
        continuation?.resume(returning: text)
        continuation = nil
    }

    func value(
        waitForTimeout: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(5)) },
        start: @MainActor @Sendable (@escaping @MainActor @Sendable (String?) -> Void) -> Void
    ) async -> String? {
        await withTaskCancellationHandler {
            guard !Task.isCancelled, !resolved else { return nil }
            let timeout = Task {
                do { try await waitForTimeout(); self.finish(nil) }
                catch { /* A completed read cancels its timer. */ }
            }
            defer { timeout.cancel() }
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                start { self.finish($0) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(nil) }
        }
    }
}
