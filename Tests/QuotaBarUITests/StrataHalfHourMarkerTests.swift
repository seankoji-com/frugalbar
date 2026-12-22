import Foundation
import Testing
import QuotaBarCore
@testable import QuotaBarUI

struct StrataHalfHourMarkerTests {
    private func chart(endingAt end: String, count: Int = 24) throws -> StrataUsageReport.Chart {
        let empty = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        let buckets = Array(repeating: empty, count: count).joined(separator: ",")
        let formatter = ISO8601DateFormatter()
        let chartEnd = try #require(formatter.date(from: end))
        let windowEnd = formatter.string(from: chartEnd.addingTimeInterval(60))
        let windowStart = formatter.string(from: chartEnd.addingTimeInterval(-7 * 86_400))
        let data = Data("""
            {"version":1,"generatedAt":"\(windowEnd)","windowStart":"\(windowStart)","windowEnd":"\(windowEnd)",
             "routes":[],"chart":{"end":"\(end)","buckets":[\(buckets)]}}
            """.utf8)
        let report = try #require(StrataUsageReport.decode(data, now: chartEnd.addingTimeInterval(3_600)))
        return try #require(report.chart)
    }

    private func calendar(secondsFromGMT: Int) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: secondsFromGMT)!
        return calendar
    }

    @Test func rulesFallOnTheHalfHourWhicheverQuarterTheChartEndsOn() throws {
        let utc = calendar(secondsFromGMT: 0)
        // Ends on the hour: the interval boundaries 2, 4 … 22 are :00 and :30, and the
        // chart's own edges (0 and 24) carry no rule.
        let onTheHour = try chart(endingAt: "2026-12-03T07:00:00Z")
        #expect(onTheHour.halfHourBoundaries(calendar: utc) == Array(stride(from: 2, through: 22, by: 2)))
        // Ends a quarter past: the half hours are the other boundaries.
        let quarterPast = try chart(endingAt: "2026-12-03T07:15:00Z")
        #expect(quarterPast.halfHourBoundaries(calendar: utc) == Array(stride(from: 1, through: 23, by: 2)))
        #expect(onTheHour.halfHourBoundaries(calendar: utc).count == 11)
    }

    @Test func fiveMinuteIntervalsKeepOneRulePerHalfHour() throws {
        let utc = calendar(secondsFromGMT: 0)
        let onTheHour = try chart(endingAt: "2026-12-03T07:00:00Z", count: 72)
        #expect(onTheHour.halfHourBoundaries(calendar: utc) == Array(stride(from: 6, through: 66, by: 6)))
        let fivePast = try chart(endingAt: "2026-12-03T07:05:00Z", count: 72)
        #expect(fivePast.halfHourBoundaries(calendar: utc) == Array(stride(from: 5, through: 71, by: 6)))
    }

    @Test func aQuarterHourZoneMovesTheRulesWithItsLabels() throws {
        // Nepal is UTC+5:45, so a chart ending on the UTC hour ends at a local :45 and its
        // half hours are the odd boundaries. The time axis labels are local, so the rules must be.
        let onTheHour = try chart(endingAt: "2026-12-03T07:00:00Z")
        #expect(onTheHour.halfHourBoundaries(calendar: calendar(secondsFromGMT: 5 * 3_600 + 45 * 60))
                == Array(stride(from: 1, through: 23, by: 2)))
    }
}
