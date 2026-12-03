import Foundation

/// A bounded report produced from successful LiteLLM spend rows. It cannot
/// establish the coverage of the gateway's logging during the report window.
public struct StrataUsageReport: Decodable, Equatable, Sendable {
    public struct Route: Decodable, Equatable, Sendable {
        public let requested: String
        public let servedBy: String
        public let requests: Int64
        public let inputTokens: Int64?
        public let outputTokens: Int64?
    }

    public struct Chart: Decodable, Equatable, Sendable {
        public struct Bucket: Decodable, Equatable, Sendable {
            public let requests: Int64
            public let tokens: Int64?
            public let inputTokens: Int64?
            public let cachedInputTokens: Int64?

            public var cacheRate: Double? {
                guard let inputTokens, inputTokens > 0, let cachedInputTokens else { return nil }
                return Double(cachedInputTokens) / Double(inputTokens)
            }

            fileprivate var isValid: Bool {
                if requests == 0 {
                    return tokens == 0 && inputTokens == nil && cachedInputTokens == nil
                }
                guard requests > 0, inputTokens.map({ $0 > 0 }) ?? true else { return false }
                if let tokens, !(inputTokens.map { tokens > $0 } ?? false) { return false }
                return cachedInputTokens.map { cached in
                    inputTokens.map { cached >= 0 && cached <= $0 } ?? false
                } ?? true
            }
        }

        public static let bucketDuration: TimeInterval = 15 * 60
        public static let bucketCount = 24
        public let end: Date
        public let buckets: [Bucket]

        public var start: Date {
            end.addingTimeInterval(-Self.bucketDuration * Double(Self.bucketCount))
        }

        fileprivate func isValid(windowStart: Date, windowEnd: Date) -> Bool {
            end <= windowEnd && windowEnd.timeIntervalSince(end) < Self.bucketDuration
                && end.timeIntervalSince1970.truncatingRemainder(dividingBy: Self.bucketDuration) == 0
                && start >= windowStart && buckets.count == Self.bucketCount && buckets.allSatisfy(\.isValid)
        }
    }

    public let version: Int
    public let generatedAt: Date
    public let windowStart: Date
    public let windowEnd: Date
    public let routes: [Route]
    public let chart: Chart?

    public enum Read: Equatable, Sendable {
        case missing
        case failed
        case report(StrataUsageReport)
    }

    private static let servingDeployments = [
        "local-flash-next": "local-flash-next",
        "review-flash": "strata-review-flash",
        "review-free": "strata-review-free",
    ]
    private static let maximumBytes = 16_384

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
              report.chart?.isValid(windowStart: report.windowStart, windowEnd: report.windowEnd) ?? true,
              report.routes.allSatisfy({ route in
                  servingDeployments[route.requested] == route.servedBy && route.requests > 0
                      && (route.inputTokens.map { $0 > 0 } ?? true)
                      && (route.outputTokens.map { $0 > 0 } ?? true)
              }),
              Set(report.routes.map(\.requested)).count == report.routes.count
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
