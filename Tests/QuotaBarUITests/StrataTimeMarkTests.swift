import AppKit
import Testing
import QuotaBarCore
@testable import QuotaBarUI

@MainActor
struct StrataTimeMarkTests {
    private func report(endingAt end: String, count: Int = 72) throws -> StrataUsageReport {
        let empty = #"{"requests":0,"tokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        func chart(_ count: Int) -> String {
            #"{"end":"\#(end)","buckets":["# + Array(repeating: empty, count: count).joined(separator: ",") + "]}"
        }
        let formatter = ISO8601DateFormatter()
        let chartEnd = try #require(formatter.date(from: end))
        let windowEnd = formatter.string(from: chartEnd.addingTimeInterval(60))
        let windowStart = formatter.string(from: chartEnd.addingTimeInterval(60 - 7 * 86_400))
        let others = count == 72 ? #"{"hour":\#(chart(30)),"day":\#(chart(96)),"week":\#(chart(168))}"# : "null"
        let data = Data("""
            {"version":1,"generatedAt":"\(windowEnd)","windowStart":"\(windowStart)","windowEnd":"\(windowEnd)",
             "routes":[],"chart":\(chart(count)),"charts":\(others)}
            """.utf8)
        return try #require(StrataUsageReport.decode(data, now: chartEnd.addingTimeInterval(3_600)))
    }

    private func marks(_ range: StrataUsageRange, endingAt end: String, offset: Int = 0,
                       locale: String = "en_AU") throws -> [StrataUsageReport.Chart.TimeMark] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offset)!
        return try #require(report(endingAt: end).chart(for: range))
            .timeMarks(calendar: calendar, locale: Locale(identifier: locale))
    }

    @Test func labelsSitOnRoundClockTimesWhereverTheExportEnded() throws {
        // The owner's own case: a chart that ends at 12:05am.
        let end = "2026-12-24T00:05:00Z"
        let hour = try marks(.hour, endingAt: end)
        #expect(hour.map(\.label) == [nil, "11:30pm", nil, "12am"])
        #expect(hour.map { Int(($0.position * 60).rounded()) } == [10, 25, 40, 55])

        let six = try marks(.sixHours, endingAt: end)
        #expect(six.count == 12)
        #expect(six.compactMap(\.label) == ["7pm", "8pm", "9pm", "10pm", "11pm", "12am"])

        #expect(try marks(.day, endingAt: end).compactMap(\.label)
                == ["3am", "6am", "9am", "12pm", "3pm", "6pm", "9pm", "12am"])
        #expect(try marks(.week, endingAt: end).compactMap(\.label)
                == ["Fri 18", "Sat 19", "Sun 20", "Mon 21", "Tue 22", "Wed 23", "Thu 24"])
    }

    @Test func theChartsOwnEdgesCarryNoRule() throws {
        // Ends on the hour, so both edges are round times.
        let six = try marks(.sixHours, endingAt: "2026-12-03T07:00:00Z")
        #expect(six.count == 11)
        #expect(six.allSatisfy { $0.position > 0 && $0.position < 1 })
        #expect(six.compactMap(\.label) == ["2am", "3am", "4am", "5am", "6am"])
    }

    @Test func aQuarterHourZoneMovesTheRulesWithItsLabels() throws {
        // Nepal is UTC+5:45, so a chart ending at 07:00 UTC ends at a local 12:45.
        let six = try marks(.sixHours, endingAt: "2026-12-03T07:00:00Z", offset: 5 * 3_600 + 45 * 60)
        #expect(six.compactMap(\.label) == ["7am", "8am", "9am", "10am", "11am", "12pm"])
        #expect(Int((six[0].position * 360).rounded()) == 15)
    }

    @Test func aLocaleWithoutAmAndPmKeepsItsMinutes() throws {
        // "23" alone would not read as a time.
        let hour = try marks(.hour, endingAt: "2026-12-24T00:05:00Z", locale: "de_DE")
        #expect(hour.compactMap(\.label) == ["23:30", "00:00"])
    }

    @Test func aLabelThatWouldTouchItsNeighbourIsDropped() throws {
        let day = try marks(.day, endingAt: "2026-12-24T00:05:00Z")
        let wide = StrataChartLayout.placedLabels(day, width: 247)
        #expect(wide.count == 8)
        let narrow = StrataChartLayout.placedLabels(day, width: 120)
        #expect(narrow.count < 8 && !narrow.isEmpty)
        for (left, right) in zip(narrow, narrow.dropFirst()) {
            #expect(right.x - left.x > CGFloat(left.text.count + right.text.count) * 2.6)
        }
        // A label under the left edge would run into the range rail.
        let edge = [StrataUsageReport.Chart.TimeMark(position: 0.01, label: "11:30pm")]
        #expect(StrataChartLayout.placedLabels(edge, width: 247).isEmpty)
    }

    @Test func closePeaksKeepTheirLabelsApartAndDistantOnesStayLevel() {
        #expect(StrataPeakLabels.offsets([10, 50]) == [4.5, 44.5])
        #expect(StrataPeakLabels.offsets([10, 12]) == [4.5, 15.5])
    }

    @Test func peakLabelsFitTheirColumn() {
        // Measured in the heavier weight, which Qwen4's own peak uses.
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        for value in [4_534_503, 35_941_728, 77_808_235, 137_400_000, 999_400_000, 102_100, 42] as [Double] {
            let label = StrataUsageMetric.tokens.peakLabel(value)
            let width = (label as NSString).size(withAttributes: [.font: font]).width
            #expect(width <= StrataChartLayout.sideWidth, "\(label) is \(width)pt")
        }
    }

    @Test func theWeekSaysItsCacheRateIsNotCollectedRatherThanLost() throws {
        func chart(_ count: Int) throws -> StrataUsageReport.Chart {
            let bucket = #"{"requests":4,"tokens":130,"inputTokens":100,"cachedInputTokens":null}"#
            let list = Array(repeating: bucket, count: count).joined(separator: ",")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(StrataUsageReport.Chart.self,
                                      from: Data(#"{"end":"2026-12-24T00:05:00Z","buckets":[\#(list)]}"#.utf8))
        }
        let week = try chart(168)
        let day = try chart(96)
        #expect(StrataUsageChart.emptyText(week, metric: .cacheRate) == "Cache rate covers up to 24 hours")
        #expect(StrataUsageChart.emptyText(day, metric: .cacheRate) == "Cache rate unavailable for these intervals")
        #expect(StrataUsageChart.emptyText(week, metric: .tokens) == "Tokens unavailable for these intervals")
    }

    @Test func aRangeTheExportLacksFallsBackToSixHours() throws {
        let current = try report(endingAt: "2026-12-24T00:05:00Z")
        #expect(StrataUsageRow.chart(in: current, for: .hour)?.range == .hour)
        #expect(StrataUsageRow.chart(in: current, for: .week)?.range == .week)
        // An exporter not yet reinstalled writes six hours only.
        let older = try report(endingAt: "2026-12-24T00:00:00Z", count: 24)
        #expect(StrataUsageRow.chart(in: older, for: .hour)?.range == .sixHours)
        #expect(StrataUsageRow.chart(in: nil, for: .hour) == nil)
    }
}
