import Foundation
import Testing
@testable import QuotaBarCore

struct StrataUsageReportTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func decode(_ rows: String) -> StrataUsageReport? {
        StrataUsageReport.decode(Data("""
            {"version":1,"generatedAt":"2026-12-02T11:01:00Z",
             "windowStart":"2026-11-25T11:00:00Z","windowEnd":"2026-12-02T11:00:00Z",
             "routes":[\(rows)]}
            """.utf8), now: now)
    }

    @Test func onlyConfirmedServingDeploymentsAreAccepted() throws {
        let local = #"{"requested":"local-flash-next","servedBy":"local-flash-next","requests":3,"inputTokens":100,"outputTokens":35}"#
        let review = #"{"requested":"review-flash","servedBy":"strata-review-flash","requests":5,"inputTokens":201,"outputTokens":48}"#
        let report = try #require(decode(local + "," + review))
        #expect(report.requests == 8)
        #expect(report.inputTokens == 301)
        #expect(report.outputTokens == 83)
        #expect(decode(local + "," + local) == nil)
        #expect(decode(review.replacingOccurrences(of: "strata-review-flash", with: "opencode-go-delta-review-flash")) == nil)
    }

    @Test func anUnknownCounterPreventsAFalseTotal() throws {
        let rows = """
            {"requested":"review-flash","servedBy":"strata-review-flash","requests":5,"inputTokens":null,"outputTokens":48},
            {"requested":"review-free","servedBy":"strata-review-free","requests":2,"inputTokens":65,"outputTokens":15}
            """
        let report = try #require(decode(rows))
        #expect(report.requests == 7)
        #expect(report.inputTokens == nil)
        #expect(report.outputTokens == 63)
        #expect(decode(rows.replacingOccurrences(of: "null", with: "0")) == nil)
        #expect(decode("")?.requests == nil)
    }
}
