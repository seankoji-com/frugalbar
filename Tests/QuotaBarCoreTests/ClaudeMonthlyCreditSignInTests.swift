import Foundation
import Testing
@testable import QuotaBarCore

/// The claude.ai session can end on Anthropic's side while FrugalBar keeps
/// running; the Wallet line used to vanish with no word of why. These pin
/// down when the session state says "signed out", that only an answer from
/// claude.ai can say so, and that answers are ordered by when they arrived.
@Suite
struct ClaudeMonthlyCreditSignInTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let query = "/api/quirky-lollipop/link-state?organization_uuid=22222222-2222-4222-8222-222222222222&include_candidates=false"
    private let linked = #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2027-02-15T14:49:22Z"}"#
    private let account = "11111111-1111-4111-8111-111111111111"

    /// An account answer as the page scripts return it, arriving `seconds`
    /// after `now`.
    private func out(_ seconds: Double) -> String {
        #"{"signedOut":true,"at":\#((now.timeIntervalSince1970 + seconds) * 1000)}"#
    }
    private func named(_ seconds: Double) -> String {
        #"{"uuid":"\#(account)","at":\#((now.timeIntervalSince1970 + seconds) * 1000)}"#
    }
    private func at(_ seconds: Double) -> Date { now.addingTimeInterval(seconds) }

    @Test("Before any account read the sign-in is unknown, not signed out")
    func unknownUntilRead() {
        #expect(ClaudeMonthlyCreditSessionState().signedOut == nil)
    }

    @Test("claude.ai saying no one is signed in is recorded, and a named account clears it")
    func accountCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1), now: at(0))
        #expect(state.signedOut == true)
        state.recordAccountCheck(named(2), now: at(2))
        #expect(state.signedOut == false)
    }

    @Test("An account check that got no answer is no verdict")
    func unansweredCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1), now: at(0))
        for text in [nil, "{}", "null", "not json", #"{"uuid":"not-a-uuid"}"#] {
            state.recordAccountCheck(text, now: at(5))
            #expect(state.signedOut == true)
        }
        var fresh = ClaudeMonthlyCreditSessionState()
        fresh.recordAccountCheck(nil, now: at(0))
        #expect(fresh.signedOut == nil)
    }

    @Test("Only a decoded linked entitlement is evidence of a sign-in")
    func observedEntitlementSignsIn() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1), now: at(0))
        for body in [#"{"_failed":true}"#, "{}", #"{"status":"error"}"#] {
            state.observe(text: body, query: query, retryAfter: nil, now: at(5))
            #expect(state.signedOut == true)
        }
        state.observe(text: linked, query: query, retryAfter: nil, now: at(6))
        #expect(state.signedOut == false)
    }

    @Test("A bracketed read that finds the session ended marks it signed out")
    func bracketedRead() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        state.completeRead(text: #"{"before":\#(out(1)),"after":null,"billing":{"_retryAfter":""}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == true)
        // A read where neither account read answered keeps the verdict.
        state.completeRead(text: #"{"before":null,"after":null,"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(2))
        #expect(state.signedOut == true)
        state.completeRead(text: #"{"before":\#(named(3)),"after":\#(named(4)),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(3))
        #expect(state.signedOut == false)
    }

    @Test("The newest account answer in a bracketed read decides, not the oldest")
    func newestAnswerWins() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        state.completeRead(text: #"{"before":\#(out(1)),"after":\#(named(2)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == false)
        state.completeRead(text: #"{"before":\#(named(3)),"after":\#(out(4)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(3))
        #expect(state.signedOut == true)
    }

    @Test("A billing observation that arrived after a read's answers outranks them")
    func observationAfterAnswers() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        // The read's answers came at 1 and 2; the page's billing fetch landed
        // at 3, before the read's callback ran.
        state.observe(text: linked, query: query, retryAfter: nil, now: at(3))
        state.completeRead(text: #"{"before":\#(out(1)),"after":\#(out(2)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == false)
    }

    @Test("A sign-out that arrived after a billing observation still counts")
    func answerAfterObservation() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        // Billing landed at 2, between the read's first answer (1) and its
        // final 401 (3).
        state.observe(text: linked, query: query, retryAfter: nil, now: at(2))
        state.completeRead(text: #"{"before":\#(named(1)),"after":\#(out(3)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == true)
    }

    @Test("A standalone check whose answer predates a billing observation is dropped")
    func staleCheckDiscarded() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(3))
        state.recordAccountCheck(out(1), now: at(0))
        #expect(state.signedOut == false)
        // An answer with no time of its own is timed by when its check began.
        state.recordAccountCheck(#"{"signedOut":true}"#, now: at(2))
        #expect(state.signedOut == false)
        state.recordAccountCheck(out(4), now: at(4))
        #expect(state.signedOut == true)
    }

    @Test("A billing answer delivered late is timed by when it arrived in the page")
    func delayedBillingDelivery() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(named(0), now: at(0))
        // Billing arrived in the page at 1, a 401 at 2, and the billing
        // message reached Swift only at 3.
        state.recordAccountCheck(out(2), now: at(2))
        state.observe(text: linked, query: query, retryAfter: nil, now: at(3), arrivedAt: at(1))
        #expect(state.signedOut == true)
    }

    @Test("While signed out the account is re-checked once a minute, whatever billing's backoff")
    func accountCheckCadence() {
        var state = ClaudeMonthlyCreditSessionState()
        #expect(!state.accountCheckDue(now: at(0)))
        state.recordAccountCheck(named(0), now: at(0))
        #expect(!state.accountCheckDue(now: at(0)))
        state.recordAccountCheck(out(1), now: at(1))
        #expect(state.accountCheckDue(now: at(1)))
        state.noteAccountCheck(at: at(1))
        state.retryNotBefore = at(3600)
        #expect(!state.accountCheckDue(now: at(30)))
        #expect(state.accountCheckDue(now: at(61)))
    }

    @Test("Answers with the same arrival time resolve to signed out, whatever order the callbacks ran")
    func equalTimesFavourSignOut() {
        // Sign-out recorded first, then a same-instant sign-in from billing
        // or an account read: the sign-out stands.
        var first = ClaudeMonthlyCreditSessionState()
        first.recordAccountCheck(out(1), now: at(0))
        first.observe(text: linked, query: query, retryAfter: nil, now: at(5), arrivedAt: at(1))
        #expect(first.signedOut == true)
        first.recordAccountCheck(named(1), now: at(0))
        #expect(first.signedOut == true)
        // Sign-in recorded first, then a same-instant sign-out: it wins.
        var second = ClaudeMonthlyCreditSessionState()
        second.observe(text: linked, query: query, retryAfter: nil, now: at(5), arrivedAt: at(1))
        second.recordAccountCheck(out(1), now: at(0))
        #expect(second.signedOut == true)
    }

    @Test("Disconnecting forgets the verdict")
    func resetForgets() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1), now: at(0))
        state.reset()
        #expect(state.signedOut == nil)
    }
}
