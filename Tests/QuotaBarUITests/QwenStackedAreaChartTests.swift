import Foundation
import Testing
import QuotaBarCore
@testable import QuotaBarUI

@MainActor
struct QwenStackedAreaChartTests {
    private let empty = #"{"requests":0,"localRequests":0,"tokens":0,"localTokens":0,"inputTokens":null,"cachedInputTokens":null}"#
    private let split = #"{"requests":4,"localRequests":3,"tokens":130,"localTokens":100,"inputTokens":100,"cachedInputTokens":35}"#

    private func chart(_ first: String, _ second: String) throws -> StrataUsageReport.Chart {
        let buckets = ([first, second] + Array(repeating: empty, count: 22)).joined(separator: ",")
        let data = Data("""
            {"version":1,"generatedAt":"2026-12-02T11:01:00Z",
             "windowStart":"2026-11-25T11:01:00Z","windowEnd":"2026-12-02T11:01:00Z",
             "routes":[],"chart":{"end":"2026-12-02T11:00:00Z","buckets":[\(buckets)]}}
            """.utf8)
        let report = try #require(StrataUsageReport.decode(data, now: Date(timeIntervalSince1970: 1_796_209_500)))
        return try #require(report.chart)
    }

    @Test func aFullySplitExportDrawsTheStackedChart() throws {
        let chart = try chart(split, split)
        #expect(QwenStackedAreaChart.canSplit(chart, metric: .tokens))
        #expect(QwenStackedAreaChart.canSplit(chart, metric: .requests))
        #expect(!QwenStackedAreaChart.canSplit(chart, metric: .cacheRate))
    }

    @Test func anIntervalThatMeasuredATotalButNotItsSplitFallsBackToTheTotalLine() throws {
        // The stacked chart cannot place such an interval, and dropping it would hide
        // a measured total and could understate the peak.
        let noTokenSplit = split.replacingOccurrences(of: #""localTokens":100,"#, with: "")
        let noRequestSplit = split.replacingOccurrences(of: #""localRequests":3,"#, with: "")
            .replacingOccurrences(of: #""localTokens":100,"#, with: "")
        let mixedTokens = try chart(split, noTokenSplit)
        #expect(!QwenStackedAreaChart.canSplit(mixedTokens, metric: .tokens))
        #expect(QwenStackedAreaChart.canSplit(mixedTokens, metric: .requests))
        let mixedRequests = try chart(split, noRequestSplit)
        #expect(!QwenStackedAreaChart.canSplit(mixedRequests, metric: .requests))
        #expect(!QwenStackedAreaChart.canSplit(mixedRequests, metric: .tokens))
    }

    @Test func anIntervalWithUncountedTokensDoesNotBlockTheTokenSplit() throws {
        // Unknown tokens have no total to hide, so the other intervals can still split.
        let uncounted = #"{"requests":2,"localRequests":1,"tokens":null,"localTokens":null,"inputTokens":null,"cachedInputTokens":null}"#
        #expect(QwenStackedAreaChart.canSplit(try chart(split, uncounted), metric: .tokens))
    }

    @Test func anExportFromBeforeTheSplitDrawsTheTotalLine() throws {
        let older = #"{"requests":4,"tokens":130,"inputTokens":100,"cachedInputTokens":35}"#
        let emptyOlder = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        let chart = try chart(older, emptyOlder)
        #expect(!QwenStackedAreaChart.canSplit(chart, metric: .tokens))
        #expect(!QwenStackedAreaChart.canSplit(chart, metric: .requests))
    }
}
