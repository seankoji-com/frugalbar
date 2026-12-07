import Foundation
import Testing
@testable import QuotaBarCore

/// The claude.ai session can end on Anthropic's side while FrugalBar keeps
/// running; the Wallet line used to vanish with no word of why. These pin
/// down when the session state says "signed out": only FrugalBar's own account
/// reads decide it, those reads are serial, and the page's own billing traffic
/// can ask for a fresh check but never sets the verdict.
@Suite
struct ClaudeMonthlyCreditSignInTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let query = "/api/quirky-lollipop/link-state?organization_uuid=22222222-2222-4222-8222-222222222222&include_candidates=false"
    private let otherQuery = "/api/quirky-lollipop/link-state?organization_uuid=33333333-3333-4333-8333-333333333333&include_candidates=false"
    private let linked = #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2027-02-15T14:49:22Z"}"#
    private let account = "11111111-1111-4111-8111-111111111111"
    private var out: String { #"{"signedOut":true}"# }
    private var named: String { #"{"uuid":"\#(account)"}"# }
    private func at(_ seconds: Double) -> Date { now.addingTimeInterval(seconds) }

    @Test("Before any account read the sign-in is unknown, not signed out")
    func unknownUntilRead() {
        #expect(ClaudeMonthlyCreditSessionState().signedOut == nil)
    }

    @Test("claude.ai saying no one is signed in is recorded, and a named account clears it")
    func accountCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out)
        #expect(state.signedOut == true)
        state.recordAccountCheck(named)
        #expect(state.signedOut == false)
    }

    @Test("An account check that got no answer is no verdict")
    func unansweredCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out)
        for text in [nil, "{}", "null", "not json", #"{"uuid":"not-a-uuid"}"#] {
            state.recordAccountCheck(text)
            #expect(state.signedOut == true)
        }
        var fresh = ClaudeMonthlyCreditSessionState()
        fresh.recordAccountCheck(nil)
        #expect(fresh.signedOut == nil)

        // Nor does it end a verified credit's session.
        var verified = ClaudeMonthlyCreditSessionState()
        verified.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        verified.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                              query: query, generation: verified.generation, now: at(1))
        let cutoff = verified.credibleAfter
        for text in [nil, "{}", "null", "not json", #"{"uuid":"not-a-uuid"}"#, #"{"uuid":42}"#] {
            verified.recordAccountCheck(text)
            #expect(verified.credit != nil && verified.webIdentities != nil)
            #expect(verified.credibleAfter == cutoff)
        }
    }

    @Test("The page's own billing traffic never sets the verdict; a linked answer asks for a check")
    func pageBillingIsNotAVerdict() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out)
        state.noteAccountCheck(at: at(0))
        #expect(!state.accountCheckDue(now: at(10)))
        for body in [#"{"_failed":true}"#, "{}", #"{"status":"error"}"#] {
            state.observe(text: body, query: query, retryAfter: nil, now: at(10))
            #expect(state.signedOut == true)
            #expect(!state.accountCheckDue(now: at(10)))
        }
        state.observe(text: linked, query: query, retryAfter: nil, now: at(10))
        #expect(state.signedOut == true)
        // A linked entitlement while signed out lets the next poll ask at once.
        #expect(state.accountCheckDue(now: at(10)))
    }

    @Test("A bracketed read that finds the session ended marks it signed out")
    func bracketedRead() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        state.completeRead(text: #"{"before":\#(out),"after":null,"billing":{"_retryAfter":""}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == true)
        // A read where neither account read answered keeps the verdict.
        state.completeRead(text: #"{"before":null,"after":null,"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(2))
        #expect(state.signedOut == true)
        state.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(3))
        #expect(state.signedOut == false)
    }

    @Test("Within one read, its later account answer decides")
    func laterAnswerInReadDecides() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        state.completeRead(text: #"{"before":\#(out),"after":\#(named),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.signedOut == false)
        state.completeRead(text: #"{"before":\#(named),"after":\#(out),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(2))
        #expect(state.signedOut == true)
        // An unanswered later read leaves the earlier answer to decide.
        state.completeRead(text: #"{"before":\#(named),"after":null,"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(3))
        #expect(state.signedOut == false)
    }

    @Test("Account answers count even when the page has since switched billing query")
    func queryChangeKeepsAccountAnswers() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        state.observe(text: linked, query: otherQuery, retryAfter: nil, now: at(1))
        state.completeRead(text: #"{"before":\#(named),"after":\#(out),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(2))
        #expect(state.signedOut == true)
        // The sign-out forgot the credit, and the billing half still belongs
        // to the old query, so it does not bring one back.
        #expect(state.credit == nil)
        #expect(state.query == otherQuery)
    }

    @Test("A read from an earlier connection changes nothing")
    func earlierConnectionIgnored() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        let old = state.generation
        state.reset()
        #expect(!state.isCurrent(old))
        state.completeRead(text: #"{"before":\#(out),"after":\#(out),"billing":{"_failed":true}}"#,
                           query: query, generation: old, now: at(1))
        #expect(state.signedOut == nil)
    }

    @Test("While signed in, the sign-in is still re-checked every five minutes, whatever billing's backoff")
    func signedInCadence() {
        var state = ClaudeMonthlyCreditSessionState()
        #expect(state.accountCheckDue(now: at(0)))
        state.recordAccountCheck(named)
        state.noteAccountCheck(at: at(0))
        state.retryNotBefore = at(86_400)
        #expect(!state.accountCheckDue(now: at(60)))
        #expect(!state.accountCheckDue(now: at(299)))
        #expect(state.accountCheckDue(now: at(300)))
    }

    @Test("Both account checks share one minute's cadence, and a clock step back does not park it")
    func accountCheckCadence() {
        var state = ClaudeMonthlyCreditSessionState()
        #expect(state.accountCheckAllowed(now: at(0)))
        state.recordAccountCheck(out)
        #expect(state.accountCheckDue(now: at(1)))
        state.noteAccountCheck(at: at(1))
        state.retryNotBefore = at(3600)
        #expect(!state.accountCheckAllowed(now: at(11)))
        #expect(!state.accountCheckDue(now: at(30)))
        #expect(state.accountCheckDue(now: at(61)))
        // The wall clock stepped back an hour: allowed, not parked for an hour.
        #expect(state.accountCheckAllowed(now: at(-3600)))
    }

    @Test("A sign-out, or another account signing in, forgets the earlier session's credit")
    func signOutForgetsCredit() {
        let other = "22222222-2222-4222-8222-222222222222"
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        state.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(1))
        #expect(state.credit != nil && state.webIdentities != nil)
        let before = state.observationCounter
        state.recordAccountCheck(out)
        #expect(state.credit == nil && state.webIdentities == nil)
        // Everything accepted up to the sign-out is from the earlier session.
        #expect(state.credibleAfter == before)
        // Signing in again restores nothing until a fresh verified read, and
        // that read is accepted after the sign-out.
        state.recordAccountCheck(named)
        #expect(state.signedOut == false && state.credit == nil)
        state.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(2))
        #expect((state.credit?.observation ?? 0) > state.credibleAfter)
        // A reconnect is a new session too.
        let reconnected = state.observationCounter
        state.reset()
        #expect(state.credibleAfter == reconnected)

        var switched = ClaudeMonthlyCreditSessionState()
        switched.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        switched.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                              query: query, generation: switched.generation, now: at(1))
        switched.recordAccountCheck(#"{"uuid":"\#(other)"}"#)
        #expect(switched.signedOut == false && switched.credit == nil && switched.webIdentities == nil)
        // The same account answering again keeps its credit.
        var same = ClaudeMonthlyCreditSessionState()
        same.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        same.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                          query: query, generation: same.generation, now: at(1))
        same.recordAccountCheck(named)
        #expect(same.credit != nil && same.webIdentities != nil)
    }

    @Test("The standalone account check runs only when the billing read cannot, so the two never stack")
    func standaloneCheckOnlyWhenBillingCannotRun() {
        var state = ClaudeMonthlyCreditSessionState()
        // No query yet: billing cannot run, so the standalone check does.
        #expect(state.standaloneAccountCheckDue(now: at(0)))
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        // The page's own fetch left the credit unverified: the billing read
        // runs now, and its bracket is the account check.
        #expect(state.billingReadAllowed(now: at(1)))
        #expect(!state.standaloneAccountCheckDue(now: at(1)))
        state.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(1))
        state.noteAccountCheck(at: at(1))
        // Within the five-minute billing throttle the account check is not due either.
        #expect(!state.standaloneAccountCheckDue(now: at(100)))
        // Billing backed off for a day: the account is still checked every five minutes.
        state.retryNotBefore = at(86_400)
        #expect(!state.billingReadAllowed(now: at(301)))
        #expect(state.standaloneAccountCheckDue(now: at(301)))
        // Once billing may run again, its bracket takes over.
        state.retryNotBefore = nil
        state.attemptedAt = at(0)
        #expect(state.billingReadAllowed(now: at(301)))
        #expect(!state.standaloneAccountCheckDue(now: at(301)))
    }

    @Test("A sign-out inside one read ends the credit's session even when the same account answers after it")
    func signOutWithinReadForgetsCredit() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        state.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(1))
        let before = state.observationCounter
        #expect(state.credit != nil && state.credibleAfter < before)
        state.completeRead(text: #"{"before":\#(out),"after":\#(named),"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: at(400))
        #expect(state.signedOut == false)
        #expect(state.credit == nil && state.webIdentities == nil)
        #expect(state.credibleAfter == before)

        // A credit the page fetched on its own has no verified account to
        // contradict; the sign-out alone ends its session.
        var unverified = ClaudeMonthlyCreditSessionState()
        unverified.observe(text: linked, query: query, retryAfter: nil, now: at(0))
        let fetched = unverified.observationCounter
        #expect(unverified.credit != nil && unverified.credibleAfter < fetched)
        unverified.completeRead(text: #"{"before":\#(out),"after":\#(named),"billing":{"_failed":true}}"#,
                                query: query, generation: unverified.generation, now: at(1))
        #expect(unverified.credit == nil)
        #expect(unverified.credibleAfter == fetched)
    }

    @Test("Each read takes one step: the account check alone, or the billing read whose bracket is the check")
    func oneStepPerRead() {
        var state = ClaudeMonthlyCreditSessionState()
        func step(_ seconds: Double, page: Bool = true, loaded: Bool = true, busy: Bool = false)
            -> ClaudeMonthlyCreditSessionState.ReadStep {
            state.nextStep(now: at(seconds), onClaudePage: page, pageLoaded: loaded, readInFlight: busy)
        }
        // Never loaded: load, which is not a read.
        #expect(step(0, page: false, loaded: false) == .loadPage)
        // Loaded with no query (a sign-in page): the account check.
        #expect(step(0) == .accountCheck)
        #expect(step(0, busy: true) == .cached)
        state.noteAccountCheck(at: at(0))
        state.recordAccountCheck(named)
        // A query that arrived during that check is the next read's: billing,
        // whose bracket is the check, so no standalone check precedes it.
        state.observe(text: linked, query: query, retryAfter: nil, now: at(1))
        #expect(step(1) == .billing(query))
        state.completeRead(text: #"{"before":\#(named),"after":\#(named),"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: at(1))
        state.attemptedAt = at(1)
        state.noteAccountCheck(at: at(1))
        // Signed in, billing throttled: no check until five minutes have passed.
        #expect(step(60) == .cached)
        state.retryNotBefore = at(86_400)
        #expect(step(301) == .accountCheck)
        // Off claude.ai or mid-navigation there is nothing to ask.
        #expect(step(301, page: false) == .cached)
    }

    @Test("With no billing query the account check keeps the signed-in five-minute cadence")
    func noQueryCadence() {
        var state = ClaudeMonthlyCreditSessionState()
        func step(_ seconds: Double) -> ClaudeMonthlyCreditSessionState.ReadStep {
            state.nextStep(now: at(seconds), onClaudePage: true, pageLoaded: true, readInFlight: false)
        }
        state.noteAccountCheck(at: at(0))
        #expect(step(61) == .cached)
        #expect(step(300) == .accountCheck)
        state.recordAccountCheck(out)
        #expect(step(61) == .accountCheck)
    }

    @Test("Disconnecting forgets the verdict")
    func resetForgets() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(out)
        state.reset()
        #expect(state.signedOut == nil)
    }
}
