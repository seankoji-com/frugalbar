import Foundation

/// The spans the Qwen4 card can chart.
public enum StrataUsageRange: String, CaseIterable, Identifiable, Sendable {
    case hour, sixHours, day, week

    public var id: String { rawValue }

    public var span: TimeInterval {
        switch self {
        case .hour: 3_600
        case .sixHours: 6 * 3_600
        case .day: 24 * 3_600
        case .week: 7 * 24 * 3_600
        }
    }
}

/// A bounded report produced from successful LiteLLM spend rows. It cannot
/// establish the coverage of the gateway's logging during the report window.
public struct StrataUsageReport: Decodable, Equatable, Sendable {
    public struct Route: Decodable, Equatable, Identifiable, Sendable {
        public let requested: String
        public let servedBy: String
        public let requests: Int64
        public let inputTokens: Int64?
        public let outputTokens: Int64?

        /// A route can be served by several deployments, so the route alone is not
        /// a row's identity.
        public var id: String { "\(requested)\u{0}\(servedBy)" }

        /// True when Qwen4 (Strata) served these requests. Mirrors `served_locally`
        /// in `scripts/strata-usage.sql`.
        public var servedLocally: Bool { StrataUsageReport.isLocalDeployment(servedBy) }
    }

    public struct Chart: Decodable, Equatable, Sendable {
        public struct Bucket: Decodable, Equatable, Sendable {
            public let requests: Int64
            public let tokens: Int64?
            public let inputTokens: Int64?
            public let cachedInputTokens: Int64?
            /// Requests the local deployment (Qwen4) served. The rest of `requests`
            /// were served by an offload deployment. Absent in exports written
            /// before the exporter split them, which is "unknown", never 0.
            public let localRequests: Int64?
            /// Tokens (input plus output) of the requests the local deployment served.
            /// Present only when `tokens` is, because a total that skipped a null
            /// counter cannot be split. Absent in older exports: unknown, never 0.
            public let localTokens: Int64?

            /// Tokens served away from the local deployment.
            public var offloadedTokens: Int64? {
                guard let tokens, let localTokens else { return nil }
                return tokens - localTokens
            }

            public var cacheRate: Double? {
                guard let inputTokens, inputTokens > 0, let cachedInputTokens else { return nil }
                return Double(cachedInputTokens) / Double(inputTokens)
            }

            /// Requests served away from the local deployment, or nil when the
            /// export did not say how the interval split.
            public var offloadedRequests: Int64? {
                localRequests.map { requests - $0 }
            }

            /// The local deployment's share of this interval's requests. Nil for an
            /// empty interval (no denominator) and for an export without the split.
            public var localShare: Double? {
                guard requests > 0, let localRequests else { return nil }
                return Double(localRequests) / Double(requests)
            }

            fileprivate var isValid: Bool {
                guard localRequests.map({ $0 >= 0 && $0 <= requests }) ?? true else { return false }
                if let localTokens {
                    guard let tokens, localTokens >= 0, localTokens <= tokens else { return false }
                    // Tokens can only come from requests, and the exporter only counts a
                    // request with input tokens and a known output figure. So no local requests
                    // means no local tokens, any local request means some, no offloaded
                    // requests means every token was local, and any offloaded one means some
                    // were not.
                    if let localRequests {
                        if (localRequests == 0) != (localTokens == 0) { return false }
                        if (localRequests == requests) != (localTokens == tokens) { return false }
                    }
                }
                if requests == 0 {
                    return tokens == 0 && inputTokens == nil && cachedInputTokens == nil
                }
                guard requests > 0, inputTokens.map({ $0 > 0 }) ?? true else { return false }
                if let tokens, !(inputTokens.map { tokens >= $0 } ?? false) { return false }
                return cachedInputTokens.map { cached in
                    inputTokens.map { cached >= 0 && cached <= $0 } ?? false
                } ?? true
            }
        }

        /// The range each interval count covers: 2-minute, 5-minute, 15-minute and hourly
        /// intervals. Six hours also reads the 24 that an exporter not yet reinstalled writes.
        /// Keep in step with `CHARTS` in `scripts/strata-usage-export.py` and `ranges` in
        /// `scripts/strata-usage.sql`; tests compare all three.
        static let ranges: [Int: StrataUsageRange] = [30: .hour, 72: .sixHours, 24: .sixHours, 96: .day, 168: .week]
        public let end: Date
        public let buckets: [Bucket]

        /// A decoded chart always has one of the counts above: `isValid` refuses any other.
        public var range: StrataUsageRange { Self.ranges[buckets.count] ?? .sixHours }

        public var bucketDuration: TimeInterval { range.span / Double(buckets.count) }

        public var start: Date { end.addingTimeInterval(-range.span) }

        /// Local and offloaded request totals across the chart, only when every
        /// interval published its split. One missing interval would understate a
        /// side, so a partial export reports no split at all.
        public var routingTotals: (local: Int64, offloaded: Int64)? {
            var local: Int64 = 0
            var offloaded: Int64 = 0
            for bucket in buckets {
                guard let bucketLocal = bucket.localRequests, let bucketOffloaded = bucket.offloadedRequests else {
                    return nil
                }
                // A hostile or corrupt export must not trap the popover on overflow.
                let (nextLocal, localOverflow) = local.addingReportingOverflow(bucketLocal)
                let (nextOffloaded, offloadedOverflow) = offloaded.addingReportingOverflow(bucketOffloaded)
                guard !localOverflow, !offloadedOverflow else { return nil }
                local = nextLocal
                offloaded = nextOffloaded
            }
            // Callers divide by local + offloaded.
            guard !local.addingReportingOverflow(offloaded).overflow else { return nil }
            return (local, offloaded)
        }

        /// True when any interval published its request split.
        public var hasRequestSplit: Bool {
            buckets.contains { $0.localRequests != nil }
        }

        /// True when any interval published its token split. A chart without one
        /// can only draw total tokens.
        public var hasTokenSplit: Bool {
            buckets.contains { $0.localTokens != nil }
        }

        /// Token totals by side across the chart, only when every interval measured
        /// its tokens and published their split. An interval that could not be
        /// counted would understate one side, so a partial chart gives no split.
        public var tokenTotals: (local: Int64, offloaded: Int64)? {
            var local: Int64 = 0
            var offloaded: Int64 = 0
            for bucket in buckets {
                guard let bucketLocal = bucket.localTokens, let bucketOffloaded = bucket.offloadedTokens else {
                    return nil
                }
                let (nextLocal, localOverflow) = local.addingReportingOverflow(bucketLocal)
                let (nextOffloaded, offloadedOverflow) = offloaded.addingReportingOverflow(bucketOffloaded)
                guard !localOverflow, !offloadedOverflow else { return nil }
                local = nextLocal
                offloaded = nextOffloaded
            }
            guard !local.addingReportingOverflow(offloaded).overflow else { return nil }
            return (local, offloaded)
        }

        /// Token totals by side across the intervals whose tokens were all counted and
        /// split, and how many intervals with requests were left out because they were
        /// not. A request without both counters cannot be given a token figure, and the
        /// interval's total is unknown, so it adds to neither side; the caller says so
        /// rather than drawing the sum as the whole range. Nil when no interval
        /// published a split (an export from before the split), because then there is
        /// nothing to count, and on overflow.
        public var countedTokenTotals: (local: Int64, offloaded: Int64, skippedIntervals: Int)? {
            guard hasTokenSplit else { return nil }
            var local: Int64 = 0
            var offloaded: Int64 = 0
            var skipped = 0
            for bucket in buckets {
                guard let bucketLocal = bucket.localTokens, let bucketOffloaded = bucket.offloadedTokens else {
                    if bucket.requests > 0 { skipped += 1 }
                    continue
                }
                let (nextLocal, localOverflow) = local.addingReportingOverflow(bucketLocal)
                let (nextOffloaded, offloadedOverflow) = offloaded.addingReportingOverflow(bucketOffloaded)
                guard !localOverflow, !offloadedOverflow else { return nil }
                local = nextLocal
                offloaded = nextOffloaded
            }
            guard !local.addingReportingOverflow(offloaded).overflow else { return nil }
            return (local, offloaded, skipped)
        }

        fileprivate func isValid(for expected: StrataUsageRange, windowStart: Date, windowEnd: Date) -> Bool {
            // Every chart ends at the newest complete five minutes, whatever its own interval.
            // The week's therefore starts up to five minutes before the window's seven days.
            let step: TimeInterval = buckets.count == 24 ? 900 : 300
            // The count comes first: the range and the interval length are derived from it.
            return Self.ranges[buckets.count] == expected
                && end <= windowEnd && windowEnd.timeIntervalSince(end) < step
                && end.timeIntervalSince1970.truncatingRemainder(dividingBy: step) == 0
                && start.addingTimeInterval(step) > windowStart && buckets.allSatisfy(\.isValid)
        }
    }

    /// The ranges beside six hours. Absent in exports from before they were added.
    public struct Charts: Decodable, Equatable, Sendable {
        public let hour: Chart?
        public let day: Chart?
        public let week: Chart?
    }

    public let version: Int
    public let generatedAt: Date
    public let windowStart: Date
    public let windowEnd: Date
    public let routes: [Route]
    /// Six hours.
    public let chart: Chart?
    public let charts: Charts?

    /// Nil when the export does not carry the range, which is not an empty range.
    public func chart(for range: StrataUsageRange) -> Chart? {
        switch range {
        case .hour: charts?.hour
        case .sixHours: chart
        case .day: charts?.day
        case .week: charts?.week
        }
    }

    public enum Read: Equatable, Sendable {
        case missing
        case failed
        case report(StrataUsageReport)
    }

    /// The gateway routes the exporter reads. Keep in step with `ROUTES` in
    /// `scripts/strata-usage-export.py` and the `model_group IN` list in
    /// `scripts/strata-usage.sql`; tests compare all three.
    static let knownRoutes: Set<String> = [
        "local-flash-next", "review-flash", "review-free", "hindsight-flash", "qwen4-35b-a3b",
    ]
    static let localDeploymentPrefix = "strata-"
    static let localDeployment = "local-flash-next"

    /// Every `strata-*` deployment, and the `local-flash-next` route's own deployment,
    /// is Qwen4. Any other deployment on a known route is an offload. The export
    /// records which deployment served a request, never why it was offloaded.
    static func isLocalDeployment(_ deployment: String) -> Bool {
        deployment == localDeployment || deployment.hasPrefix(localDeploymentPrefix)
    }

    /// A route now lists every deployment that served it, so the report grows with the
    /// gateway's fallback chain. The live export was about 7 KB with 24 rows, and the four
    /// charts add about 55 KB. Keep in step with `MAX_REPORT_BYTES` in
    /// `scripts/strata-usage-export.py`.
    static let maximumBytes = 131_072

    public var requests: Int64? { total(routes.map { $0.requests }) }
    public var inputTokens: Int64? { total(routes.map(\.inputTokens)) }
    public var outputTokens: Int64? { total(routes.map(\.outputTokens)) }

    public static func read(from url: URL, now: Date) -> Read {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount: maximumBytes + 1) else { return .failed }
            return decode(data, now: now).map(Read.report) ?? .failed
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch {
            return .failed
        }
    }

    public static func decode(_ data: Data, now: Date) -> Self? {
        guard data.count <= maximumBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let report = try? decoder.decode(Self.self, from: data),
              report.version == 1,
              report.windowStart < report.windowEnd,
              report.windowEnd <= report.generatedAt,
              report.generatedAt <= now,
              StrataUsageRange.allCases.allSatisfy({ range in
                  report.chart(for: range)?
                      .isValid(for: range, windowStart: report.windowStart, windowEnd: report.windowEnd) ?? true
              }),
              report.routes.allSatisfy({ route in
                  knownRoutes.contains(route.requested)
                      && !route.servedBy.isEmpty
                      && route.requests > 0
                      && (route.inputTokens.map { $0 > 0 } ?? true)
                      && (route.outputTokens.map { $0 > 0 || ($0 == 0 && route.inputTokens != nil) } ?? true)
              }),
              Set(report.routes.map(\.id)).count == report.routes.count
        else { return nil }
        return report
    }

    private func total(_ values: [Int64?]) -> Int64? {
        guard !values.isEmpty else { return nil }
        var sum: Int64 = 0
        for value in values {
            guard let value else { return nil }
            let (next, overflow) = sum.addingReportingOverflow(value)
            guard !overflow else { return nil }
            sum = next
        }
        return sum
    }
}
