import Foundation
import Testing
@testable import QuotaBarCore

struct StrataUsageReportTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func decode(_ rows: String, chart: String = "null") -> StrataUsageReport? {
        StrataUsageReport.decode(Data("""
            {"version":1,"generatedAt":"2026-12-02T11:01:00Z",
             "windowStart":"2026-11-25T11:00:00Z","windowEnd":"2026-12-02T11:00:00Z",
             "routes":[\(rows)],"chart":\(chart)}
            """.utf8), now: now)
    }

    @Test func chartKeepsEmptyAndUnmeasuredIntervalsDistinct() throws {
        let empty = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        let measured = #"{"requests":2,"tokens":130,"inputTokens":100,"cachedInputTokens":35}"#
        let unknown = #"{"requests":1,"tokens":80,"inputTokens":60,"cachedInputTokens":null}"#
        let buckets = [empty, measured, unknown] + Array(repeating: empty, count: 21)
        let chart = #"{"end":"2026-12-02T11:00:00Z","buckets":["# + buckets.joined(separator: ",") + "]}"
        let decoded = try #require(decode("", chart: chart)?.chart)
        #expect(decoded.end.timeIntervalSince(decoded.start) == 6 * 3_600)
        #expect(decoded.buckets.count == 24)
        #expect(decoded.buckets[0].tokens == 0)
        #expect(decoded.buckets[0].cacheRate == nil)
        #expect(decoded.buckets[1].cacheRate == 0.35)
        #expect(decoded.buckets[2].tokens == 80)
        #expect(decoded.buckets[2].cacheRate == nil)
        #expect(decode("")?.chart == nil)
        #expect(decode("", chart: chart.replacingOccurrences(of: "11:00:00Z", with: "10:45:00Z")) == nil)
        #expect(decode("", chart: chart.replacingOccurrences(of: "Tokens\":35", with: "Tokens\":101")) == nil)
        #expect(decode("", chart: chart.replacingOccurrences(of: measured + ",", with: "")) == nil)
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
