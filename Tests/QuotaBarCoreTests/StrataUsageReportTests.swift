import Foundation
import Testing
@testable import QuotaBarCore

struct StrataUsageReportTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func decode(_ rows: String, chart: String = "null", charts: String = "null") -> StrataUsageReport? {
        StrataUsageReport.decode(Data("""
            {"version":1,"generatedAt":"2026-12-02T11:01:00Z",
             "windowStart":"2026-11-25T11:00:00Z","windowEnd":"2026-12-02T11:00:00Z",
             "routes":[\(rows)],"chart":\(chart),"charts":\(charts)}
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
        let inputOnly = chart.replacingOccurrences(of: #""tokens":80"#, with: #""tokens":60"#)
        #expect(decode("", chart: inputOnly)?.chart?.buckets[2].tokens == 60)
        #expect(decode("", chart: chart.replacingOccurrences(of: #""tokens":80"#, with: #""tokens":59"#)) == nil)
        #expect(decoded.buckets[2].cacheRate == nil)
        #expect(decode("")?.chart == nil)
        #expect(decode("", chart: chart.replacingOccurrences(of: "11:00:00Z", with: "10:45:00Z")) == nil)
        #expect(decode("", chart: chart.replacingOccurrences(of: "Tokens\":35", with: "Tokens\":101")) == nil)
        #expect(decode("", chart: chart.replacingOccurrences(of: measured + ",", with: "")) == nil)
    }

    @Test func chartReadsFiveMinuteAndEarlierQuarterHourIntervals() throws {
        let empty = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        func chart(_ count: Int, end: String = "2026-12-02T11:00:00Z") -> String {
            #"{"end":"\#(end)","buckets":["# + Array(repeating: empty, count: count).joined(separator: ",") + "]}"
        }

        let five = try #require(decode("", chart: chart(72))?.chart)
        #expect(five.bucketDuration == 300)
        #expect(five.end.timeIntervalSince(five.start) == 6 * 3_600)
        let quarter = try #require(decode("", chart: chart(24))?.chart)
        #expect(quarter.bucketDuration == 900)
        #expect(quarter.end.timeIntervalSince(quarter.start) == 6 * 3_600)

        #expect(decode("", chart: chart(0)) == nil)
        #expect(decode("", chart: chart(48)) == nil)
        // The newest complete 5-minute interval ends less than 5 minutes before the window does.
        #expect(decode("", chart: chart(72, end: "2026-12-02T10:55:00Z")) == nil)
        #expect(decode("", chart: chart(72, end: "2026-12-02T10:57:00Z")) == nil)
    }

    @Test func eachRangeReadsOnlyItsOwnIntervalCount() throws {
        let empty = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        func chart(_ count: Int) -> String {
            #"{"end":"2026-12-02T11:00:00Z","buckets":["# + Array(repeating: empty, count: count).joined(separator: ",") + "]}"
        }
        func charts(hour: Int = 30, day: Int = 96, week: Int = 168) -> String {
            #"{"hour":\#(chart(hour)),"day":\#(chart(day)),"week":\#(chart(week))}"#
        }

        let report = try #require(decode("", chart: chart(72), charts: charts()))
        let intervals: [StrataUsageRange: TimeInterval] = [.hour: 120, .sixHours: 300, .day: 900, .week: 3_600]
        for range in StrataUsageRange.allCases {
            let decoded = try #require(report.chart(for: range))
            #expect(decoded.range == range)
            #expect(decoded.bucketDuration == intervals[range])
            #expect(decoded.end.timeIntervalSince(decoded.start) == range.span)
        }
        // A chart under another range's name would be drawn against the wrong time axis.
        #expect(decode("", chart: chart(72), charts: charts(hour: 72)) == nil)
        #expect(decode("", chart: chart(72), charts: charts(day: 168)) == nil)
        #expect(decode("", chart: chart(72), charts: charts(week: 96)) == nil)
        #expect(decode("", chart: chart(30)) == nil)

        // An export from before the other ranges has six hours and says nothing about the rest.
        let older = try #require(decode("", chart: chart(72)))
        #expect(older.chart(for: .sixHours) != nil)
        #expect(older.chart(for: .hour) == nil && older.chart(for: .day) == nil && older.chart(for: .week) == nil)
    }

    @Test func routingSplitIsMeasuredNeverInferred() throws {
        let empty = #"{"requests":0,"localRequests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        let split = #"{"requests":4,"localRequests":3,"tokens":130,"inputTokens":100,"cachedInputTokens":35}"#
        let allOffloaded = #"{"requests":2,"localRequests":0,"tokens":130,"inputTokens":100,"cachedInputTokens":null}"#
        let legacy = #"{"requests":1,"tokens":80,"inputTokens":60,"cachedInputTokens":null}"#
        func chart(_ first: String, _ second: String = empty) -> String {
            #"{"end":"2026-12-02T11:00:00Z","buckets":["# + ([first, second] + Array(repeating: empty, count: 22)).joined(separator: ",") + "]}"
        }

        let decoded = try #require(decode("", chart: chart(split, allOffloaded))?.chart)
        #expect(decoded.buckets[0].localShare == 0.75)
        #expect(decoded.buckets[0].offloadedRequests == 1)
        #expect(decoded.buckets[1].localShare == 0)
        #expect(decoded.buckets[2].localShare == nil)  // No requests: no denominator, not 0% or 100%.
        let totals = try #require(decoded.routingTotals)
        #expect(totals.local == 3)
        #expect(totals.offloaded == 3)

        // A bucket from before the split is unknown: it must not read as all-offloaded or all-local.
        let older = try #require(decode("", chart: chart(legacy))?.chart)
        #expect(older.buckets[0].localShare == nil)
        #expect(older.buckets[0].offloadedRequests == nil)
        #expect(older.routingTotals == nil)

        // One interval missing its split would understate a side, so there are no totals at all.
        let mixed = try #require(decode("", chart: chart(split, legacy))?.chart)
        #expect(mixed.routingTotals == nil)

        #expect(decode("", chart: chart(split.replacingOccurrences(of: #""localRequests":3"#, with: #""localRequests":5"#))) == nil)
        #expect(decode("", chart: chart(split.replacingOccurrences(of: #""localRequests":3"#, with: #""localRequests":-1"#))) == nil)
        #expect(decode("", chart: chart(empty.replacingOccurrences(of: #""localRequests":0"#, with: #""localRequests":1"#))) == nil)
    }

    @Test func tokenSplitFitsInsideTheTotalAndAgreesWithTheRequestSplit() throws {
        let empty = #"{"requests":0,"localRequests":0,"tokens":0,"localTokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        let split = #"{"requests":4,"localRequests":3,"tokens":130,"localTokens":100,"inputTokens":100,"cachedInputTokens":35}"#
        let uncounted = #"{"requests":2,"localRequests":1,"tokens":null,"localTokens":null,"inputTokens":null,"cachedInputTokens":null}"#
        func chart(_ first: String, _ second: String = empty) -> String {
            #"{"end":"2026-12-02T11:00:00Z","buckets":["# + ([first, second] + Array(repeating: empty, count: 22)).joined(separator: ",") + "]}"
        }

        let decoded = try #require(decode("", chart: chart(split))?.chart)
        #expect(decoded.hasTokenSplit)
        #expect(decoded.buckets[0].offloadedTokens == 30)
        #expect(decoded.buckets[1].offloadedTokens == 0)
        let totals = try #require(decoded.tokenTotals)
        #expect(totals.local == 100)
        #expect(totals.offloaded == 30)

        // An interval whose tokens were not all counted has no split, so a total across the
        // chart would understate one side: the chart reports none rather than a partial one.
        let partial = try #require(decode("", chart: chart(split, uncounted))?.chart)
        #expect(partial.buckets[1].offloadedTokens == nil)
        #expect(partial.tokenTotals == nil)

        // The legend still has a share: it is taken over the counted intervals only, and
        // the uncounted one is reported, never added as zero.
        let counted = try #require(partial.countedTokenTotals)
        #expect(counted.local == 100)
        #expect(counted.offloaded == 30)
        #expect(counted.skippedIntervals == 1)
        // With nothing left out the counted totals are the strict ones.
        let whole = try #require(decoded.countedTokenTotals)
        #expect(whole.local == 100 && whole.offloaded == 30 && whole.skippedIntervals == 0)
        // Intervals with no requests carry nothing to count, so they are not skipped.
        // Only uncounted intervals: nothing to share, so both sides are 0 of 0 and the
        // legend draws a dash. They are reported as left out, not summed as zero tokens.
        let none = try #require(decode("", chart: chart(uncounted, uncounted))?.chart?.countedTokenTotals)
        #expect(none.local == 0 && none.offloaded == 0 && none.skippedIntervals == 2)

        let older = split.replacingOccurrences(of: #""localTokens":100,"#, with: "")
        // A bucket from before the split is unknown: not all-offloaded, and not all-local.
        let legacy = try #require(decode("", chart: chart(older))?.chart)
        #expect(legacy.buckets[0].offloadedTokens == nil)
        #expect(legacy.tokenTotals == nil)
        // An interval with requests and no split is left out, never read as all-local or all-offloaded.
        let legacyCounted = try #require(legacy.countedTokenTotals)
        #expect(legacyCounted.local == 0 && legacyCounted.offloaded == 0 && legacyCounted.skippedIntervals == 1)
        // An export from before the split publishes none anywhere: nothing to count.
        let before = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        let beforeChart = #"{"end":"2026-12-02T11:00:00Z","buckets":["# + Array(repeating: before, count: 24).joined(separator: ",") + "]}"
        #expect(try #require(decode("", chart: beforeChart)?.chart).countedTokenTotals == nil)

        func rejected(_ from: String, _ to: String) -> Bool {
            decode("", chart: chart(split.replacingOccurrences(of: from, with: to))) == nil
        }
        #expect(rejected(#""localTokens":100"#, #""localTokens":131"#))
        #expect(rejected(#""localTokens":100"#, #""localTokens":-1"#))
        #expect(rejected(#""localRequests":3"#, #""localRequests":0"#))  // No local requests, yet local tokens.
        #expect(rejected(#""localRequests":3"#, #""localRequests":4"#))  // Nothing offloaded, yet offloaded tokens.
        // Every counted request carries tokens, so a side with requests cannot have none.
        #expect(rejected(#""localTokens":100"#, #""localTokens":0"#))    // Local requests, yet no local tokens.
        #expect(rejected(#""localTokens":100"#, #""localTokens":130"#))  // Offloaded requests, yet no offloaded tokens.
        #expect(decode("", chart: chart(older.replacingOccurrences(of: #""tokens":130,"#, with: #""tokens":null,"#)
            .replacingOccurrences(of: #""inputTokens":100"#, with: #""inputTokens":null"#)
            .replacingOccurrences(of: #""cachedInputTokens":35"#, with: #""cachedInputTokens":null"#)
            .replacingOccurrences(of: #""requests":4,"#, with: #""requests":4,"localTokens":5,"#))) == nil)
    }

    @Test func everyStrataDeploymentIsLocalAndOtherDeploymentsOnKnownRoutesAreOffloads() throws {
        func row(_ route: String, _ deployment: String, requests: Int = 3) -> String {
            #"{"requested":"\#(route)","servedBy":"\#(deployment)","requests":\#(requests),"inputTokens":100,"outputTokens":35}"#
        }
        let local = row("local-flash-next", "local-flash-next")
        let review = row("review-flash", "strata-review-flash", requests: 5)
        let hindsight = row("hindsight-flash", "strata-hindsight-flash")
        let qwen = row("qwen4-35b-a3b", "strata-qwen4-35b-a3b")
        let offload = row("review-flash", "opencode-go-delta-review-flash")

        let report = try #require(decode([local, review, hindsight, qwen, offload].joined(separator: ",")))
        #expect(report.requests == 17)
        #expect(report.inputTokens == 500)
        #expect(report.outputTokens == 175)
        // Strata serves every route that requested it, and the same route's other deployment is an offload.
        #expect(report.routes.filter(\.servedLocally).map(\.servedBy)
            == ["local-flash-next", "strata-review-flash", "strata-hindsight-flash", "strata-qwen4-35b-a3b"])
        #expect(report.routes.filter { !$0.servedLocally }.map(\.servedBy) == ["opencode-go-delta-review-flash"])
        #expect(Set(report.routes.map(\.id)).count == 5)  // One route, two deployments: distinct rows.

        // An export written before this change names only the old pairs, and still reads.
        #expect(decode(local + "," + review + "," + row("review-free", "strata-review-free")) != nil)

        #expect(decode(local + "," + local) == nil)
        #expect(decode(row("review-flash", "")) == nil)
        // A long deployment id is data, not a defect.
        #expect(decode(row("review-flash", String(repeating: "x", count: 200))) != nil)
        // A large fallback chain still reads: well past the old 16 KB cap, inside the new one.
        let many = (0..<120).map { row("review-flash", "offload-deployment-\($0)-review-flash") }
        #expect(decode(many.joined(separator: ",")) != nil)
        let tooMany = (0..<600).map { row("review-free", "offload-deployment-\($0)-" + String(repeating: "y", count: 200)) }
        #expect(decode(tooMany.joined(separator: ",")) == nil)
        #expect(decode(row("another-route", "strata-another-route")) == nil)
        #expect(!StrataUsageReport.isLocalDeployment("xstrata-review-flash"))
        #expect(!StrataUsageReport.isLocalDeployment("Strata-review-flash"))
        #expect(!StrataUsageReport.isLocalDeployment(""))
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
        // A zero output counter is a reading only beside a known input counter.
        let silent = #"{"requested":"review-free","servedBy":"strata-review-free","requests":1,"inputTokens":65,"outputTokens":0}"#
        #expect(decode(silent)?.outputTokens == 0)
        #expect(decode(silent.replacingOccurrences(of: "65", with: "null")) == nil)
    }
}
