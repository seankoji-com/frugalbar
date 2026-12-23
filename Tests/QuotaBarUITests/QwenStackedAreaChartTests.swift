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
        let partial = try chart(split, uncounted)
        #expect(QwenStackedAreaChart.canSplit(partial, metric: .tokens))
        #expect(QwenStackedAreaChart.coverageNote(partial, metric: .tokens)
                == "* Incomplete token counts. Shaded interval omits 2 requests.")
        #expect(QwenStackedAreaChart.coverageNote(try chart(uncounted, uncounted), metric: .tokens)
                == "* Incomplete token counts. Shaded intervals omit 4 requests.")
        #expect(QwenStackedAreaChart.coverageNote(partial, metric: .requests) == nil)
        let complete = try chart(split, split)
        #expect(QwenStackedAreaChart.coverageNote(complete, metric: .tokens) == nil)
    }

    @Test func aFullyCountedChartHasUnmarkedSharesAndNoTooltip() throws {
        let legend = QwenStackedAreaChart.legend(try chart(split, split), metric: .tokens)
        #expect(legend.qwenShare == "77%" && legend.offloadShare == "23%")  // 200 of 260 tokens
        #expect(legend.help == nil)
        #expect(legend.spoken == "Over six hours, 260 tokens: Qwen4 77%, DSF 23%. ")
    }

    @Test func intervalsWithUncountedTokensAreMarkedAndSaidNotAsASixHourTotal() throws {
        let uncounted = #"{"requests":2,"localRequests":1,"tokens":null,"localTokens":null,"inputTokens":null,"cachedInputTokens":null}"#
        let legend = QwenStackedAreaChart.legend(try chart(split, uncounted), metric: .tokens)
        // Only the counted interval gives a share, and the asterisk says so on both sides.
        #expect(legend.qwenShare == "77%*" && legend.offloadShare == "23%*")
        #expect(legend.help == "1 interval whose tokens were not all counted is left out of these shares.")
        // The counted sum is not called a six-hour total.
        #expect(legend.spoken.hasPrefix("Across the intervals whose tokens were all counted, 130 tokens"))
        #expect(legend.spoken.contains("1 interval whose tokens were not all counted is left out"))
        #expect(legend.spoken.contains("not six-hour totals"))
        #expect(!legend.spoken.contains("Over six hours"))
        // Requests always split, so the same chart's request legend is never marked.
        let requests = QwenStackedAreaChart.legend(try chart(split, uncounted), metric: .requests)
        #expect(requests.qwenShare == "67%" && requests.help == nil)

        let twice = try chart(uncounted, uncounted)
        #expect(QwenStackedAreaChart.legend(twice, metric: .tokens).qwenShare == "—")
    }

    @Test func anExportFromBeforeTheSplitDrawsTheTotalLine() throws {
        let older = #"{"requests":4,"tokens":130,"inputTokens":100,"cachedInputTokens":35}"#
        let emptyOlder = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        let chart = try chart(older, emptyOlder)
        #expect(!QwenStackedAreaChart.canSplit(chart, metric: .tokens))
        #expect(!QwenStackedAreaChart.canSplit(chart, metric: .requests))
    }
}
