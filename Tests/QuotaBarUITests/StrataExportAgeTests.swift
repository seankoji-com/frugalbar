import Foundation
import Testing
import QuotaBarCore
@testable import QuotaBarUI

@MainActor
struct StrataExportAgeTests {
    // A six-hour chart has 72 buckets, or 24 from an exporter not yet reinstalled.
    private func report(buckets: Int?) throws -> StrataUsageReport {
        let empty = #"{"requests":0,"localRequests":0,"tokens":0,"localTokens":0,"inputTokens":null,"cachedInputTokens":null}"#
        var chart = ""
        if let buckets {
            let list = Array(repeating: empty, count: buckets).joined(separator: ",")
            chart = #","chart":{"end":"2026-12-02T11:00:00Z","buckets":["# + list + "]}"
        }
        let data = Data("""
            {"version":1,"generatedAt":"2026-12-02T11:01:00Z",
             "windowStart":"2026-11-25T11:01:00Z","windowEnd":"2026-12-02T11:01:00Z",
             "routes":[]\(chart)}
            """.utf8)
        return try #require(StrataUsageReport.decode(data, now: Date(timeIntervalSince1970: 1_796_209_500)))
    }

    @Test(arguments: [(72, 600.0), (24, 1_800.0), (nil, 1_800.0)] as [(Int?, Double)])
    func anExportIsOldAfterTwoOfItsOwnIntervals(buckets: Int?, limit: Double) throws {
        let report = try report(buckets: buckets)
        let justBefore = report.generatedAt.addingTimeInterval(limit - 1)
        let atLimit = report.generatedAt.addingTimeInterval(limit)
        #expect(!StrataUsageRow.isExportOld(report, now: justBefore))
        #expect(StrataUsageRow.isExportOld(report, now: atLimit))
    }
}
