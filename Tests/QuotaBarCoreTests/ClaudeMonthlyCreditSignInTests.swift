import Foundation
import Testing
@testable import QuotaBarCore

/// The claude.ai session can end on Anthropic's side while FrugalBar keeps
/// running; the Wallet line used to vanish with no word of why. These pin
/// down when the session state says "signed out", and that only an answer
/// from claude.ai can say so.
@Suite
struct ClaudeMonthlyCreditSignInTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let query = "/api/quirky-lollipop/link-state?organization_uuid=22222222-2222-4222-8222-222222222222&include_candidates=false"
    private let linked = #"{"status":"linked","monthly_credit_usd":"200","next_grant_at":"2027-02-15T14:49:22Z"}"#
    private let account = "11111111-1111-4111-8111-111111111111"

    @Test("Before any account read the sign-in is unknown, not signed out")
    func unknownUntilRead() {
        #expect(ClaudeMonthlyCreditSessionState().signedOut == nil)
    }

    @Test("claude.ai saying no one is signed in is recorded, and a named account clears it")
    func accountCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(#"{"signedOut":true}"#)
        #expect(state.signedOut == true)
        state.recordAccountCheck(#"{"uuid":"\#(account)"}"#)
        #expect(state.signedOut == false)
    }

    @Test("An account check that got no answer is no verdict")
    func unansweredCheck() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(#"{"signedOut":true}"#)
        for text in [nil, "{}", "null", "not json", #"{"uuid":"not-a-uuid"}"#] {
            state.recordAccountCheck(text)
            #expect(state.signedOut == true)
        }
        var fresh = ClaudeMonthlyCreditSessionState()
        fresh.recordAccountCheck(nil)
        #expect(fresh.signedOut == nil)
    }

    @Test("The page publishing its billing query means someone is signed in")
    func observedQuerySignsIn() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(#"{"signedOut":true}"#)
        state.observe(text: #"{"_failed":true}"#, query: query, retryAfter: nil, now: now)
        #expect(state.signedOut == true)
        state.observe(text: linked, query: query, retryAfter: nil, now: now)
        #expect(state.signedOut == false)
    }

    @Test("A bracketed read that finds the session ended marks it signed out")
    func bracketedRead() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: now)
        state.completeRead(text: #"{"before":{"signedOut":true},"after":null,"billing":{"_retryAfter":""}}"#,
                           query: query, generation: state.generation, now: now)
        #expect(state.signedOut == true)
        // A read where neither account read answered keeps the verdict.
        state.completeRead(text: #"{"before":null,"after":null,"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: now)
        #expect(state.signedOut == true)
        state.completeRead(text: #"{"before":{"uuid":"\#(account)"},"after":{"uuid":"\#(account)"},"billing":\#(linked)}"#,
                           query: query, generation: state.generation, now: now)
        #expect(state.signedOut == false)
    }

    @Test("The newest account answer in a bracketed read decides, not the oldest")
    func newestAnswerWins() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: now)
        // Signed out when the read began, signed in again by its end.
        state.completeRead(text: #"{"before":{"signedOut":true},"after":{"uuid":"\#(account)"},"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: now)
        #expect(state.signedOut == false)
        state.completeRead(text: #"{"before":{"uuid":"\#(account)"},"after":{"signedOut":true},"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: now)
        #expect(state.signedOut == true)
        // An unanswered later read leaves the earlier answer to decide.
        state.completeRead(text: #"{"before":{"uuid":"\#(account)"},"after":null,"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: now)
        #expect(state.signedOut == false)
    }

    @Test("An account check that finishes after newer sign-in evidence is discarded")
    func staleCheckDiscarded() {
        var state = ClaudeMonthlyCreditSessionState()
        let started = state.signInEvidence
        // While the check was in flight, the page published its billing query.
        state.observe(text: linked, query: query, retryAfter: nil, now: now)
        state.recordAccountCheck(#"{"signedOut":true}"#, startedAt: started)
        #expect(state.signedOut == false)
        let current = state.signInEvidence
        state.recordAccountCheck(#"{"signedOut":true}"#, startedAt: current)
        #expect(state.signedOut == true)
    }

    @Test("A bracketed read that finishes after newer sign-in evidence keeps that evidence")
    func staleBracketDiscarded() {
        var state = ClaudeMonthlyCreditSessionState()
        state.observe(text: linked, query: query, retryAfter: nil, now: now)
        let started = state.signInEvidence
        // The page's own billing fetch lands while the bracketed read runs.
        state.observe(text: linked, query: query, retryAfter: nil, now: now)
        state.completeRead(text: #"{"before":{"signedOut":true},"after":{"signedOut":true},"billing":{"_failed":true}}"#,
                           query: query, generation: state.generation, now: now, signInEvidenceAtStart: started)
        #expect(state.signedOut == false)
    }

    @Test("A billing body with no recognised fields is not evidence of a sign-in")
    func unrecognisedBodyKeepsVerdict() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(#"{"signedOut":true}"#)
        state.observe(text: "{}", query: query, retryAfter: nil, now: now)
        #expect(state.signedOut == true)
    }

    @Test("The link-state UUIDs the page published ride the credit, lower-cased and validated")
    func linkedOrganizations() throws {
        let text = #"{"status":"linked","monthly_credit_usd":"200","org_uuids":["AAAAAAAA-0000-4000-8000-000000000001","not-a-uuid"]}"#
        let credit = try #require(try ClaudeMonthlyCredit.decode(Data(text.utf8), now: now))
        #expect(credit.linkedOrganizationIDs == ["aaaaaaaa-0000-4000-8000-000000000001"])
        let bare = try #require(try ClaudeMonthlyCredit.decode(Data(linked.utf8), now: now))
        #expect(bare.linkedOrganizationIDs.isEmpty)
    }

    @Test("Disconnecting forgets the verdict")
    func resetForgets() {
        var state = ClaudeMonthlyCreditSessionState()
        state.recordAccountCheck(#"{"signedOut":true}"#)
        state.reset()
        #expect(state.signedOut == nil)
    }
}
