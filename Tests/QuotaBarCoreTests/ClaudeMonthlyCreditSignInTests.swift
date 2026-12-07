import Foundation
import Testing
@testable import QuotaBarCore

/// The claude.ai session can end on Anthropic's side while FrugalBar keeps
/// running; the Wallet line used to vanish with no word of why. These pin
/// down when the session state says "signed out", that only an answer from
/// claude.ai can say so, and that answers are ordered by where they landed in
/// the page (`SignInStamp`), never by callback order or a clock.
@Suite
struct ClaudeMonthlyCreditSignInTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let query = "/api/quirky-lollipop/link-state?organization_uuid=22222222-2222-4222-8222-222222222222&include_candidates=false"
    private let linked = #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2027-02-15T14:49:22Z"}"#
    private let account = "11111111-1111-4111-8111-111111111111"
    private let document = 1_800_000_000_000.0

    /// Account answers as the page scripts return them, at place `seq` in
    /// document `doc` (0 = the first document).
    private func out(_ seq: Int, doc: Double = 0) -> String {
        #"{"signedOut":true,"at":{"doc":\#(document + doc),"seq":\#(seq)}}"#
    }
    private func named(_ seq: Int, doc: Double = 0) -> String {
        #"{"uuid":"\#(account)","at":{"doc":\#(document + doc),"seq":\#(seq)}}"#
    }
    private func stamp(_ seq: Int, doc: Double = 0) -> SignInStamp? {
        SignInStamp(document: document + doc, sequence: seq)
    }
    private func at(_ seconds: Double) -> Date { now.addingTimeInterval(seconds) }

    @Test("Before any account read the sign-in is unknown, not signed out")
    func unknownUntilRead() {
        #expect(ClaudeMonthlyCreditSessionState().signedOut == nil)
    }

    @Test("claude.ai saying no one is signed in is recorded, and a named account clears it")
    func accountCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1))
        #expect(state.signedOut == true)
        state.recordAccountCheck(named(2))
        #expect(state.signedOut == false)
    }

    @Test("An account check that got no answer, or an answer with no place in the page, is no verdict")
    func unansweredCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1))
        for text in [nil, "{}", "null", "not json", #"{"uuid":"not-a-uuid","at":{"doc":1,"seq":9}}"#,
                     #"{"uuid":"\#(account)"}"#, #"{"uuid":"\#(account)","at":{"doc":1,"seq":0}}"#] {
            state.recordAccountCheck(text)
            #expect(state.signedOut == true)
        }
        var fresh = ClaudeMonthlyCreditSessionState()
        fresh.recordAccountCheck(#"{"signedOut":true}"#)
        #expect(fresh.signedOut == nil)
    }

    @Test("Only a decoded linked entitlement with its place in the page is evidence of a sign-in")
    func observedEntitlementSignsIn() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1))
        for body in [#"{"_failed":true}"#, "{}", #"{"status":"error"}"#] {
            state.observe(text: body, query: query, retryAfter: nil, now: at(5), stamp: stamp(2))
            #expect(state.signedOut == true)
        }
        // A linked entitlement whose message carried no stamp is not ordered.
        state.observe(text: linked, query: query, retryAfter: nil, now: at(5))
        #expect(state.signedOut == true)
        state.observe(text: linked, query: query, retryAfter: nil, now: at(6), stamp: stamp(3))
        #expect(state.signedOut == false)
    }

    @Test("A bracketed read that finds the session ended marks it signed out")
    func bracketedRead() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0), stamp: stamp(1))
        state.completeRead(text: #"{"before":\#(out(2)),"after":null,"billing":{"_retryAfter":""}}"#,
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
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0), stamp: stamp(1))
        state.completeRead(text: #"{"before":\#(out(2)),"after":\#(named(3)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == false)
        state.completeRead(text: #"{"before":\#(named(4)),"after":\#(out(5)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(3))
        #expect(state.signedOut == true)
    }

    @Test("A billing observation that landed after a read's answers outranks them")
    func observationAfterAnswers() {
        var state = ClaudeMonthlyCreditSessionState()
        // The read's answers landed 1st and 2nd; the page's billing answer
        // landed 3rd but reached Swift before the read's callback ran.
        state.observe(text: linked, query: query, retryAfter: nil, now: at(3), stamp: stamp(3))
        state.completeRead(text: #"{"before":\#(out(1)),"after":\#(out(2)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == false)
    }

    @Test("A sign-out that landed after a billing observation still counts")
    func answerAfterObservation() {
        var state = ClaudeMonthlyCreditSessionState()
        // Billing landed 2nd, between the read's first answer and its 401.
        state.observe(text: linked, query: query, retryAfter: nil, now: at(2), stamp: stamp(2))
        state.completeRead(text: #"{"before":\#(named(1)),"after":\#(out(3)),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == true)
    }

    @Test("A billing answer delivered late keeps its place in the page")
    func delayedBillingDelivery() {
        var state = ClaudeMonthlyCreditSessionState()
        // Billing landed 1st, a 401 2nd; the billing message reached Swift last.
        state.recordAccountCheck(out(2))
        state.observe(text: linked, query: query, retryAfter: nil, now: at(3), stamp: stamp(1))
        #expect(state.signedOut == true)
    }

    @Test("An answer from a later document outranks any place in an earlier one")
    func laterDocumentWins() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(named(50))
        state.recordAccountCheck(out(1, doc: 1))
        #expect(state.signedOut == true)
        // A late answer from the earlier document changes nothing.
        state.observe(text: linked, query: query, retryAfter: nil, now: at(9), stamp: stamp(51))
        #expect(state.signedOut == true)
    }

    @Test("Answers that share a place resolve to signed out, whatever order the callbacks ran")
    func sharedPlaceFavoursSignOut() {
        var first = ClaudeMonthlyCreditSessionState()
        first.recordAccountCheck(out(1))
        first.observe(text: linked, query: query, retryAfter: nil, now: at(5), stamp: stamp(1))
        #expect(first.signedOut == true)
        first.recordAccountCheck(named(1))
        #expect(first.signedOut == true)
        var second = ClaudeMonthlyCreditSessionState()
        second.observe(text: linked, query: query, retryAfter: nil, now: at(5), stamp: stamp(1))
        second.recordAccountCheck(out(1))
        #expect(second.signedOut == true)
    }

    @Test("Both account checks share one cadence; while signed out it ignores billing's backoff")
    func accountCheckCadence() {
        var state = ClaudeMonthlyCreditSessionState()
        #expect(state.accountCheckAllowed(now: at(0)))
        #expect(!state.accountCheckDue(now: at(0)))
        state.recordAccountCheck(out(1))
        #expect(state.accountCheckDue(now: at(1)))
        state.noteAccountCheck(at: at(1))
        state.retryNotBefore = at(3600)
        #expect(!state.accountCheckAllowed(now: at(11)))
        #expect(!state.accountCheckDue(now: at(30)))
        #expect(state.accountCheckDue(now: at(61)))
    }

    @Test("Disconnecting forgets the verdict")
    func resetForgets() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out(1))
        state.reset()
        #expect(state.signedOut == nil)
    }
}
