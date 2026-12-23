import AppKit
import Security
import SwiftUI
import Testing
import Vision
import WebKit
@testable import QuotaBarCore
@testable import QuotaBarUI

// Opt-in offscreen renders of production views. Fixtures never enter a live store.
@Suite("UX renders", .enabled(if: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"] != nil))
@MainActor
struct UXRenderTests {
    @Test func renderStrataUsage() async throws {
        let output = try #require(ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"])
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let export = Data("""
            {"version":1,"generatedAt":"2026-12-02T11:01:00Z",
             "windowStart":"2026-11-25T11:00:00Z","windowEnd":"2026-12-02T11:00:00Z",
             "routes":[{"requested":"review-flash","servedBy":"strata-review-flash",
                        "requests":25,"inputTokens":240001,"outputTokens":null}]}
            """.utf8)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let report = try #require(StrataUsageReport.decode(export, now: now))
        for light in [false, true] {
            try await save(
                StrataUsageCard(report: report, readFailed: true).frame(width: 380),
                name: light ? "strata-usage-light" : "strata-usage", directory: directory, light: light
            )
        }
        let words = try renderedText("strata-usage", directory: directory)
        for label in ["Recorded Strata usage", "Last reading", "Unverified", "Unknown"] {
            #expect(words.contains { $0.contains(label) })
        }
        try await save(StrataUsageRow(report: report, readFailed: false,
                                     now: report.generatedAt.addingTimeInterval(2 * 900)).frame(width: 396),
                       name: "strata-older-export", directory: directory, light: true)
        #expect(try renderedText("strata-older-export", directory: directory).contains { $0.contains("Older export") })
        // This export has no chart, as from an exporter that ran every 15 minutes or less often.
        try await save(StrataUsageRow(report: report, readFailed: false,
                                     now: report.generatedAt.addingTimeInterval(2 * 900 - 60)).frame(width: 396),
                       name: "strata-current-export", directory: directory, light: true)
        #expect(try !renderedText("strata-current-export", directory: directory).contains { $0.contains("Older export") })

        let exportURL = directory.appendingPathComponent("strata-usage-fixture.json")
        try export.write(to: exportURL)
        let providers = GlanceFixtures.batchWithWallet.prefix(2).map { FixtureProvider(snapshot: $0) }
        let store = QuotaStore(manager: QuotaManager(providerFactory: { providers }), strataUsageURL: exportURL)
        await store.load()
        for light in [false, true] {
            let name = light ? "strata-usage-popover-light" : "strata-usage-popover"
            try await save(PopoverRootView(store: store, availableHeightProvider: { 1_100 }),
                           name: name, directory: directory, light: light)
            let popoverWords = try renderedText(name, directory: directory)
            #expect(popoverWords.contains { $0.contains("Qwen4") })
            #expect(popoverWords.contains { $0.contains("25 recorded requests") })
            #expect(popoverWords.contains { $0.contains("7 days to") })
            #expect(!popoverWords.contains { $0.contains("Back soonest") })
        }
        let history = QuotaHistoryStore(databaseURL: directory.appendingPathComponent("strata-history.sqlite3"))
        let codex = HistoryOverviewPresentation.Subject(id: "openai", vendor: .openai, name: "Codex")
        try await save(
            HistoryRootView(liveStore: history, sampleStore: history, initialTab: .tokens,
                            subjectSource: { ([codex], []) }, strataUsageURL: exportURL, clock: { now },
                            sampleMode: .explicit(false))
                .frame(width: 880, height: 560),
            name: "strata-usage-history", directory: directory, light: true
        )
        let historyWords = try renderedText("strata-usage-history", directory: directory)
        let strataHeading = try #require(historyWords.firstIndex { $0.contains("Recorded Strata usage") })
        let activityHeading = try #require(historyWords.firstIndex { $0.contains("Project Activity Breakdown") })
        #expect(strataHeading < activityHeading)
    }

    @Test func renderResetNews() async throws {
        let output = try #require(ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"])
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_796_185_800)
        let zone = try #require(TimeZone(identifier: "Australia/Sydney"))
        let restored = AIEvent(
            id: "restore", kind: .usageRestored, vendorId: .openai,
            title: "Codex weekly usage restored",
            detail: "Used fell from 100% to 0% and the window restarted early; one banked reset credit disappeared, so a reset token was likely used",
            occurredAt: now, observedAt: now, source: .quotaPoll
        )
        let vendor = AIEvent(
            id: "vendor", kind: .vendorReset, vendorId: .openai, title: "Codex reset", detail: nil,
            occurredAt: now.addingTimeInterval(-240), observedAt: now,
            source: .resetTracker(name: "claude-resets"), url: URL(string: "https://example.test/post")
        )
        let gemini = AIEvent(
            id: "gemini", kind: .vendorReset, vendorId: .gemini, title: "Antigravity Gemini reset for everyone",
            detail: nil, occurredAt: Date(timeIntervalSince1970: 1_796_105_992), observedAt: now,
            source: .resetTracker(name: "resetwhen-antigravity"),
            url: URL(string: "https://x.com/_mohansolo/status/2127648858826223888")
        )
        for light in [false, true] {
            let suffix = light ? "-light" : ""
            for (name, state) in [
                ("rows", ResetNewsState.loaded([restored, vendor, gemini])), ("empty", .loaded([])), ("failed", .readFailed),
            ] {
                try await save(
                    ResetNewsSection(state: state, now: now)
                        .environment(\.timeZone, zone)
                        .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth)
                        .background(Theme.surface),
                    name: "reset-news-\(name)\(suffix)", directory: directory, light: light
                )
            }
        }
        let rows = try renderedText("reset-news-rows", directory: directory)
        #expect(rows.contains { $0.contains("Codex weekly usage restored") })
        #expect(rows.contains { $0.contains("Vendor post") })
        #expect(rows.contains { $0.contains("Antigravity Gemini reset for everyone") })
        #expect(!rows.contains { $0.contains("likely used") })
        #expect(try renderedText("reset-news-empty", directory: directory).contains { $0.contains("No unusual resets") })
        #expect(try renderedText("reset-news-failed", directory: directory).contains { $0.contains("read reset history") })
    }

    @Test func renderStrataCharts() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Synthetic traffic with separate token and request peaks, plus a cache gap.
        let activity = [3, 5, 2, 7, 9, 4, 5, 11, 24, 18, 6, 4, 12, 42, 27, 15, 8, 5, 21, 33, 18, 11, 17, 25]
        let buckets = activity.flatMap { [$0, $0 + 2, max(1, $0 - 2)] }.enumerated().map { index, requests in
            let input = requests * 2_000
            let output = index == 19 ? 68_000 : requests * 320
            let cached = index == 16 ? "null" : "\(input * (index == 13 ? 84 : 40 + index / 3) / 100)"
            // Qwen4 takes most traffic; busy periods and one empty-ish stretch push work to DSF.
            let local = index == 8 || index == 13 ? requests / 3 : index == 19 ? 0 : requests - requests / 5
            let tokens = input + output
            return """
                {"requests":\(requests),"localRequests":\(local),"tokens":\(tokens),
                 "localTokens":\(tokens * local / requests),
                 "inputTokens":\(input),"cachedInputTokens":\(cached)}
                """
        }.joined(separator: ",")
        let data = Data("""
            {"version":1,"generatedAt":"2026-12-03T07:01:00Z",
             "windowStart":"2026-11-26T07:01:00Z","windowEnd":"2026-12-03T07:01:00Z",
             "routes":[],"chart":{"end":"2026-12-03T07:00:00Z","buckets":[\(buckets)]}}
            """.utf8)
        let now = Date(timeIntervalSince1970: 1_796_281_320)

        // Every range, ending five minutes past the hour so the rules sit off the edges, with
        // some intervals whose tokens were not all counted.
        func rangeChart(_ count: Int, scale: Int) -> String {
            let list = (0..<count).map { index in
                let requests = activity[(index * 7 + index / 5) % activity.count]
                guard index % 23 != 11 else {
                    return #"{"requests":\#(requests),"localRequests":0,"tokens":null,"localTokens":null,"inputTokens":null,"cachedInputTokens":null}"#
                }
                let input = requests * scale
                let local = max(1, requests / 4)
                return #"{"requests":\#(requests),"localRequests":\#(local),"tokens":\#(input + requests * 10),"localTokens":\#((input + requests * 10) * local / requests),"inputTokens":\#(input),"cachedInputTokens":\#(input / 2)}"#
            }
            return #"{"end":"2026-12-03T07:05:00Z","buckets":["# + list.joined(separator: ",") + "]}"
        }
        let everyRange = Data("""
            {"version":1,"generatedAt":"2026-12-03T07:06:00Z",
             "windowStart":"2026-11-26T07:06:00Z","windowEnd":"2026-12-03T07:06:00Z",
             "routes":[],"chart":\(rangeChart(72, scale: 300_000)),
             "charts":{"hour":\(rangeChart(30, scale: 40_000)),"day":\(rangeChart(96, scale: 600_000)),"week":\(rangeChart(168, scale: 3_000_000))}}
            """.utf8)
        let ranges = try #require(StrataUsageReport.decode(everyRange, now: now.addingTimeInterval(300)))
        for range in StrataUsageRange.allCases {
            for light in [false, true] {
                let name = "strata-range-\(range.id)\(light ? "-light" : "")"
                try await save(StrataUsageRow(report: ranges, readFailed: false, now: now, initialRange: range)
                    .frame(width: PopoverRootView.popoverWidth - 2 * Theme.edgeMargin),
                               name: name, directory: directory, light: light)
                let words = try renderedText(name, directory: directory)
                for label in ["Qwen4", "DSF", "peak"] {
                    #expect(words.contains { $0.contains(label) }, "\(words)")
                }
                // The footnote is gone (owner, 24 Dec 2026); the shading and tooltip remain.
                #expect(!words.contains { $0.contains("Incomplete") || $0.contains("omit") }, "\(words)")
            }
        }
        let report = try #require(StrataUsageReport.decode(data, now: now))
        let chart = try #require(report.chart)
        // The card's real width in the popover, and a narrow one that has to stack.
        let cardWidth = PopoverRootView.popoverWidth - 2 * Theme.edgeMargin
        for width in [cardWidth, 300.0] {
            let name = width == cardWidth ? "strata-chart-row" : "strata-chart-row-narrow"
            try await save(StrataUsageRow(report: report, readFailed: false, now: now).frame(width: width),
                           name: name, directory: directory, light: true)
            let row = try renderedText(name, directory: directory)
            for label in ["Qwen4", "Tokens", "Requests", "Cache rate", "peak", "DSF"] {
                #expect(row.contains { $0.contains(label) })
            }
            #expect(!row.contains { $0.contains("Strata usage") })
        }
        for metric in [StrataUsageMetric.requests, .cacheRate] {
            let name = "strata-chart-row-\(metric.id)"
            try await save(StrataUsageRow(report: report, readFailed: false, now: now, initialMetric: metric)
                .frame(width: 396), name: name, directory: directory, light: true)
            #expect(try renderedText(name, directory: directory).contains { $0.contains("peak") })
        }
        let exportURL = directory.appendingPathComponent("strata-chart-fixture.json")
        try data.write(to: exportURL)
        let providers = GlanceFixtures.batchWithWallet.prefix(2).map { FixtureProvider(snapshot: $0) }
        let store = QuotaStore(manager: QuotaManager(providerFactory: { providers }), strataUsageURL: exportURL)
        await store.load()
        for light in [false, true] {
            let name = light ? "strata-chart-popover-light" : "strata-chart-popover"
            try await save(PopoverRootView(store: store, availableHeightProvider: { 1_100 }),
                           name: name, directory: directory, light: light)
            let words = try renderedText(name, directory: directory)
            for label in ["Subscriptions", "Wallet", "Qwen4", "Cache rate", "peak"] {
                #expect(words.contains { $0.contains(label) })
            }
        }
        // Stacked areas for the metrics that carry a Qwen4 / DSF split.
        for metric in [StrataUsageMetric.tokens, .requests] {
            #expect(QwenStackedAreaChart.canSplit(chart, metric: metric))
            for light in [false, true] {
                let name = "strata-chart-\(metric.id)\(light ? "-light" : "")"
                try await save(GlanceCard { QwenStackedAreaChart(chart: chart, metric: metric).padding(12) }
                    .frame(width: 396), name: name, directory: directory, light: light)
                let words = try renderedText(name, directory: directory)
                for label in ["Qwen4", "DSF", "peak"] {
                    #expect(words.contains { $0.contains(label) })
                }
            }
        }
        let line = "strata-chart-\(StrataUsageMetric.cacheRate.id)"
        try await save(GlanceCard { StrataUsageChart(chart: chart, metric: .cacheRate).padding(12) }
            .frame(width: 396), name: line, directory: directory)
        #expect(try renderedText(line, directory: directory).contains { $0.contains("peak") })

        // An export from before the exporter split the traffic cannot say how it routed,
        // so the row keeps the plain totals instead of inventing a split.
        let older = Data(String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: #""local(Requests|Tokens)":\d+,"#, with: "", options: .regularExpression).utf8)
        let olderReport = try #require(StrataUsageReport.decode(older, now: now))
        let olderChart = try #require(olderReport.chart)
        for metric in [StrataUsageMetric.tokens, .requests] {
            #expect(!QwenStackedAreaChart.canSplit(olderChart, metric: metric))
        }
        try await save(StrataUsageRow(report: olderReport, readFailed: false, now: now).frame(width: 396),
                       name: "strata-chart-row-older", directory: directory, light: true)
        let olderWords = try renderedText("strata-chart-row-older", directory: directory)
        #expect(olderWords.contains { $0.contains("peak") })
        // No legend share is invented, and the line says it covers every model.
        #expect(!olderWords.contains { $0.range(of: #"(DSF|Qwen4)\s*(—|\d)"#, options: .regularExpression) != nil })
        #expect(olderWords.contains { $0.contains("combined") })

        // Intervals with uncounted tokens leave gaps, so a counted one stands alone as a
        // narrow column: one served only by DSF, one split.
        let gap = #"{"requests":2,"localRequests":1,"tokens":null,"localTokens":null,"inputTokens":null,"cachedInputTokens":null}"#
        let onlyDSF = #"{"requests":2,"localRequests":0,"tokens":130000,"localTokens":0,"inputTokens":100000,"cachedInputTokens":null}"#
        let mixed = #"{"requests":4,"localRequests":3,"tokens":90000,"localTokens":60000,"inputTokens":70000,"cachedInputTokens":null}"#
        // A sliver of Qwen4-only traffic next to the 130K peak is under a point tall.
        let sliver = #"{"requests":1,"localRequests":1,"tokens":1000,"localTokens":1000,"inputTokens":600,"cachedInputTokens":null}"#
        let lone = (0..<72).map { $0 == 5 ? onlyDSF : $0 == 12 ? mixed : $0 == 18 ? sliver : gap }.joined(separator: ",")
        let loneData = Data(String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: #"(?s)"buckets":\[.*\]\}\}"#, with: #""buckets":[\#(lone)]}}"#,
                                  options: .regularExpression).utf8)
        let loneChart = try #require(StrataUsageReport.decode(loneData, now: now)?.chart)
        #expect(QwenStackedAreaChart.canSplit(loneChart, metric: .tokens))
        for light in [false, true] {
            let name = "strata-chart-lone\(light ? "-light" : "")"
            try await save(GlanceCard { QwenStackedAreaChart(chart: loneChart, metric: .tokens).padding(12) }
                .frame(width: 396), name: name, directory: directory, light: light)
            let words = try renderedText(name, directory: directory)
            #expect(words.contains { $0.contains("peak") })
            // 69 intervals were not fully counted, yet the counted ones still give a share
            // (with the reason in the tooltip) rather than a dash on both sides.
            #expect(words.contains { $0.range(of: #"Qwen4\s*\d+%"#, options: .regularExpression) != nil }, "\(words)")
            #expect(words.contains { $0.contains("DSF") }, "\(words)")
            #expect(!words.contains { $0.range(of: #"(DSF|Qwen4)\s*—"#, options: .regularExpression) != nil }, "\(words)")
        }
        // The wording is asserted on the legend itself, not on OCR of the image.
        let loneLegend = QwenStackedAreaChart.legend(loneChart, metric: .tokens)
        #expect(loneLegend.qwenShare == "28%" && loneLegend.offloadShare == "72%")
        #expect(loneLegend.help?.hasPrefix("69 intervals") == true)
    }

    @Test func renderGoogleDeveloperGrant() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        let account = GoogleDeveloperGrant.Account(email: "grant@example.test", billingID: "000000-AAAAAA-BBBBBB")
        let grant = GoogleDeveloperGrant(account: account, currency: "AUD", total: 14, remaining: 8.25,
                                         expiresAt: now.addingTimeInterval(86_400))
        let snapshots = GlancePresentation(snapshots: GlanceFixtures.batchWithWallet, now: now).walletSnapshots
        for (name, failure) in [
            ("wallet-google-grant", nil as GoogleDeveloperGrant.Failure?),
            ("wallet-google-grant-account-changed", .wrongAccount),
            ("wallet-google-grant-last-reading", .offline),
        ] {
            let wallet = WalletPresentation(snapshots: snapshots, now: now, googleAccount: account,
                                            googleGrant: grant, googleFailure: failure)
            try await save(WalletSection(presentation: wallet, now: now)
                .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
                name: name, directory: directory)
        }
        let stale = try renderedText("wallet-google-grant-last-reading", directory: directory)
        #expect(stale.contains { $0.contains("Last reading") }, "\(stale)")
        let changed = try renderedText("wallet-google-grant-account-changed", directory: directory)
        #expect(changed.contains { $0.contains("Reconnect in Settings") }, "\(changed)")
        let eur = GoogleDeveloperGrant(account: account, currency: "EUR", total: 300, remaining: 125,
                                       expiresAt: now.addingTimeInterval(14 * 86_400))
        let longAmountWallet = WalletPresentation(snapshots: snapshots, now: now, googleAccount: account,
                                                  googleGrant: eur)
        try await save(WalletSection(presentation: longAmountWallet, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "wallet-google-grant-long-amount", directory: directory)
        try await save(Form { GoogleDeveloperGrantSettings(session: .shared) }
            .formStyle(.grouped).frame(width: 520, height: 190),
            name: "settings-google-grant-disconnected", directory: directory)
    }

    /// The Wallet's balance trends (owner, 30 Nov 2026): each fills the meter
    /// column, from the bars' left edge to just short of its figure, at one
    /// width. Refuseless carries two equal readings, so its line is flat.
    @Test func renderWalletTrends() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        let refuseless = GlanceFixtures.balance("refuseless", .refuseless, "Refuseless", Decimal(string: "24.88")!)
        let snapshots = GlancePresentation(snapshots: GlanceFixtures.batchWithWallet + [refuseless], now: now).walletSnapshots
        let wallet = WalletPresentation(snapshots: snapshots, now: now)
        func readings(_ values: [Decimal]) -> [BalancePoint] {
            values.enumerated().map { BalancePoint(measuredAt: now.addingTimeInterval(Double($0.offset - values.count) * 600), value: $0.element) }
        }
        var series: [String: [BalancePoint]] = [:]
        for row in wallet.rows {
            guard let id = row.balanceSeriesID else { continue }
            series[id] = row.vendor == .openrouter ? readings([9, 9, 8, 6, 6, 5, 5.45])
                : readings([Decimal(string: "24.88")!, Decimal(string: "24.88")!])
        }
        try await save(WalletSection(presentation: wallet, balanceSeries: series, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "wallet-trends", directory: directory)
    }

    /// Zero is the floor of every balance trend and a zero balance is red (owner,
    /// 7 Dec 2026), from the figures in the owner's Wallet: DeepSeek overdrawn by a
    /// cent, OpenRouter drained to zero, Refuseless unchanged at a real balance.
    @Test func renderWalletZeroFloor() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        let snapshots = [
            GlanceFixtures.balance("deepseek", .deepseek, "DeepSeek", Decimal(string: "-0.01")!),
            GlanceFixtures.balance("openrouter", .openrouter, "OpenRouter", 0),
            GlanceFixtures.balance("refuseless", .refuseless, "Refuseless", Decimal(string: "24.46")!),
        ]
        let wallet = WalletPresentation(snapshots: GlancePresentation(snapshots: snapshots, now: now).walletSnapshots,
                                        now: now)
        func readings(_ values: [Decimal]) -> [BalancePoint] {
            values.enumerated().map { BalancePoint(measuredAt: now.addingTimeInterval(Double($0.offset - values.count) * 600), value: $0.element) }
        }
        var series: [String: [BalancePoint]] = [:]
        for row in wallet.rows {
            guard let id = row.balanceSeriesID else { continue }
            switch row.vendor {
            case .deepseek: series[id] = readings([Decimal(string: "-0.01")!, Decimal(string: "-0.01")!, Decimal(string: "-0.01")!])
            case .openrouter: series[id] = readings([9, 9, 8, 6, 6, 3, 0, 0])
            default: series[id] = readings([Decimal(string: "24.46")!, Decimal(string: "24.46")!])
            }
        }
        for light in [false, true] {
            try await save(WalletSection(presentation: wallet, balanceSeries: series, now: now)
                .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
                name: light ? "wallet-zero-floor-light" : "wallet-zero-floor", directory: directory, light: light)
        }
        #expect(wallet.rows.first { $0.vendor == .openrouter }?.tone == .exhausted)
        #expect(wallet.rows.first { $0.vendor == .deepseek }?.tone == .negative)
        #expect(wallet.rows.first { $0.vendor == .refuseless }?.tone == .normal)
    }

    /// A direct balance that could not be read shows its next step under the
    /// name (owner-facing review, 30 Nov 2026): a firewall block, a throttle,
    /// and a carried-over figure whose newest poll failed.
    @Test func renderWalletUnreadBalances() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        func unread(_ id: String, _ vendor: VendorIdentifier, _ name: String, _ reason: UnavailableReason) -> QuotaSnapshot {
            QuotaSnapshot(id: id, vendorId: vendor, displayName: name, category: .apiSpendAndCredits,
                metric: .subscription(tierName: reason.headline, renewalDate: nil),
                status: .unavailable(reason), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        }
        var carried = GlanceFixtures.balance("deepseek", .deepseek, "DeepSeek", Decimal(string: "12.34")!)
        carried.staleReading = StaleReading(reason: .rateLimited(retryAfter: nil), at: now)
        let snapshots = [
            unread("refuseless", .refuseless, "Refuseless",
                   .unsupported(RefuselessProvider.webPageRemedy)),
            unread("openrouter", .openrouter, "OpenRouter", .offline),
            carried,
        ]
        let wallet = WalletPresentation(
            snapshots: GlancePresentation(snapshots: snapshots, now: now).walletSnapshots, now: now)
        try await save(WalletSection(presentation: wallet, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "wallet-unread-balances", directory: directory)
    }

    /// Design B avatars, the single spent red across Command Code and OpenCode
    /// Go, a named Claude row carrying the linked monthly credit, and an
    /// two OpenDesign Go workspace rows.
    @Test func renderExhaustedAndNewRows() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = ClaudeAccountFixtures.now
        func bar(_ label: String, _ fraction: Double?, _ hours: Double, blocked: Bool = false) -> DualBarMetrics {
            let length: TimeInterval = label == "5H" ? QuotaWindow.fiveHours
                : label == "WK" ? QuotaWindow.week : 30 * 86400
            return DualBarMetrics(primaryFraction: fraction,
                expectedPaceFraction: DualBarMetrics.proRataPace(resetsAt: now.addingTimeInterval(hours * 3600),
                    windowLength: length, now: now), label: label,
                blockedColor: blocked ? "#ffb4ab" : nil, isBlocked: blocked,
                resetsAt: now.addingTimeInterval(hours * 3600), windowLength: length)
        }
        func snapshot(_ id: String, _ vendor: VendorIdentifier, _ plan: String?,
                      _ rows: [DualBarMetrics], name: String? = nil) -> QuotaSnapshot {
            QuotaSnapshot(id: id, vendorId: vendor, displayName: name ?? id, category: .aiSubscriptions,
                metric: .subscription(tierName: plan, renewalDate: nil), status: .measured(.none),
                resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
                row1: rows.first, row2: rows.dropFirst().first, row3: rows.dropFirst(2).first, planName: plan)
        }
        var primary = ClaudeAccountFixtures.snapshot(ClaudeAccountFixtures.personal, weekly: 0.42, fable: 0.18)
        primary.row1 = bar("5H", 0.12, 3)
        primary.row2 = bar("WK", 0.42, 4 * 24)
        primary.monthlyAPICredit = ClaudeMonthlyCredit(amountUSD: 200,
            nextGrantAt: now.addingTimeInterval(9 * 86400), measuredAt: now)
        let commandCode = snapshot("Command Code", .commandcode, "Pro", [bar("MO", 1, 13 * 24)])
        let workspaces = [
            snapshot("Alpha", .opencode, "OpenCode Go", [bar("WK", 1, 20, blocked: true), bar("MO", 0.50, 25 * 24)]),
            snapshot("Beta", .opencode, "OpenCode Go", [bar("5H", 0.16, 0.6), bar("WK", 0.20, 24)]),
        ]
        let openDesign = [
            snapshot(OpenDesignQuotaProvider.seriesID(workspaceID: "render-primary"), .opendesign,
                     "OpenDesign Go · Pro", [bar("5H", 0.08, 2), bar("WK", 0.31, 3 * 24)],
                     name: OpenDesignConnection.primary.displayName),
            snapshot(OpenDesignQuotaProvider.seriesID(workspaceID: "render-secondary"), .opendesign,
                     "OpenDesign Go · Pro", [bar("5H", 0.52, 1), bar("WK", 0.74, 4 * 24)],
                     name: OpenDesignConnection.secondary.displayName),
        ]
        try await save(livePopover([primary, commandCode] + workspaces + openDesign, expanded: .deepseek, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "exhausted-and-new-rows", directory: directory)
        try await save(SettingsView(store: nil, initialPane: .service(.opendesign), readsCredentials: false),
                       name: "settings-opendesign", directory: directory)
        try await save(HStack(spacing: 24) {
            VendorAvatarView(vendorId: .claude, status: .healthy, size: 28)
            VendorAvatarView(vendorId: .claude, status: .healthy, isExhausted: true,
                             exhaustedReset: "13d", showsResetOverlay: true, size: 28)
            VendorAvatarView(vendorId: .commandcode, status: .healthy, isExhausted: true,
                             showsResetOverlay: true, size: 28)
        }.padding(20).background(Theme.card), name: "exhausted-avatar", directory: directory)
    }

    @Test func renderClaudeAliasHistory() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = ClaudeAccountFixtures.now
        var account = ClaudeAccountFixtures.personal
        account.historyAliases = ["claude-account:previous-source"]
        let subject = HistoryOverviewPresentation.Subject(id: account.id, vendor: .claude,
            name: account.name, keys: account.historyKeys)
        let readings = account.historyKeys.reversed().enumerated().map { index, key in
            QuotaHistoryStore.ReadingRecord(vendor: key, barLabel: "WK",
                measuredAt: now.addingTimeInterval(index == 0 ? -1800 : 0), fraction: index == 0 ? 0.2 : 0.4,
                isBlocked: false, confidence: .measured, urgency: .none,
                resetsAt: now.addingTimeInterval(86400), windowLength: QuotaWindow.week, elapsedOnly: false)
        }
        let card = try #require(HistoryOverviewPresentation.overview(subjects: [subject], readings: readings).cards.first)
        try await save(HistoryOverviewCardView(card: card, isSelected: true, onSelect: {})
            .padding(12).frame(width: 260).background(Theme.surface),
            name: "claude-account-alias-overview", directory: directory)
    }

    @Test func renderAccountVisibility() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "AccountVisibilityRender.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = CLIProxyAuthFile(authIndex: "fixture", provider: "codex",
            email: "work@example.org", idToken: .init(chatgptPlanType: "plus"))
        CodexSource.saveProxy([file], in: defaults)
        CodexSource.saveLocal("local", available: true, in: defaults)
        let work = try #require(CodexSource.proxy(file))
        AccountVisibility.setHidden(true, id: work.id, aliases: [], in: defaults)
        try await save(Form {
            CodexSourcesView(current: CodexSource.identity("local", fallback: "local"), defaults: defaults)
            AntigravityAccountSettingsView(accounts: [
                AntigravityAccount(id: "fixture", badge: "1", sourceLabel: "Google", fallbackName: "This Mac", isPrimary: true)
            ], load: nil, saveNickname: { _, _ in })
        }.formStyle(.grouped).frame(width: 550, height: 530), name: "account-visibility", directory: directory)
    }

    @Test func renderClaudeAccountConfigurationB1() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "ClaudeAccountSettingsRender.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = ClaudeAccountStore.saveDiscovered(
            [ClaudeAccountFixtures.personal, ClaudeAccountFixtures.work], in: defaults)
        #expect(accounts.count == 2)
        try await save(Form {
            ClaudeAccountSettingsView(accounts: accounts, load: { ClaudeAccountStore.all(in: defaults) },
                saveNickname: { name, id in ClaudeAccountStore.setNickname(name, for: id, in: defaults) })
        }.formStyle(.grouped).frame(width: 550, height: 430),
            name: "claude-account-b1-settings", directory: directory)
        try await save(Form {
            ClaudeAccountSettingsView(accounts: [], load: nil,
                saveNickname: { _, _ in Issue.record("Fixture must not save a nickname") })
        }.formStyle(.grouped).frame(width: 550, height: 330),
            name: "claude-account-b1-settings-empty", directory: directory)
    }

    @Test func renderAgreedChatGPTLayout() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date()
        var snapshot = QuotaSnapshot(id: "openai", vendorId: .openai, displayName: "OpenAI",
            category: .aiSubscriptions, metric: .subscription(tierName: "Pro 200", renewalDate: nil),
            status: .measured(.none), resetsAt: now.addingTimeInterval(7 * 86_400),
            lastUpdated: now, auxiliaryInfo: nil,
            row1: DualBarMetrics(primaryFraction: 0.24, label: "WK", resetsAt: now.addingTimeInterval(7 * 86_400)),
            planName: "Pro 200")
        snapshot.resetCreditsAvailable = 2
        snapshot.resetCreditExpiries = [now.addingTimeInterval(20 * 86_400),
                                        now.addingTimeInterval(21 * 86_400)]
        snapshot.apiCredits = [APICreditEntry(id: "openai.api-credits", vendorId: .openai,
            label: "Usage credits", metric: .credits(remaining: 59_641, unitName: "credits"),
            creditGrant: OpenAICreditGrant(total: 75_000, expiresAt: now.addingTimeInterval(68 * 86_400)))]
        try await save(livePopover([snapshot], expanded: .openai, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "chatgpt-agreed-layout", directory: directory)
        snapshot.resetCreditsAvailable = 7
        snapshot.resetCreditExpiries = [now.addingTimeInterval(86_400), nil, now, now.addingTimeInterval(12 * 86_400)]
        snapshot.staleReading = StaleReading(reason: .offline, at: now)
        try await save(livePopover([snapshot], expanded: .openai, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "chatgpt-ticket-overflow-stale", directory: directory)
        try await save(Form { OpenAIAccountSettingsView(accountKey: "render-fixture") }
            .formStyle(.grouped).frame(width: 500, height: 360), name: "chatgpt-account-settings", directory: directory)
    }

    @Test func renderRestoredMuseTeamSelection() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "MusePortalRender.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(true, forKey: MusePortalSession.enabledKey)
        preferences.set("42", forKey: MusePortalSession.teamKey)
        let session = MusePortalSession(preferences: preferences, website: RenderPortalWebsite())
        #expect(session.teams.isEmpty && session.teamPickerOptions.map(\.id) == ["42"])
        try await save(MusePortalConnectionView(session: session), name: "muse-restored-team", directory: directory)
    }

    private final class RenderPortalWebsite: MusePortalWebsite {
        var webView: WKWebView? { nil }
        var isAtPortal: Bool { false }
        func open() { Issue.record("A render must not open the portal") }
        func host() {}
        func waitUntilPortal(id: UUID, complete: @escaping @MainActor @Sendable (Bool) -> Void) { complete(false) }
        func cancelPortalWait(id: UUID) {}
        func stop() {}
        func clear() async {}
        func evaluate(email: String, plan: String, teamID: String,
                      complete: @escaping @MainActor @Sendable (String?) -> Void) {
            Issue.record("A render must not request portal data")
            complete(nil)
        }
    }

    /// The popover as it is drawn now: Subscriptions with one group
    /// expanded, then the Wallet when anything carries a credit or balance.
    /// Fixtures render this rather than the legacy `MetricSectionView`, which
    /// the app draws only for developer limits and which omits every credit.
    private func livePopover(_ snapshots: [QuotaSnapshot], expanded: VendorIdentifier? = nil,
                             now: Date, balanceSeries: [String: [BalancePoint]] = [:]) -> some View {
        let wallet = WalletPresentation(
            snapshots: GlancePresentation(snapshots: snapshots, now: now).walletSnapshots, now: now)
        return VStack(spacing: Theme.sectionGap) {
            ProviderGridView(presentation: ProviderGridPresentation(
                snapshots: snapshots, serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now),
                expanded: expanded)
            if !wallet.rows.isEmpty {
                WalletSection(presentation: wallet, balanceSeries: balanceSeries, now: now)
            }
        }
    }

    private struct FixtureProvider: QuotaProvider {
        let snapshot: QuotaSnapshot
        var vendorId: VendorIdentifier { snapshot.vendorId }
        var displayName: String { snapshot.displayName }
        var category: MetricCategory { snapshot.category }
        var instanceID: String { snapshot.id }
        func fetchSnapshot() async throws -> QuotaSnapshot { snapshot }
    }

    /// The owner's 2 Dec 2026 screenshot: one usable Claude account beside
    /// three spent ones, Claude expanded. The 5H average takes Primary's week,
    /// the open group is one card, every row's rail carries its health, and no
    /// spent avatar wears a ring.
    @Test func renderClaudeGroupHealth() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        typealias F = GlanceFixtures
        var primary = F.claude(F.primary, [F.bar("WK", 0.52, resetsInHours: 96, windowHours: 168)])
        primary.claudeFiveHourInactive = true
        primary.scopedBars = [F.bar("Fable", 0.09, resetsInHours: 96, windowHours: 168)]
        let rows = [
            primary,
            F.claude(F.secondary, [F.bar("5H", 0, resetsInHours: nil, windowHours: 5),
                                   F.bar("WK", 1, resetsInHours: 48, windowHours: 168)]),
            F.agy(.antigravityClaude, F.burner, [F.bar("WK", 1, resetsInHours: 23, windowHours: 168)]),
            F.agy(.antigravityClaude, F.account2, [F.bar("WK", 1, resetsInHours: 30, windowHours: 168)]),
            F.snapshot("openai", .openai, "Codex", [F.bar("WK", 1, resetsInHours: 96, windowHours: 168)]),
            F.snapshot("commandcode", .commandcode, "Command Code", [
                F.bar("5H", 0.85, resetsInHours: 2, windowHours: 5),
                F.bar("WK", 0.4, resetsInHours: 100, windowHours: 168)]),
        ]
        try await save(livePopover(rows, expanded: .claude, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "claude-group-health", directory: directory)
        try await save(livePopover(rows, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "claude-group-health-collapsed", directory: directory)
        // The app follows the system appearance (owner, 2 Dec 2026).
        try await save(livePopover(rows, expanded: .claude, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "claude-group-health-light", directory: directory, light: true)
        // Every account spent: the group's countdown tag beside its rail
        // inside the open card (review of 2 Dec 2026).
        let allSpent = Array(rows.dropFirst())
        for light in [false, true] {
            try await save(livePopover(allSpent, expanded: .claude, now: now)
                .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
                name: "claude-group-all-spent\(light ? "-light" : "")", directory: directory, light: light)
        }
    }

    /// The inspector, History and the Tokens layout in both appearances: the
    /// app follows the system (owner, 2 Dec 2026), and until these only the
    /// popover grid had a light render. Each surface is saved as `<name>` and
    /// `<name>-light`.
    @Test func renderLightModeSurfaces() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Relative to the clock: the Events tab reads its range from it.
        // Nothing here asserts a duration.
        let now = Date()

        func bar(_ label: String, _ used: Double?, length: TimeInterval, resetsIn: TimeInterval,
                 isBlocked: Bool = false) -> DualBarMetrics {
            let reset = now.addingTimeInterval(resetsIn)
            return DualBarMetrics(
                primaryFraction: used,
                expectedPaceFraction: DualBarMetrics.proRataPace(resetsAt: reset, windowLength: length, now: now),
                label: label, isBlocked: isBlocked,
                usedText: used.map { "\(Int($0 * 100))% used" }, resetText: nil,
                resetsAt: reset, windowLength: length)
        }
        func snapshot(_ id: String, _ vendor: VendorIdentifier, _ name: String,
                      status: ProviderStatus = .measured(.none), bars: [DualBarMetrics]) -> QuotaSnapshot {
            var s = QuotaSnapshot(
                id: id, vendorId: vendor, displayName: name, category: .aiSubscriptions,
                metric: .percentage(usedFraction: bars.first?.primaryFraction ?? 0, displayDetails: nil),
                status: status, resetsAt: bars.first?.resetsAt, lastUpdated: now.addingTimeInterval(-90),
                auxiliaryInfo: nil,
                row1: bars.count > 0 ? bars[0] : nil, row2: bars.count > 1 ? bars[1] : nil)
            s.planName = "Review fixture"
            s.cliSource = "Review fixture"
            return s
        }

        // Claude's week is ahead of an even pace (62% used, 40% elapsed: a
        // lead past `aheadOfPaceLead` in the first half), so the inspector
        // draws its amber fill and pace tick.
        let claude = snapshot("claude", .claude, "Claude", bars: [
            bar("WK", 0.62, length: 7 * 86_400, resetsIn: 4.2 * 86_400),
            bar("5H", 0.18, length: 5 * 3600, resetsIn: 2.5 * 3600),
        ])
        // A window the vendor blocked part-way: striped to its 40% share.
        let blocked = snapshot("opencode.render-light", .opencode, "Go Alpha", status: .measured(.critical), bars: [
            bar("WK", 0.4, length: 7 * 86_400, resetsIn: 1 * 86_400, isBlocked: true),
            bar("MO", 0.88, length: 30 * 86_400, resetsIn: 2 * 86_400),
        ])

        let history = QuotaHistoryStore(
            databaseURL: directory.appendingPathComponent("light-fixture-\(UUID().uuidString).sqlite"))
        // A day of polls: the week climbs, and the 5H window fills from each
        // reset (every 18,000 s of the day) to 85% used before the next. A
        // charted point takes its band from its own window's share, so the
        // end of each 5H cycle, under 30% left, draws the warning marks.
        for step in stride(from: 86_400.0, through: 1800, by: -1800) {
            let t = 1 - step / 86_400
            let sinceFiveHourReset = (86_400 - step).truncatingRemainder(dividingBy: 18_000)
            let polled = snapshot("claude", .claude, "Claude", bars: [
                DualBarMetrics(primaryFraction: 0.30 + 0.32 * t, label: "WK",
                               resetsAt: claude.row1?.resetsAt, windowLength: 7 * 86_400),
                DualBarMetrics(primaryFraction: sinceFiveHourReset / 18_000 * 0.85, label: "5H", windowLength: 5 * 3600),
            ])
            try await history.record([polled], now: now.addingTimeInterval(-step))
        }
        let events: [AIEvent] = [
            // On a 5H reset of the fixture above: 86,400 − 14,400 = 4 × 18,000.
            (AIEventKind.usageReset, "5-hour window reset", -14_400.0),
            (.vendorReset, "Anthropic reset every account's weekly limit", -40_000),
            (.resetCreditGranted, "Reset credit granted", -60_000),
            (.usageRestored, "Usage restored before the published reset", -20_000),
            (.outageStarted, "Elevated errors on the API", -30_000),
            (.outageResolved, "Elevated errors on the API", -26_000),
            (.newModel, "claude-fable-5-2 is available on this account", -50_000),
        ].map { kind, title, offset in
            AIEvent(id: AIEvent.makeID(kind: kind, vendorId: .claude, components: ["light-render", title]),
                    kind: kind, vendorId: .claude, title: title, detail: nil,
                    occurredAt: now.addingTimeInterval(offset), observedAt: now.addingTimeInterval(offset),
                    source: .quotaPoll)
        }
        _ = try await history.recordEvents(events)
        let readings = try await history.fetchReadings(vendor: .claude)
        let segments = HistoryPresentation.segments(from: HistoryPresentation.consumptionReadings(readings))
        let markers = EventsPresentation.markerEvents(events, vendor: .claude, range: .last24Hours, now: now)
        #expect(markers.count == 4)
        let subjects = HistoryOverviewPresentation.subjects(
            order: [.claude], hidden: [], workspaces: [], claudeAccounts: [])

        // Several providers stacked across a day, so every layer's colour and
        // the total line are drawn over each other. Bucket starts sit on the
        // store's grid (`anchor + k * bucket`), as `fetchTokenUsage` returns
        // them: a start off that grid matches no plotted bucket (#243).
        let window = TokenUsagePresentation.window(range: .last24Hours, now: now)
        let bucket = TokenUsagePresentation.bucketSeconds(for: .last24Hours)
        let firstIndex = Int(window.since.timeIntervalSince(window.anchor)) / bucket
        var buckets: [QuotaHistoryStore.TokenBucket] = []
        for i in 0..<(86_400 / bucket) {
            let start = window.anchor.addingTimeInterval(Double((firstIndex + i) * bucket))
            let wave = 1 + sin(Double(i) / 3)
            buckets.append(.init(source: "claude_code", start: start, tokens: Int(40_000 * wave) + 8_000, records: 4))
            buckets.append(.init(source: "codex", start: start, tokens: Int(25_000 * (2 - wave)) + 5_000, records: 3))
            if i % 2 == 0 {
                buckets.append(.init(source: "opencode", start: start, tokens: 12_000 + i * 400, records: 2))
            }
        }
        let tokenChart = TokenUsagePresentation.chart(
            usage: .init(buckets: buckets, uncountedRecords: [:]),
            filters: WidgetFilters(layout: .tokens), hidden: [],
            configured: [.claude, .openai, .opencode, .gemini], ingestion: .complete, now: now)
        #expect(tokenChart.layers.map(\.vendorId) == [.claude, .openai, .opencode])
        // The plot draws an area, not only a legend total.
        let plottedPeak = tokenChart.peak
        #expect(plottedPeak > 100_000)

        for light in [false, true] {
            let suffix = light ? "-light" : ""
            // MARK: Inspector
            var inspector = MetricDetailModalView(
                snapshot: claude, readingsLoader: { [readings] _, _ in readings },
                eventsLoader: { _, _, _, _, _ in events }, onClose: {})
            inspector.maxBody = 1_400
            try await save(inspector.frame(width: 384, height: 1_400).background(Theme.surface),
                           name: "light-inspector-ahead\(suffix)", directory: directory, light: light)
            var blockedInspector = MetricDetailModalView(
                snapshot: blocked, readingsLoader: { _, _ in [] }, eventsLoader: { _, _, _, _, _ in [] }, onClose: {})
            blockedInspector.maxBody = 1_000
            try await save(blockedInspector.frame(width: 384, height: 900).background(Theme.surface),
                           name: "light-inspector-blocked\(suffix)", directory: directory, light: light)

            // MARK: History
            try await save(
                HistoryRootView(liveStore: history, sampleStore: history,
                                subjectSource: { (subjects, []) }, clock: { now }, sampleMode: .explicit(false))
                    .frame(width: 880, height: 760),
                name: "light-history-timeline\(suffix)", directory: directory, light: light)
            try await save(
                HistoryRootView(liveStore: history, sampleStore: history, initialTab: .events,
                                subjectSource: { (subjects, []) }, clock: { now }, sampleMode: .explicit(false))
                    .frame(width: 880, height: 760),
                name: "light-history-events\(suffix)", directory: directory, light: light)
            try await save(
                QuotaTimelineChart(segments: segments, timeRange: .last24Hours, markers: markers)
                    .padding(14).frame(width: 760, height: 300).background(Theme.card),
                name: "light-history-chart-markers\(suffix)", directory: directory, light: light)

            // MARK: Tokens
            try await save(TokenUsageChartView(chart: tokenChart, range: .last24Hours).padding(14)
                .frame(width: 360, height: 260).background(Theme.surface),
                name: "light-tokens-stacked\(suffix)", directory: directory, light: light)
        }
    }

    @Test func renderAntigravityPools() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func snapshot(_ vendor: VendorIdentifier, name: String, weekly: Double) -> QuotaSnapshot {
            let plan = vendor == .claude ? "Max" : vendor == .openai ? "Pro" : "Google AI Pro"
            return QuotaSnapshot(id: vendor.rawValue, vendorId: vendor, displayName: name,
                category: .aiSubscriptions, metric: .subscription(tierName: plan, renewalDate: nil),
                status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
                row1: DualBarMetrics(primaryFraction: weekly, label: "WK"), planName: plan)
        }
        var claude = snapshot(.antigravityClaude, name: "AGY Claude/GPT", weekly: 0.47)
        claude.row2 = DualBarMetrics(primaryFraction: 0.05, label: "5H")
        var codex = snapshot(.openai, name: "OpenAI", weekly: 0.8)
        codex.apiCredits = [APICreditEntry(id: "openai.api-credits", vendorId: .openai,
            label: "Usage credits", metric: .credits(remaining: Decimal(string: "60085.422977"), unitName: "credits"))]
        let rows = [claude, snapshot(.claude, name: "Claude", weekly: 0.38),
                    snapshot(.antigravityArgon, name: "AGY Argon", weekly: 0.51),
                    codex,
                    snapshot(.gemini, name: "Gemini", weekly: 0.6)]
        try await save(VStack(spacing: 12) {
            Text("Fixture · service groups, separate pools").font(.caption)
            livePopover(rows, expanded: .gemini, now: now)
        }.padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "agy-pools", directory: directory)
        let exhaustedRows = Array(rows.dropLast()) + [snapshot(.gemini, name: "Gemini", weekly: 1)]
        try await save(VStack(spacing: 12) {
            Text("Fixture · mixed exhaustion stays in its service").font(.caption)
            livePopover(exhaustedRows, expanded: .gemini, now: now)
        }.padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "agy-pools-exhausted", directory: directory)
        try await save(HStack(spacing: 16) {
            VendorAvatarView(vendorId: .antigravityClaude, status: .healthy, size: 28)
            VendorAvatarView(vendorId: .antigravityClaude, status: .healthy, isExhausted: true, size: 28)
            VendorAvatarView(vendorId: .antigravityClaude, status: .unavailable(.badResponse), size: 28)
            VendorAvatarView(vendorId: .claude, status: .healthy, size: 28)
        }.padding(12).background(Theme.surface), name: "agy-claude-icons", directory: directory)
    }

    /// The menu-bar title in each tone, and Subscriptions with stale, weak and
    /// unreadable pools.
    @Test func renderGlanceStates() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        func grid(_ snapshots: [QuotaSnapshot]) -> ProviderGridView {
            ProviderGridView(presentation: ProviderGridPresentation(
                snapshots: snapshots, serviceOrder: ProviderDisplayPreferences.defaultOrder, now: now))
        }

        func spent(_ hours: Double?) -> QuotaSnapshot {
            GlanceFixtures.snapshot("s\(hours ?? -1)", .opencode, "Spent",
                                    [GlanceFixtures.bar("WK", 1.0, resetsInHours: hours, windowHours: 168)])
        }
        let weak = GlanceFixtures.snapshot("w", .opencode, "Low",
                                           [GlanceFixtures.bar("WK", 0.88, resetsInHours: 100, windowHours: 168)])
        var stale = GlanceFixtures.snapshot("st", .claude, "Stale",
                                            [GlanceFixtures.bar("WK", 0.1, resetsInHours: 100, windowHours: 168)])
        stale.staleReading = StaleReading(reason: .rateLimited(retryAfter: nil), at: now)
        let states: [(String, [QuotaSnapshot])] = [
            ("pick", GlanceFixtures.batch), ("weak pick", [weak]),
            ("all spent", [spent(38)]), ("none confirmed", [spent(38), stale]),
        ]
        try await save(VStack(alignment: .leading, spacing: 8) {
            ForEach(states, id: \.0) { label, snaps in
                let title = MenuBarGlance.presentation(snapshots: snaps, now: now)
                HStack(spacing: 6) {
                    Text(label).font(.caption).foregroundStyle(Theme.outline).frame(width: 100, alignment: .leading)
                    if let vendor = title.vendor {
                        VendorAvatarView(vendorId: vendor, status: .measured(.none), size: 16)
                    } else if let symbol = title.symbolName {
                        Image(systemName: symbol).foregroundStyle(Color(nsColor: MenuBarGlance.color(for: title.tone)))
                    }
                    Text(title.text).font(.system(size: 11.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(nsColor: MenuBarGlance.color(for: title.tone)))
                }
            }
            grid([stale, weak])
        }.padding(12).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "glance-states", directory: directory)

        let unreadableClaude = [
            GlanceFixtures.snapshot("claude-account:primary", .claude, "Primary", [],
                                    status: .unavailable(.rateLimited(retryAfter: nil))),
            GlanceFixtures.snapshot("claude-account:secondary", .claude, "Secondary", [],
                                    status: .unavailable(.timedOut)),
        ]
        try await save(
            grid(unreadableClaude + [weak])
                .padding(Theme.edgeMargin)
                .frame(width: PopoverRootView.popoverWidth)
                .background(Theme.surface),
            name: "popover-claude-unreadable", directory: directory)
    }

    @Test func renderProviderGrid() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let presentation = ProviderGridPresentation(
            snapshots: GlanceFixtures.batchWithWallet, serviceOrder: ProviderDisplayPreferences.defaultOrder,
            now: GlanceFixtures.now
        )
        for vendor in [nil, .deepseek, .claude] as [VendorIdentifier?] {
            try await save(ProviderGridView(presentation: presentation, expanded: vendor)
                .padding(Theme.edgeMargin)
                .frame(width: PopoverRootView.popoverWidth)
                .background(Theme.surface),
                name: vendor == .claude ? "provider-grid-claude" :
                    vendor == nil ? "provider-grid-collapsed" : "provider-grid-expanded", directory: directory)
        }
        // The popover as drawn: Gemini expanded (Argon now sits in it, each
        // row naming its route), then the Wallet.
        let now = GlanceFixtures.now
        // The ChatGPT bonus as the owner's account had it on 24 Nov 2026:
        // 62,500 credits granted 55 days ago, 37 days to expiry, 44,135 left,
        // with the grant date saved so its even-use tick draws.
        var walletBatch = GlanceFixtures.batchWithWallet
        if let i = walletBatch.firstIndex(where: { $0.vendorId == .openai }) {
            walletBatch[i].apiCredits = [APICreditEntry(
                id: "openai.api-credits", vendorId: .openai, label: "Usage credits",
                metric: .credits(remaining: 44_135, unitName: "credits"),
                creditGrant: OpenAICreditGrant(total: 62_500, expiresAt: now.addingTimeInterval(37 * 86_400),
                                               grantedAt: now.addingTimeInterval(-55 * 86_400)))]
        }
        // A second Google account with its own Gemini API credit: two pools.
        if let i = walletBatch.firstIndex(where: {
            $0.vendorId == .gemini && $0.antigravityAccount?.id == GlanceFixtures.account2.id
        }) {
            walletBatch[i].geminiAPICredit = GeminiAPICredit(currencyCode: "AUD", monthlySpendCap: 14,
                                                             configuredAt: now.addingTimeInterval(-86_400))
        }
        let wallet = WalletPresentation(
            snapshots: GlancePresentation(snapshots: walletBatch, now: now).walletSnapshots, now: now)
        // A week of recorded balances for each balance line, so its trend draws.
        var series: [String: [BalancePoint]] = [:]
        for (index, id) in wallet.rows.compactMap(\.balanceSeriesID).enumerated() {
            series[id] = (0..<8).map { day in
                BalancePoint(measuredAt: now.addingTimeInterval(Double(day - 7) * 86_400),
                             value: Decimal(20 - day * (index + 1)) + Decimal(day % 3))
            }
        }
        try await save(VStack(spacing: Theme.sectionGap) {
            ProviderGridView(presentation: presentation, expanded: .claude)
            WalletSection(presentation: wallet, balanceSeries: series, now: now)
        }
        .padding(Theme.edgeMargin)
        .frame(width: PopoverRootView.popoverWidth)
        .background(Theme.surface), name: "provider-grid-gemini-wallet", directory: directory)
    }

    @Test func renderClaudeInactiveFiveHourWindow() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let primary = GlanceFixtures.claudeWithInactiveFiveHourWindow
        let secondary = GlanceFixtures.claude(GlanceFixtures.secondary, [
            GlanceFixtures.bar("5H", 1, resetsInHours: 3, windowHours: 5),
            GlanceFixtures.bar("WK", 0.55, resetsInHours: 120, windowHours: 168),
        ])
        let agy = [GlanceFixtures.burner, GlanceFixtures.account2].map { account in
            GlanceFixtures.agy(.antigravityClaude, account, [
                GlanceFixtures.bar("WK", 1, resetsInHours: 96, windowHours: 168),
            ])
        }
        let grid = ProviderGridPresentation(snapshots: [primary, secondary] + agy,
                                            serviceOrder: [.claude], now: GlanceFixtures.now)
        try await save(ProviderGridView(presentation: grid, expanded: .claude)
            .fixedSize(horizontal: false, vertical: true)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth)
            .background(Theme.surface), name: "claude-inactive-five-hour", directory: directory)
    }

    @Test func renderOpenAIGrantWallet() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        var snapshot = try #require(GlanceFixtures.batchWithWallet.first { $0.vendorId == .openai })
        snapshot.openAIMonthlyCredit = nil
        snapshot.openAIMonthlyCreditStatus = .noCurrentGrant
        let wallet = WalletPresentation(snapshots: [snapshot], now: now)
        try await save(WalletSection(presentation: wallet, now: now)
            .padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth)
            .background(Theme.surface), name: "wallet-openai-no-current-grant", directory: directory)
        let text = try renderedText("wallet-openai-no-current-grant", directory: directory)
        #expect(text.contains { $0.contains("No current monthly grant") }, "\(text)")
    }

    @Test func renderClaudeGrantWallet() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now

        var snapshots = GlanceFixtures.batchWithWallet
        let primary = try #require(snapshots.firstIndex { $0.claudeAccount?.id == GlanceFixtures.primary.id })
        snapshots[primary].scopedBars = []
        let grants = WalletPresentation(snapshots: snapshots, now: now)
        try await save(WalletSection(presentation: grants, now: now)
            .padding(Theme.edgeMargin)
            .frame(width: PopoverRootView.popoverWidth)
            .background(Theme.surface), name: "wallet-claude-grant", directory: directory)
        let grantText = try renderedText("wallet-claude-grant", directory: directory)
        // Claude's, Gemini's and ChatGPT's monthly API credits (owner, 7 Dec 2026).
        #expect(grantText.filter { $0 == "API Credit" }.count == 3, "\(grantText)")
        #expect(grantText.contains { $0.contains("Fable reset") }, "\(grantText)")
        #expect(grantText.contains { $0.contains("Bonus Credit") }, "\(grantText)")
        #expect(grantText.contains { $0.contains("$200.00 grant") }, "\(grantText)")
        #expect(grantText.contains { $0.contains("14% elapsed") }, "\(grantText)")
    }

    /// Three states v0.32.0's review checked by reading code only: the Gemini
    /// group expanded with each row naming its route, Wallet tags at full
    /// width beside their glyph-only form, and a spent Wallet credit bar.
    @Test func renderSubscriptionsWalletStates() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now

        // 1. Gemini expanded: account 1 read through this Mac's Google
        // sign-in (AGY), account 2 through the CLI Proxy.
        var routed = GlanceFixtures.batch
        for i in routed.indices where routed[i].vendorId == .gemini || routed[i].vendorId == .antigravityArgon {
            routed[i].cliSource = routed[i].antigravityAccount?.id == GlanceFixtures.burner.id
                ? "Google OAuth (this Mac)" : "CLI Proxy (localhost)"
        }
        let grid = ProviderGridPresentation(snapshots: routed, serviceOrder: ProviderDisplayPreferences.defaultOrder,
                                            now: now)
        let gemini = try #require(grid.groups.first { $0.id == .gemini })
        #expect(gemini.pools.map { "\($0.name) | \($0.source ?? "")" } == [
            "Account 1 | Gemini · AGY", "Account 1 | Argon · AGY",
            "Account 2 | Gemini · CLI Proxy", "Account 2 | Argon · CLI Proxy",
        ])
        try await save(ProviderGridView(presentation: grid, expanded: .gemini)
            .padding(Theme.edgeMargin)
            .frame(width: PopoverRootView.popoverWidth)
            .background(Theme.surface), name: "provider-grid-gemini-routes", directory: directory)
        // The presentation can be right while the view drops it, and the
        // offscreen accessibility tree is empty, so read the rendered pixels.
        let gridText = try renderedText("provider-grid-gemini-routes", directory: directory)
        #expect(gridText.filter { $0.contains("AGY") }.count == 2, "\(gridText)")
        #expect(gridText.filter { $0.contains("CLI Proxy") }.count == 2, "\(gridText)")

        // 2. Tags: short titles keep the word, long account names shrink the
        // tag to its glyph (pencil for configured, clock for last reading).
        var plainGemini = GlanceFixtures.snapshot("gemini", .gemini, "Gemini", plan: "Google AI Pro",
            [GlanceFixtures.bar("WK", 0.4, resetsInHours: 100, windowHours: 168)])
        plainGemini.geminiAPICredit = GeminiAPICredit(currencyCode: "AUD", monthlySpendCap: 25,
                                                      configuredAt: now.addingTimeInterval(-4 * 86_400))
        let longGoogle = AntigravityAccount(id: "agy-long", badge: "3", sourceLabel: "fixture",
            fallbackName: "research-burner-account@example.com", planName: "Google AI Pro")
        var longGemini = GlanceFixtures.agy(.gemini, longGoogle,
            [GlanceFixtures.bar("WK", 0.2, resetsInHours: 100, windowHours: 168)])
        longGemini.geminiAPICredit = GeminiAPICredit(currencyCode: "AUD", monthlySpendCap: 14,
                                                     configuredAt: now.addingTimeInterval(-86_400))
        var staleBalance = GlanceFixtures.balance("openrouter", .openrouter, "OpenRouter", Decimal(string: "8.50")!)
        staleBalance.staleReading = StaleReading(reason: .offline, at: now)
        let longClaude = ClaudeAccount(id: "claude-long", badge: "3", sourceLabel: "fixture",
                                       fallbackName: "Platform Engineering Shared Seat")
        var staleClaude = GlanceFixtures.claude(longClaude,
            [GlanceFixtures.bar("WK", 0.3, resetsInHours: 100, windowHours: 168)])
        // Stamped with its account as `ClaudeQuotaProvider` stamps a named
        // account's entries.
        staleClaude.apiCredits = [APICreditEntry(id: longClaude.id + "|claude.extra-usage", vendorId: .claude,
            label: "Extra usage", metric: .currency(balance: 42, limit: 200, spent: nil, currencyCode: "USD"),
            poolID: "claude.extra-usage", accountID: staleClaude.id, accountName: longClaude.name)]
        staleClaude.staleReading = StaleReading(reason: .offline, at: now)
        // Names long enough to push out the tag's word but short enough to
        // stay whole beside its glyph: the case the glyph exists for.
        let midGoogle = AntigravityAccount(id: "agy-mid", badge: "4", sourceLabel: "fixture",
            fallbackName: "Research", planName: "Google AI Pro")
        var midGemini = GlanceFixtures.agy(.gemini, midGoogle,
            [GlanceFixtures.bar("WK", 0.2, resetsInHours: 100, windowHours: 168)])
        midGemini.geminiAPICredit = GeminiAPICredit(currencyCode: "AUD", monthlySpendCap: 14,
                                                    configuredAt: now.addingTimeInterval(-86_400))
        let midClaude = ClaudeAccount(id: "claude-mid", badge: "4", sourceLabel: "fixture", fallbackName: "Ops")
        var midStale = GlanceFixtures.claude(midClaude,
            [GlanceFixtures.bar("WK", 0.3, resetsInHours: 100, windowHours: 168)])
        midStale.apiCredits = [APICreditEntry(id: midClaude.id + "|claude.extra-usage", vendorId: .claude,
            label: "Extra usage", metric: .currency(balance: 42, limit: 200, spent: nil, currencyCode: "USD"),
            poolID: "claude.extra-usage", accountID: midStale.id, accountName: midClaude.name)]
        midStale.staleReading = StaleReading(reason: .offline, at: now)
        let tagged = WalletPresentation(
            snapshots: [plainGemini, midGemini, longGemini, staleBalance, midStale, staleClaude], now: now)
        #expect(tagged.rows.map(\.title) == [
            "API Credit", "API Credit · Research", "API Credit · research-burner-account@example.com",
            "OpenRouter", "Claude Extra usage · Ops", "Claude Extra usage · Platform Engineering Shared Seat",
        ])
        // No CONFIGURED tag any more (owner, 26 Nov 2026): a typed figure's line
        // is only ever drawn for itself, so only carried-over reads are tagged.
        #expect(tagged.rows.map(\.tag) == [nil, nil, nil,
                                           "last reading", "last reading", "last reading"])
        try await save(WalletSection(presentation: tagged, now: now)
            .padding(Theme.edgeMargin)
            .frame(width: PopoverRootView.popoverWidth)
            .background(Theme.surface), name: "wallet-tags", directory: directory)
        // The word is drawn only where the title leaves room for it: once
        // each. The mid-length names stay whole beside their glyphs.
        let tagText = try renderedText("wallet-tags", directory: directory)
        #expect(!tagText.contains { $0.contains("CONFIGURED") }, "\(tagText)")
        #expect(tagText.filter { $0.contains("LAST READING") }.count == 1, "\(tagText)")
        #expect(tagText.contains { $0.contains("Research") }, "\(tagText)")
        #expect(tagText.contains { $0.contains("usage · Ops") || $0.contains("usage • Ops") }, "\(tagText)")

        // 3. Spent credits: ChatGPT bonus at 0 of 62,500 (grant date saved, so
        // the tick would draw if it were not spent), the Claude promo at $0
        // of $100, and an unspent monthly grant for contrast.
        var openai = GlanceFixtures.snapshot("openai", .openai, "OpenAI", plan: "Pro",
            [GlanceFixtures.bar("WK", 0.4, resetsInHours: 100, windowHours: 168)])
        openai.apiCredits = [APICreditEntry(id: "openai.api-credits", vendorId: .openai, label: "Usage credits",
            metric: .credits(remaining: 0, unitName: "credits"),
            creditGrant: OpenAICreditGrant(total: 62_500, expiresAt: now.addingTimeInterval(37 * 86_400),
                                           grantedAt: now.addingTimeInterval(-55 * 86_400)))]
        openai.openAIMonthlyCredit = OpenAIMonthlyCredit(
            grantUSD: 100, remainingUSD: 64, periodStart: now.addingTimeInterval(-4 * 86_400),
            periodEnd: now.addingTimeInterval(26 * 86_400), measuredAt: now)
        var claude = GlanceFixtures.snapshot("claude", .claude, "Claude", plan: "Max",
            [GlanceFixtures.bar("WK", 0.4, resetsInHours: 100, windowHours: 168)])
        claude.apiCredits = [APICreditEntry(id: "claude.promo-credit", vendorId: .claude, label: "Promo credit",
            metric: .currency(balance: 0, limit: 100, spent: nil, currencyCode: "USD"),
            currencyBasis: .prepaidCredit, monthlyPeriodEnd: now.addingTimeInterval(12 * 86_400))]
        let spent = WalletPresentation(snapshots: [openai, claude], now: now)
        let spentRows = spent.rows.filter { $0.tone == .exhausted }
        #expect(spentRows.count == 2)
        for row in spentRows {
            guard case .credit(let bar) = row.meter else { Issue.record("\(row.title) has no credit bar"); continue }
            #expect(GlancePresentation.window(for: bar, now: now).isSpent)
        }
        try await save(WalletSection(presentation: spent, now: now)
            .padding(Theme.edgeMargin)
            .frame(width: PopoverRootView.popoverWidth)
            .background(Theme.surface), name: "wallet-spent-credit", directory: directory)
    }

    /// The rebuilt detail view for a synthetic Gemini account, with a
    /// recorded climb in its weekly window so the recent-pace line shows.
    @Test func renderGlanceInspector() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        var gemini = try #require(GlanceFixtures.batchWithWallet.first {
            $0.vendorId == .gemini && $0.antigravityAccount?.id == GlanceFixtures.burner.id })
        gemini.auxiliaryInfo = "Models within this group: Gemini 4 Neon, Gemini 4 Hydrogen, Gemini 3.8 Flash"
        let wk = try #require(gemini.quotaBars.first { $0.label == "WK" })
        let readings = (0..<24).map { i in
            QuotaHistoryStore.ReadingRecord(vendor: gemini.id, barLabel: "WK",
                measuredAt: now.addingTimeInterval(-Double(23 - i) * 1800), fraction: 0.60 + Double(i) * 0.0048,
                isBlocked: false, confidence: .measured, urgency: .warning,
                resetsAt: wk.resetsAt, windowLength: wk.windowLength, elapsedOnly: false)
        }
        var inspector = MetricDetailModalView(snapshot: gemini, readingsLoader: { _, _ in readings },
            eventsLoader: { _, _, _, _, _ in [] }, onClose: {})
        inspector.maxBody = 1_200
        try await save(inspector.frame(width: PopoverRootView.popoverWidth, height: 1_000).background(Theme.surface),
                       name: "glance-inspector", directory: directory)
    }

    /// The widget's Story layout for Gemini · Burner and for a blocked pool.
    @Test func renderWidgetStory() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = GlanceFixtures.now
        let providers = GlanceFixtures.batch.map { FixtureProvider(snapshot: $0) }
        let store = QuotaStore(manager: QuotaManager(providerFactory: { providers }, displayPreferences: { .default }))
        await store.load()
        let burner = try #require(GlanceFixtures.batch.first {
            $0.vendorId == .gemini && $0.antigravityAccount?.id == GlanceFixtures.burner.id })
        let wk = try #require(burner.quotaBars.first { $0.label == "WK" })
        let readings = (0..<24).map { i in
            QuotaHistoryStore.ReadingRecord(vendor: burner.id, barLabel: "WK",
                measuredAt: now.addingTimeInterval(-Double(23 - i) * 1800), fraction: 0.60 + Double(i) * 0.0048,
                isBlocked: false, confidence: .measured, urgency: .warning,
                resetsAt: wk.resetsAt, windowLength: wk.windowLength, elapsedOnly: false)
        }
        for (name, id) in [("widget-story", burner.id), ("widget-story-blocked", "opencode-go:delta")] {
            try await save(ProviderStoryView(store: store, poolID: .constant(id),
                                             preloaded: (readings, []), now: now)
                .padding(14).frame(width: 360, height: 620).background(Theme.surface),
                name: name, directory: directory)
        }
    }

    /// The Settings Keychain vault banner in each state it can show (#186), at
    /// the width of the Settings content pane (780pt window minus the 190pt
    /// sidebar and divider).
    @Test func renderSettingsVaultBanner() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let states: [(VaultStatusSnapshot, Bool)] = [
            (VaultStatusSnapshot(state: .lockedOrDenied(errSecInteractionNotAllowed)), false),
            (VaultStatusSnapshot(state: .loaded, pendingLegacySyncKeys: [SyncSecretAccount.refreshToken],
                                 legacyScanSucceeded: true), false),
            (VaultStatusSnapshot(state: .loaded, legacyScanSucceeded: true, deferredWriteCount: 1), false),
            (VaultStatusSnapshot(state: .loaded, legacyScanSucceeded: true, deferredWriteCount: 1), true),
            (VaultStatusSnapshot(state: .corrupt), false),
        ]
        try await save(VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, entry in
                if let presentation = SettingsVaultBannerPresentation.make(from: entry.0) {
                    SettingsVaultBannerView(presentation: presentation, isBusy: entry.1, onAction: {})
                }
            }
        }
        .padding(.bottom, 12)
        .frame(width: 589)
        .background(Color(nsColor: .windowBackgroundColor)), name: "settings-vault-banner", directory: directory)
    }

    @Test func render() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_791_848_000)
        func snapshot(_ vendor: VendorIdentifier, _ name: String, _ fraction: Double) -> QuotaSnapshot {
            QuotaSnapshot(id: vendor == .opencode ? "opencode.gamma" : vendor.rawValue,
                vendorId: vendor, displayName: name, category: .aiSubscriptions,
                metric: .subscription(tierName: "Review fixture", renewalDate: nil), status: .measured(.none),
                resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
                row1: DualBarMetrics(primaryFraction: fraction, expectedPaceFraction: 0.5, label: "WK",
                    usedText: "\(Int(fraction * 100))% used", resetText: "Resets in 3d",
                    resetsAt: now.addingTimeInterval(3.5 * 86400), windowLength: 7 * 86400),
                row2: DualBarMetrics(primaryFraction: 0.2, label: "5H", usedText: "20% used",
                    resetText: "Resets in 1h", resetsAt: now.addingTimeInterval(3600)))
        }
        let snapshots = [snapshot(.claude, "Claude", 0.65), snapshot(.opencode, "OpenCode Go · Gamma workspace", 0.45),
                         snapshot(.commandcode, "Command Code", 0.9)] + soleMeters(now: now) + moneyRows(now: now)
        let checkTime = Date()
        var oldReading = QuotaSnapshot(id: "muse", vendorId: .muse, displayName: "Muse",
            category: .aiSubscriptions, metric: .percentage(usedFraction: 0.95, displayDetails: nil),
            status: .measured(.critical), resetsAt: nil,
            lastUpdated: checkTime.addingTimeInterval(-16 * 3_600), auxiliaryInfo: nil)
        oldReading.staleReading = StaleReading(reason: .badResponse, at: checkTime)
        let failedCheck = SystemHealthSummary.compute(from: [oldReading])
        try await save(VStack(spacing: 12) {
            Text("Footer · checking, checked with stale figures, not checked").font(.caption)
            FooterActionsView(summary: failedCheck, isRefreshing: true,
                onOpenSettings: {}, onQuit: {}, onRefresh: {})
            FooterActionsView(summary: failedCheck, isRefreshing: false,
                onOpenSettings: {}, onQuit: {}, onRefresh: {})
            FooterActionsView(summary: .compute(from: []), isRefreshing: false,
                onOpenSettings: {}, onQuit: {}, onRefresh: {})
        }.frame(width: 384).background(Theme.surface), name: "footer-refresh-stale", directory: directory)
        var subscription = snapshot(.openai, "OpenAI", 1)
        subscription.apiCredits = creditFixtures().filter(\.extendsSubscription)
        var staleSubscription = subscription
        staleSubscription.staleReading = StaleReading(
            reason: .unsupported("OpenAI returned no usage window"), at: now)
        try await save(VStack(spacing: 12) {
            Text("Subscription credits · current and failed poll").font(.caption)
            livePopover([subscription], expanded: .openai, now: now)
            livePopover([staleSubscription], expanded: .openai, now: now)
        }.padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "subscription-credits", directory: directory)
        var claudeMonthly = snapshot(.claude, "Claude", 0.65)
        claudeMonthly.monthlyAPICredit = try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"123.45","next_grant_at":"2027-02-15T14:49:22Z"}"#.utf8), now: Date())
        claudeMonthly.apiCredits = [APICreditEntry(id: "claude.promo-credit", vendorId: .claude,
            label: "Promo credit",
            metric: .currency(balance: 0, limit: 200, spent: nil, currencyCode: "USD"),
            currencyBasis: .prepaidCredit, monthlyPeriodEnd: Date().addingTimeInterval(11 * 86_400))]
        var staleMonthly = claudeMonthly
        staleMonthly.staleReading = StaleReading(reason: .rateLimited(
            retryAfter: Date().addingTimeInterval(300)), at: Date())
        staleMonthly.monthlyAPICredit = try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"123.45","next_grant_at":"2027-02-15T14:49:22Z"}"#.utf8), now: Date().addingTimeInterval(-600))
        staleMonthly.monthlyAPICredit?.refreshFailed = true
        try await save(VStack(spacing: 12) {
            Text("Usage credits · the entitlement is not repeated above it").font(.caption)
            livePopover([claudeMonthly, subscription], expanded: .claude, now: Date())
            livePopover([staleMonthly, staleSubscription], expanded: .claude, now: Date())
        }.padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "monthly-credit-and-openai", directory: directory)
        try await save(VStack(spacing: 12) {
            Text("Review fixtures · no live account data").font(.caption).foregroundStyle(Theme.outline)
            livePopover(snapshots, expanded: .claude, now: now, balanceSeries: balanceFixtures(now: now))
            FooterActionsView(summary: .compute(from: snapshots), isRefreshing: false,
                onOpenSettings: {}, onQuit: {}, onRefresh: {})
        }.padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "popover", directory: directory)
        try await save(MetricDetailModalView(snapshot: snapshots[1], readingsLoader: { _, _ in [] },
            eventsLoader: { _, _, _, _, _ in [] }, balanceLoader: { _, _, _, _ in [] }, onClose: {}).frame(width: 384, height: 400),
            name: "inspector-short", directory: directory)
        // The inspector's balance card, against a money row that has a month of
        // recorded history — the surface the inline strip only gestures at.
        let balanceHistory = balanceFixtures(now: now)
        var balanceInspector = MetricDetailModalView(
            snapshot: snapshots.first { $0.id == "openrouter" }!, readingsLoader: { _, _ in [] },
            eventsLoader: { _, _, _, _, _ in [] },
            balanceLoader: { id, _, _, _ in balanceHistory[id] }, onClose: {})
        balanceInspector.maxBody = 1_400
        try await save(balanceInspector.frame(width: 384, height: 1_200).background(Theme.surface),
            name: "inspector-balance", directory: directory)

        // The balance read failed for every series the snapshot publishes. The
        // card is still drawn, and says the failure: gating it on the
        // successful reads alone hid it entirely and presented the failure as
        // "this provider publishes no balance".
        var balanceUnreadable = MetricDetailModalView(
            snapshot: snapshots.first { $0.id == "openrouter" }!, readingsLoader: { _, _ in [] },
            eventsLoader: { _, _, _, _, _ in [] },
            balanceLoader: { _, _, _, _ in nil }, onClose: {})
        balanceUnreadable.maxBody = 1_000
        try await save(balanceUnreadable.frame(width: 384, height: 700).background(Theme.surface),
            name: "inspector-balance-unreadable", directory: directory)

        // The same card for a credit *count*: charted in credits, with the axis
        // labelled in credits — never converted to money.
        var creditsHost = QuotaSnapshot(
            id: "openai", vendorId: .openai, displayName: "OpenAI", category: .aiSubscriptions,
            metric: .subscription(tierName: "Plus", renewalDate: nil), status: .measured(.none),
            resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        creditsHost.apiCredits = [creditFixtures()[0]]
        var creditsInspector = MetricDetailModalView(
            snapshot: creditsHost, readingsLoader: { _, _ in [] },
            eventsLoader: { _, _, _, _, _ in [] },
            balanceLoader: { id, _, _, _ in balanceHistory[id] }, onClose: {})
        creditsInspector.maxBody = 1_200
        try await save(creditsInspector.frame(width: 384, height: 1_000).background(Theme.surface),
            name: "inspector-balance-credits", directory: directory)
        let history = QuotaHistoryStore(databaseURL: directory.appendingPathComponent("fixture.sqlite"))
        try await save(QuotaTimelineChart(segments: [], timeRange: .last7Days)
            .frame(width: 640, height: 240).background(Theme.card),
            name: "history-empty", directory: directory)
        try await save(EventsListView(store: history, isSampleMode: false)
            .frame(width: 640, height: 320).background(Theme.surface),
            name: "events-empty", directory: directory)
        try await save(HistoryRootView(liveStore: history, sampleStore: history).frame(width: 640, height: 460),
                 name: "history-minimum", directory: directory)
        let graphQL = QuotaSnapshot(id: "github_graphql", vendorId: .githubGraphql, displayName: "GitHub GraphQL",
            category: .developerLimits, metric: .count(remaining: 600, limit: 1000, unitName: "points"),
            status: .measured(.none), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
            row1: DualBarMetrics(primaryFraction: 0.4, label: "GraphQL", usedText: "40% used"))
        let providers = (snapshots + [graphQL]).map { FixtureProvider(snapshot: $0) }
        let store = QuotaStore(manager: QuotaManager(providerFactory: { providers }, displayPreferences: { .default }))
        await store.load()
        try await save(DesktopWidgetView(store: store, filters: WidgetFilters())
            .frame(width: 320, height: 300), name: "widget-story", directory: directory)
        let unreadable = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .subscription(tierName: nil, renewalDate: nil),
            status: .unavailable(.offline), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        let unreadableStore = QuotaStore(manager: QuotaManager(
            providerFactory: { [FixtureProvider(snapshot: unreadable)] }, displayPreferences: { .default }))
        await unreadableStore.load()
        try await save(DesktopWidgetView(store: unreadableStore, filters: WidgetFilters())
            .frame(width: 320, height: 240).background(Theme.surface),
            name: "widget-unreadable", directory: directory)
        let tokenChart = TokenUsagePresentation.chart(usage: .init(buckets: [
            .init(source: "codex", start: TokenUsagePresentation.window(range: .last24Hours, now: now).since.addingTimeInterval(7200),
                  tokens: 1234, records: 1)
        ], uncountedRecords: ["claude_code": 3]), filters: WidgetFilters(layout: .tokens), hidden: [],
            configured: [.claude, .openai, .gemini, .grok, .kiro], ingestion: .incomplete, now: now)
        try await save(TokenUsageChartView(chart: tokenChart, range: .last24Hours).padding(14)
            .frame(width: 320, height: 240).background(Theme.surface), name: "token-caveats", directory: directory)
    }

    /// The prepaid credit entries the API Spend & Credits card draws: a credit
    /// count (OpenAI's unit, never money), a monthly money pool with its limit
    /// as the note, and a promo credit whose expiry is a date rather than a
    /// countdown. None of them carries a bar.
    private func creditFixtures() -> [APICreditEntry] {
        [APICreditEntry(
            id: "openai.api-credits", vendorId: .openai, label: "API credits",
            metric: .credits(remaining: 62_500, unitName: "credits"),
            source: "Codex usage payload · credits.balance"),
         APICreditEntry(
            id: "claude.extra-usage", vendorId: .claude, label: "Extra usage",
            metric: .currency(balance: Decimal(string: "179.50")!,
                              limit: Decimal(string: "200.00")!, spent: nil, currencyCode: "USD"),
            currencyBasis: .prepaidCredit, detail: "$200.00 monthly limit",
            source: "OAuth usage payload · extra_usage"),
         APICreditEntry(
            id: "claude.promo-credit", vendorId: .claude, label: "Promo credit",
            metric: .currency(balance: Decimal(150), limit: Decimal(200), spent: nil, currencyCode: "USD"),
            currencyBasis: .prepaidCredit, detail: "Expires 15 Nov 2026",
            source: "OAuth usage payload · iguana_necktie")]
    }

    /// The vendors whose whole row is a money figure: OpenRouter's account
    /// credit and DeepSeek's prepaid balance. Neither publishes a window, so the
    /// row has no bar — the figure is the row — and this fixture is what the
    /// rendered popover shows the inline balance sparkline against.
    private func moneyRows(now: Date) -> [QuotaSnapshot] {
        [QuotaSnapshot(id: "openrouter", vendorId: .openrouter, displayName: "OpenRouter",
            category: .apiSpendAndCredits,
            metric: .currency(balance: Decimal(string: "179.50")!, limit: nil,
                              spent: nil, currencyCode: "USD"),
            status: .measured(.none), resetsAt: nil, lastUpdated: now,
            auxiliaryInfo: "Account credit balance", row1: nil, row2: nil,
            badgeText: "$179.50 credit", planName: nil, cliSource: "OPENROUTER_API_KEY",
            currencyBasis: .accountCredit),
         QuotaSnapshot(id: "deepseek", vendorId: .deepseek, displayName: "DeepSeek",
            category: .apiSpendAndCredits,
            metric: .currency(balance: Decimal(string: "42.00")!, limit: nil,
                              spent: nil, currencyCode: "USD"),
            status: .measured(.none), resetsAt: nil, lastUpdated: now,
            auxiliaryInfo: "Prepaid balance", row1: nil, row2: nil,
            badgeText: "$42.00", planName: nil, cliSource: "DEEPSEEK_API_KEY",
            currencyBasis: .accountCredit)]
    }

    /// A week of hourly balance readings per money series, so the inline
    /// sparkline has a real trend to draw in the render: a steady draw-down with
    /// a plateau, not a straight ramp, which a strip would only render as one
    /// unreadable diagonal.
    private func balanceFixtures(now: Date) -> [String: [BalancePoint]] {
        func series(_ id: String, from start: Decimal, to end: Decimal) -> (String, [BalancePoint]) {
            let points = (0...40).map { step -> BalancePoint in
                let t = now.addingTimeInterval(-Double(40 - step) * 4 * 3600)
                // Flat for the first third (no work), then a steady draw-down.
                let fraction = step < 14 ? 0 : Decimal(step - 14) / Decimal(26)
                return BalancePoint(measuredAt: t, value: start + (end - start) * fraction)
            }
            return (id, points)
        }
        return Dictionary(uniqueKeysWithValues: [
            series(BalanceSeries.id(source: "openrouter", unit: .currency(code: "USD")),
                   from: Decimal(string: "210.00")!, to: Decimal(string: "179.50")!),
            series(BalanceSeries.id(source: "deepseek", unit: .currency(code: "USD")),
                   from: Decimal(string: "60.00")!, to: Decimal(string: "42.00")!),
            series(BalanceSeries.id(source: "claude.extra-usage", unit: .currency(code: "USD")),
                   from: Decimal(string: "200.00")!, to: Decimal(string: "179.50")!),
            // A credit *count* has history too, and is charted in its own unit —
            // never converted to money.
            series(BalanceSeries.id(source: "openai.api-credits", unit: .credits(name: "credits")),
                   from: Decimal(80_000), to: Decimal(62_500)),
        ])
    }

    /// The vendors that publish a single window — GitHub Copilot reports
    /// monthly only, OpenAI weekly only. Each row's one meter spans the whole
    /// grid rather than sitting in a third of the row with a faint dash either
    /// side, and this fixture is what the rendered popover shows it with. The
    /// OpenAI row also carries banked reset credits, so the ticket strip
    /// (capped, with the overflow count) is visible in the render.
    private func soleMeters(now: Date) -> [QuotaSnapshot] {
        func sole(_ vendor: VendorIdentifier, _ name: String, _ plan: String, _ token: String,
                  fraction: Double, pace: Double?, length: TimeInterval, resetsIn: TimeInterval,
                  bankedResets: Int? = nil) -> QuotaSnapshot {
            var snap = QuotaSnapshot(id: vendor.rawValue, vendorId: vendor, displayName: name, category: .aiSubscriptions,
                metric: .subscription(tierName: plan, renewalDate: nil), status: .measured(.none),
                resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil,
                row1: DualBarMetrics(
                    primaryFraction: fraction, expectedPaceFraction: pace, label: token,
                    usedText: "\(Int(fraction * 100))% used",
                    resetText: "Resets in \(Int(resetsIn / 86_400))d",
                    resetsAt: now.addingTimeInterval(resetsIn), windowLength: length))
            snap.resetCreditsAvailable = bankedResets
            return snap
        }
        return [sole(.copilot, "GitHub Copilot", "Pro", "MO", fraction: 1.0, pace: nil,
                     length: 30 * 86_400, resetsIn: 18 * 86_400),
                sole(.openai, "OpenAI", "Plus", "WK", fraction: 0.12, pace: 0.15,
                     length: 7 * 86_400, resetsIn: 6 * 86_400, bankedResets: 7)]
    }

    // MARK: - Detail, History, Settings and workspace order

    /// Renders the surfaces this pass reworked, from fixtures only. Readings go
    /// into a throwaway database under the render directory; the workspace
    /// list and display preferences are written to the test-host preference
    /// suite (never the user's) and removed afterwards; Settings is drawn with
    /// `readsCredentials: false`, so no Keychain item is read.
    @Test func renderReworkedSurfaces() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Relative to the clock because the History window reads its ranges
        // from it; nothing here asserts a duration.
        let now = Date()
        let beta = OpenCodeGoWorkspace(id: "render-beta", name: "Go Beta")
        let alpha = OpenCodeGoWorkspace(id: "render-alpha", name: "Go Alpha")

        func bar(_ label: String, _ used: Double?, length: TimeInterval, resetsIn: TimeInterval,
                 isBlocked: Bool = false) -> DualBarMetrics {
            let reset = now.addingTimeInterval(resetsIn)
            return DualBarMetrics(
                primaryFraction: used,
                expectedPaceFraction: DualBarMetrics.proRataPace(resetsAt: reset, windowLength: length, now: now),
                label: label, isBlocked: isBlocked,
                usedText: used.map { "\(Int($0 * 100))% used" }, resetText: nil,
                resetsAt: reset, windowLength: length)
        }
        func snapshot(_ id: String, _ vendor: VendorIdentifier, _ name: String, status: ProviderStatus = .measured(.none),
                      bars: [DualBarMetrics], plan: String? = "Review fixture") -> QuotaSnapshot {
            var s = QuotaSnapshot(
                id: id, vendorId: vendor, displayName: name, category: .aiSubscriptions,
                metric: .percentage(usedFraction: bars.first?.primaryFraction ?? 0, displayDetails: nil),
                status: status, resetsAt: bars.first?.resetsAt, lastUpdated: now.addingTimeInterval(-90),
                auxiliaryInfo: nil,
                row1: bars.count > 0 ? bars[0] : nil, row2: bars.count > 1 ? bars[1] : nil)
            s.planName = plan
            s.cliSource = "Review fixture"
            s.latencyMs = 212
            return s
        }

        let claude = snapshot("claude", .claude, "Claude", bars: [
            bar("WK", 0.62, length: 7 * 86_400, resetsIn: 3.2 * 86_400),
            bar("5H", 0.18, length: 5 * 3600, resetsIn: 2.5 * 3600),
        ])
        // The user put Beta first; Alpha's month turns over sooner, which used
        // to pull it above Beta under the automatic sort.
        let goBeta = snapshot(beta.instanceID, .opencode, beta.name, bars: [
            bar("MO", 0.35, length: 30 * 86_400, resetsIn: 20 * 86_400),
            bar("WK", 0.4, length: 7 * 86_400, resetsIn: 4 * 86_400),
        ], plan: "Go")
        let goAlpha = snapshot(alpha.instanceID, .opencode, alpha.name, status: .measured(.critical), bars: [
            bar("MO", 0.88, length: 30 * 86_400, resetsIn: 2 * 86_400),
            bar("WK", 0.97, length: 7 * 86_400, resetsIn: 1 * 86_400, isBlocked: true),
        ], plan: "Go")
        let openai = QuotaSnapshot(
            id: "openai", vendorId: .openai, displayName: "OpenAI", category: .aiSubscriptions,
            metric: .subscription(tierName: nil, renewalDate: nil), status: .unavailable(.credentialRejected),
            resetsAt: nil, lastUpdated: now.addingTimeInterval(-90), auxiliaryInfo: nil)
        let snapshots = [claude, goBeta, goAlpha, openai]

        // MARK: Popover, with workspaces in the user's order under the automatic sort
        let providers = [claude, goBeta, goAlpha, openai].map { FixtureProvider(snapshot: $0) }
        let store = QuotaStore(manager: QuotaManager(
            providerFactory: { providers },
            displayPreferences: { ProviderDisplayPreferences(ordering: .automatic) }))
        await store.load()
        #expect(store.snapshots.filter { $0.vendorId == .opencode }.map(\.id) == [beta.instanceID, alpha.instanceID])
        try await save(VStack(spacing: 12) {
            Text("Review fixtures · automatic order · workspaces in the user's order").font(.caption)
                .foregroundStyle(Theme.outline)
            livePopover(store.snapshots, expanded: .deepseek, now: Date())
            FooterActionsView(summary: store.summary, isRefreshing: false,
                onOpenSettings: {}, onQuit: {}, onRefresh: {})
        }.padding(Theme.edgeMargin).frame(width: PopoverRootView.popoverWidth).background(Theme.surface),
            name: "popover-workspaces", directory: directory)

        // MARK: Readings for the inspector and the History window
        let history = QuotaHistoryStore(databaseURL: directory.appendingPathComponent("rework-fixture-\(UUID().uuidString).sqlite"))
        var readings: [QuotaHistoryStore.ReadingRecord] = []
        for step in stride(from: 6 * 86_400.0, through: 1800, by: -1800) {
            let at = now.addingTimeInterval(-step)
            let t = 1 - step / (6 * 86_400)
            let wobble = 0.03 * sin(step / 7_000)
            var polled: [QuotaSnapshot] = []
            func with(_ snap: QuotaSnapshot, _ bars: [DualBarMetrics]) -> QuotaSnapshot {
                var copy = snap
                copy.row1 = bars.count > 0 ? bars[0] : nil
                copy.row2 = bars.count > 1 ? bars[1] : nil
                return copy
            }
            let fiveUsed = (step.truncatingRemainder(dividingBy: 18_000)) / 18_000 * 0.6
            polled.append(with(claude, [
                DualBarMetrics(primaryFraction: 0.08 + 0.54 * t + wobble, label: "WK",
                               resetsAt: claude.row1?.resetsAt, windowLength: 7 * 86_400),
                DualBarMetrics(primaryFraction: 0.6 - fiveUsed, label: "5H", windowLength: 5 * 3600),
            ]))
            polled.append(with(goBeta, [DualBarMetrics(primaryFraction: 0.2 + 0.15 * t, label: "MO",
                                                     resetsAt: goBeta.row1?.resetsAt, windowLength: 30 * 86_400)]))
            polled.append(with(goAlpha, [DualBarMetrics(primaryFraction: 0.55 + 0.33 * t + wobble, label: "MO",
                                                      resetsAt: goAlpha.row1?.resetsAt, windowLength: 30 * 86_400)]))
            try await history.record(polled, now: at)
        }
        // Go Beta's newest poll failed: its History card must say so rather
        // than lead with the figure from the poll before.
        try await history.record([QuotaSnapshot(
            id: beta.instanceID, vendorId: .opencode, displayName: beta.name, category: .aiSubscriptions,
            metric: .subscription(tierName: nil, renewalDate: nil), status: .unavailable(.offline),
            resetsAt: nil, lastUpdated: now.addingTimeInterval(-60), auxiliaryInfo: nil)],
            now: now.addingTimeInterval(-60))
        readings = try await history.fetchReadings(vendor: .claude)
        let resetEvent = AIEvent(
            id: AIEvent.makeID(kind: .usageReset, vendorId: .claude, components: ["render"]),
            kind: .usageReset, vendorId: .claude, title: "5-hour window reset", detail: nil,
            occurredAt: now.addingTimeInterval(-9_000), observedAt: now.addingTimeInterval(-9_000), source: .quotaPoll)

        // MARK: Inspector
        var inspector = MetricDetailModalView(
            snapshot: claude, readingsLoader: { [readings] _, _ in readings },
            eventsLoader: { _, _, _, _, _ in [resetEvent] }, onClose: {})
        inspector.maxBody = 1_400
        try await save(inspector.frame(width: 384, height: 1_560).background(Theme.surface),
                       name: "inspector-detail", directory: directory)
        var blocked = MetricDetailModalView(
            snapshot: goAlpha, readingsLoader: { _, _ in [] }, eventsLoader: { _, _, _, _, _ in [] }, onClose: {})
        blocked.maxBody = 1_000
        try await save(blocked.frame(width: 384, height: 1_000).background(Theme.surface),
                       name: "inspector-blocked-workspace", directory: directory)
        var unreadable = MetricDetailModalView(
            snapshot: openai, readingsLoader: { _, _ in [] }, eventsLoader: { _, _, _, _, _ in [] }, onClose: {})
        unreadable.maxBody = 800
        try await save(unreadable.frame(width: 384, height: 760).background(Theme.surface),
                       name: "inspector-unreadable", directory: directory)
        // The history database could not be read: said as a failed read, not
        // as zero readings or "no events".
        var failedRead = MetricDetailModalView(
            snapshot: claude, readingsLoader: { _, _ in nil }, eventsLoader: { _, _, _, _, _ in nil }, onClose: {})
        failedRead.maxBody = 1_000
        try await save(failedRead.frame(width: 384, height: 1_000).background(Theme.surface),
                       name: "inspector-history-unreadable", directory: directory)

        // MARK: History
        let subjects = HistoryOverviewPresentation.subjects(
            order: [.claude, .opencode, .openai, .grok, .kiro], hidden: [.kiro], workspaces: [beta, alpha], claudeAccounts: [])
        try await save(
            HistoryRootView(liveStore: history, sampleStore: history,
                            subjectSource: { (subjects, ["Kiro"]) })
                .frame(width: 880, height: 1_180),
            name: "history-overview", directory: directory)
        let segments = HistoryPresentation.segments(from: HistoryPresentation.consumptionReadings(
            readings.filter { $0.measuredAt >= now.addingTimeInterval(-86_400) }))
        try await save(
            QuotaTimelineChart(segments: segments, timeRange: .last24Hours)
                .inspecting(now.addingTimeInterval(-6 * 3600))
                .padding(14).frame(width: 760, height: 300).background(Theme.card),
            name: "history-chart-readout", directory: directory)
        // Long-range sparklines, thinned exactly as the window thins them.
        for range in [HistoryPresentation.TimeRange.last30Days, .allTime] {
            let bucket = HistoryOverviewPresentation.sampleBucketSeconds(
                range: range, retention: await history.retentionInterval)
            let sampled = try await history.fetchSampledReadings(
                since: range.startDate(from: now), until: now, bucketSeconds: bucket)
            let cards = HistoryOverviewPresentation.overview(
                subjects: subjects, readings: sampled, bucketSeconds: bucket).cards
            #expect(cards.allSatisfy { $0.segments.count == 1 })
            try await save(
                HStack(spacing: 10) {
                    ForEach(cards) { HistoryOverviewCardView(card: $0, isSelected: false, onSelect: {}) }
                }
                .padding(14).frame(width: 640).background(Theme.card),
                name: "history-\(range == .allTime ? "all" : "30d")-sparkline", directory: directory)
        }

        // A real key press: the chart takes focus and the right arrow selects
        // the newest poll, with no pointer involved.
        try await saveAfterKeys(
            QuotaTimelineChart(segments: segments, timeRange: .last24Hours)
                .padding(14).frame(width: 760, height: 300).background(Theme.card),
            keys: [(48, "\t"), (124, "\u{F703}")],
            name: "history-chart-keyboard", directory: directory)
        // The control: focus alone selects nothing, so the readout above is
        // the arrow key's doing.
        try await saveAfterKeys(
            QuotaTimelineChart(segments: segments, timeRange: .last24Hours)
                .padding(14).frame(width: 760, height: 300).background(Theme.card),
            keys: [(48, "\t")],
            name: "history-chart-focus-only", directory: directory)

        let emptyHistory = QuotaHistoryStore(databaseURL: directory.appendingPathComponent("rework-empty-\(UUID().uuidString).sqlite"))
        try await save(
            HistoryRootView(liveStore: emptyHistory, sampleStore: emptyHistory,
                            subjectSource: { (Array(subjects.prefix(2)), ["Grok", "Kiro"]) })
                .frame(width: 880, height: 760),
            name: "history-empty-reasons", directory: directory)

        // MARK: Attempt-3 states: blocked burndown, failed polls, widget reads
        // A blocked window still reporting a percentage: no "out in", and its
        // figure is "reported remaining", not headroom.
        let blockedWeekly = (0..<6).map { i in
            QuotaHistoryStore.ReadingRecord(
                vendor: alpha.instanceID, barLabel: "WK", measuredAt: now.addingTimeInterval(-Double(6 - i) * 600),
                fraction: 0.91 + Double(i) * 0.01, isBlocked: true, confidence: .measured, urgency: .critical,
                resetsAt: goAlpha.row2?.resetsAt, windowLength: 7 * 86_400, elapsedOnly: false)
        }
        var blockedFirst = goAlpha
        blockedFirst.row1 = goAlpha.row2
        blockedFirst.row2 = nil
        var blockedBurndown = MetricDetailModalView(
            snapshot: blockedFirst, readingsLoader: { _, _ in blockedWeekly },
            eventsLoader: { _, _, _, _, _ in [] }, onClose: {})
        blockedBurndown.maxBody = 1_000
        try await save(blockedBurndown.frame(width: 384, height: 1_000).background(Theme.surface),
                       name: "inspector-blocked-burndown", directory: directory)

        // Claude's newest poll failed: the card says so and no pace card
        // compares the figure from before it.
        let failedLatest = QuotaHistoryStore(databaseURL: directory.appendingPathComponent("rework-failed-latest-\(UUID().uuidString).sqlite"))
        try await failedLatest.record([claude], now: now.addingTimeInterval(-1_200))
        try await failedLatest.record([QuotaSnapshot(
            id: "claude", vendorId: .claude, displayName: "Claude", category: .aiSubscriptions,
            metric: .subscription(tierName: nil, renewalDate: nil), status: .unavailable(.offline),
            resetsAt: nil, lastUpdated: now.addingTimeInterval(-60), auxiliaryInfo: nil)],
            now: now.addingTimeInterval(-60))
        let claudeOnly = HistoryOverviewPresentation.subjects(order: [.claude], hidden: [], workspaces: [], claudeAccounts: [])
        try await save(
            HistoryRootView(liveStore: failedLatest, sampleStore: failedLatest, subjectSource: { (claudeOnly, []) })
                .frame(width: 880, height: 900),
            name: "history-failed-latest", directory: directory)

        // Every poll in range failed: said as failed polls, not "no readings".
        let onlyFailed = QuotaHistoryStore(databaseURL: directory.appendingPathComponent("rework-only-failed-\(UUID().uuidString).sqlite"))
        try await onlyFailed.record([QuotaSnapshot(
            id: "claude", vendorId: .claude, displayName: "Claude", category: .aiSubscriptions,
            metric: .subscription(tierName: nil, renewalDate: nil), status: .unavailable(.offline),
            resetsAt: nil, lastUpdated: now.addingTimeInterval(-60), auxiliaryInfo: nil)],
            now: now.addingTimeInterval(-60))
        try await save(
            HistoryRootView(liveStore: onlyFailed, sampleStore: onlyFailed,
                            subjectSource: { (HistoryOverviewPresentation.subjects(
                                order: [.claude, .grok], hidden: [], workspaces: [], claudeAccounts: []), []) })
                .frame(width: 880, height: 760),
            name: "history-only-failed", directory: directory)

        // A blocked figure on an overview card wears the nosign glyph.
        let blockedCard = try #require(HistoryOverviewPresentation.overview(
            subjects: HistoryOverviewPresentation.subjects(order: [.opencode], hidden: [], workspaces: [alpha], claudeAccounts: []),
            readings: blockedWeekly).cards.first)
        try await save(
            HistoryOverviewCardView(card: blockedCard, isSelected: false, onSelect: {})
                .padding(14).frame(width: 260).background(Theme.card),
            name: "history-card-blocked", directory: directory)

        // MARK: Attempt-4 states: provider-level failed polls, blocked readout
        // Measured polls, an offline poll stored under the provider's own
        // label, then recovery: every line breaks at the outage, and the
        // inspector opened during it has no current burndown.
        let outage = QuotaHistoryStore(databaseURL: directory.appendingPathComponent("rework-outage-\(UUID().uuidString).sqlite"))
        let offlineClaude = QuotaSnapshot(
            id: "claude", vendorId: .claude, displayName: "Claude", category: .aiSubscriptions,
            metric: .subscription(tierName: nil, renewalDate: nil), status: .unavailable(.offline),
            resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        func claudeAt(_ week: Double, _ fiveHour: Double) -> QuotaSnapshot {
            var s = claude
            s.row1 = bar("WK", week, length: 7 * 86_400, resetsIn: 3.2 * 86_400)
            s.row2 = bar("5H", fiveHour, length: 5 * 3600, resetsIn: 2.5 * 3600)
            return s
        }
        for i in 0..<8 {
            try await outage.record([claudeAt(0.50 + Double(i) * 0.01, 0.20 + Double(i) * 0.03)],
                                    now: now.addingTimeInterval(-Double(16 - i) * 600))
        }
        try await outage.record([offlineClaude], now: now.addingTimeInterval(-7 * 600))
        let duringOutage = try await outage.fetchReadings(vendor: .claude)
        var failedPollInspector = MetricDetailModalView(
            snapshot: claude, readingsLoader: { _, _ in duringOutage },
            eventsLoader: { _, _, _, _, _ in [] }, onClose: {})
        failedPollInspector.maxBody = 1_000
        try await save(failedPollInspector.frame(width: 384, height: 1_000).background(Theme.surface),
                       name: "inspector-failed-poll", directory: directory)
        // MARK: Attempt-5 states: a snapshot a later failed poll superseded,
        // and outages inside one overview bucket.
        // The inspector opened on a snapshot fetched 15 minutes ago, with an
        // offline poll recorded 10 minutes ago: the summary says the last
        // poll failed and the windows say when they are from.
        let superseded = QuotaHistoryStore(
            databaseURL: directory.appendingPathComponent("rework-superseded-\(UUID().uuidString).sqlite"))
        var stale = QuotaSnapshot(
            id: "claude", vendorId: .claude, displayName: "Claude", category: .aiSubscriptions,
            metric: .percentage(usedFraction: 0.42, displayDetails: nil), status: .measured(.none),
            resetsAt: claude.resetsAt, lastUpdated: now.addingTimeInterval(-900), auxiliaryInfo: nil,
            row1: bar("WK", 0.42, length: 7 * 86_400, resetsIn: 3.2 * 86_400),
            row2: bar("5H", 0.18, length: 5 * 3600, resetsIn: 2.5 * 3600))
        stale.cliSource = "Review fixture"
        for i in 0..<4 {
            try await superseded.record([stale], now: now.addingTimeInterval(-Double(4 - i) * 300 - 600))
        }
        try await superseded.record([offlineClaude], now: now.addingTimeInterval(-600))
        let supersededReadings = try await superseded.fetchReadings(vendor: .claude)
        #expect(MetricDetailPresentation(snapshot: stale, readings: supersededReadings, now: now)
            .summary.state == .lastPollFailed(at: Date(timeIntervalSince1970:
                now.addingTimeInterval(-600).timeIntervalSince1970.rounded(.down))))
        var supersededInspector = MetricDetailModalView(
            snapshot: stale, readingsLoader: { _, _ in supersededReadings },
            eventsLoader: { _, _, _, _, _ in [] }, onClose: {})
        supersededInspector.maxBody = 1_000
        try await save(supersededInspector.frame(width: 384, height: 1_000).background(Theme.surface),
                       name: "inspector-superseded-by-failed-poll", directory: directory)

        // A day of polls with two outages inside 12-minute buckets of the
        // 24-hour overview: two offline polls either side of a reading, then
        // a poll with no WK figure followed by a recovery. The thinned
        // sparkline breaks where the full read does.
        let bucketed = QuotaHistoryStore(
            databaseURL: directory.appendingPathComponent("rework-bucketed-\(UUID().uuidString).sqlite"))
        let bucket24 = HistoryOverviewPresentation.sampleBucketSeconds(
            range: .last24Hours, retention: await bucketed.retentionInterval)
        let start = (now.timeIntervalSince1970 / Double(bucket24)).rounded(.down) * Double(bucket24) - 20 * 3600
        var noWeekFigure = claude
        noWeekFigure.row1 = bar("WK", nil, length: 7 * 86_400, resetsIn: 3.2 * 86_400)
        for i in 0..<240 {
            let at = Date(timeIntervalSince1970: start + Double(i) * 300)
            let poll = i == 84 || i == 86 ? offlineClaude
                : i == 168 ? noWeekFigure
                : claudeAt(0.30 + Double(i) * 0.001, 0.2)
            try await bucketed.record([poll], now: at)
        }
        let bucketedFull = try await bucketed.fetchReadings(vendor: .claude)
        let bucketedSampled = try await bucketed.fetchSampledReadings(
            since: now.addingTimeInterval(-86_400), until: now, bucketSeconds: bucket24)
        let bucketedCards = HistoryOverviewPresentation.overview(
            subjects: HistoryOverviewPresentation.subjects(order: [.claude], hidden: [], workspaces: [], claudeAccounts: []),
            readings: bucketedSampled, bucketSeconds: bucket24).cards
        let fullCards = HistoryOverviewPresentation.overview(
            subjects: HistoryOverviewPresentation.subjects(order: [.claude], hidden: [], workspaces: [], claudeAccounts: []),
            readings: bucketedFull, bucketSeconds: bucket24).cards
        #expect(fullCards.first?.segments.count == 4)
        #expect(bucketedCards.first?.segments.count == 4)
        try await save(
            HStack(spacing: 10) {
                ForEach(bucketedCards) { HistoryOverviewCardView(card: $0, isSelected: false, onSelect: {}) }
            }
            .padding(14).frame(width: 320).background(Theme.card),
            name: "history-sparkline-outages-in-bucket", directory: directory)

        for i in 0..<6 {
            try await outage.record([claudeAt(0.60 + Double(i) * 0.01, 0.45 + Double(i) * 0.03)],
                                    now: now.addingTimeInterval(-Double(6 - i) * 600))
        }
        let acrossOutage = try await outage.fetchReadings(vendor: .claude)
        let outageSegments = HistoryPresentation.segments(from: HistoryPresentation.consumptionReadings(acrossOutage))
        #expect(outageSegments.filter { $0.barLabel == "WK" }.count == 2)
        try await save(
            QuotaTimelineChart(segments: outageSegments, timeRange: .last24Hours)
                .padding(14).frame(width: 760, height: 300).background(Theme.card),
            name: "history-chart-outage", directory: directory)

        // A blocked reading inspected on the chart: the readout wears the
        // nosign glyph beside "blocked", while the point keeps its square.
        let blockedSegments = HistoryPresentation.segments(from: blockedWeekly)
        try await save(
            QuotaTimelineChart(segments: blockedSegments, timeRange: .last24Hours)
                .inspecting(blockedWeekly[3].measuredAt)
                .padding(14).frame(width: 760, height: 300).background(Theme.card),
            name: "history-chart-blocked-readout", directory: directory)

        // MARK: Settings
        let workspacesKey = OpenCodeGoWorkspaceStore.defaultsKey
        let savedWorkspaces = CredentialStore.preferences.data(forKey: workspacesKey)
        let savedHidden = CredentialStore.preferences.object(forKey: CredentialStore.hiddenProvidersDefaultsKey)
        defer {
            if let savedWorkspaces {
                CredentialStore.preferences.set(savedWorkspaces, forKey: workspacesKey)
            } else {
                CredentialStore.preferences.removeObject(forKey: workspacesKey)
            }
            if let savedHidden {
                CredentialStore.preferences.set(savedHidden, forKey: CredentialStore.hiddenProvidersDefaultsKey)
            } else {
                CredentialStore.preferences.removeObject(forKey: CredentialStore.hiddenProvidersDefaultsKey)
            }
        }
        #expect(CredentialStore.preferences !== UserDefaults.standard)
        OpenCodeGoWorkspaceStore.set([beta, alpha])
        CredentialStore.hiddenProviders = [.kiro]
        for (pane, name) in [
            (SettingsView.Pane.services, "services"), (.service(.opencode), "opencode"),
            (.service(.claude), "claude"), (.service(.gemini), "antigravity"), (.service(.openai), "codex"),
            (.connections, "connections"), (.notifications, "notifications"), (.display, "display"),
            (.guide, "guide"), (.data, "data"),
        ] {
            try await save(
                SettingsView(store: store, initialPane: pane, readsCredentials: false),
                name: "settings-\(name)", directory: directory)
        }
        _ = snapshots
    }

    /// Hosts `view` in a key window, delivers `keys` (virtual key code and
    /// characters) as real key-down events, then renders it.
    private func saveAfterKeys<V: View>(
        _ view: V, keys: [(UInt16, String)], name: String, directory: URL
    ) async throws {
        let host = NSHostingView(rootView: renderRoot(view))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(host)
        try await Task.sleep(for: .milliseconds(300))
        for (code, characters) in keys {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try #require(NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: code == 124 ? [.numericPad, .function] : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: code))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent("\(name).png"))
        window.close()
    }

    /// Lays `view` out at its ideal height, as the popover does. The popover
    /// hosts its sections in a `ScrollView` under
    /// `.fixedSize(horizontal: false, vertical: true)`, so every row gets the
    /// height it asks for. A bare `NSHostingView` sized to `fittingSize`
    /// instead proposes that height, and a `VStack` given a definite height
    /// shares it out by flexibility: a row with a vertically greedy child
    /// (`Color.clear` in a provider-grid line) took extra room and a
    /// compressible two-line row (a Claude account with its Fable line) was
    /// squeezed below its content, which spilled over the row dividers. A
    /// view with a fixed `.frame(height:)` is unaffected.
    private func renderRoot<V: View>(_ view: V, light: Bool = false) -> some View {
        view.fixedSize(horizontal: false, vertical: true).environment(\.colorScheme, light ? .light : .dark)
    }

    private func save<V: View>(_ view: V, name: String, directory: URL, light: Bool = false) async throws {
        let host = NSHostingView(rootView: renderRoot(view, light: light))
        host.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent("\(name).png"))
        let accessibility = accessibilityDump(host).joined(separator: "\n")
        try accessibility.write(to: directory.appendingPathComponent("\(name)-accessibility.txt"),
                                atomically: true, encoding: .utf8)
        window.close()
    }

    /// The text lines Vision reads from a saved render, on device and offline.
    private func renderedText(_ name: String, directory: URL) throws -> [String] {
        let url = directory.appendingPathComponent("\(name).png")
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(url: url).perform([request])
        return (request.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first?.string }
    }

    /// Read the hosted AppKit accessibility tree, including SwiftUI's combined
    /// row labels. This artifact is separate from the screenshot and can be
    /// inspected even when the hosted runner has no Accessibility Inspector.
    private func accessibilityDump(_ object: Any, depth: Int = 0) -> [String] {
        guard depth < 16, let element = object as? NSAccessibilityProtocol else { return [] }
        let role = element.accessibilityRole()?.rawValue ?? "unknown"
        let label = element.accessibilityLabel() ?? ""
        var lines = [String(repeating: "  ", count: depth) + role + ": " + label]
        for child in element.accessibilityChildren() ?? [] {
            lines += accessibilityDump(child, depth: depth + 1)
        }
        return lines
    }
}

// MARK: - Issue #128 accounting evidence

extension UXRenderTests {
    /// The app-executable seam. `Sources/QuotaBarApp/AppMain.swift` activates
    /// it after the CLI early exits; this test keeps the seam itself honest and
    /// renders its controlled views through the test host.
    @Test func renderActivityEvidenceSeam() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        let directory = root.appendingPathComponent("release-seam", isDirectory: true)
        let report = try await ActivityEvidenceRenderer.render(to: directory)
        let fixture = ActivityEvidenceRenderer.Fixture.standard
        #expect(report.chartTotalTokens == 1_100_177)
        #expect(report.openAIProjects == ["/controlled/codex-alpha", "/controlled/codex-beta"])
        #expect(report.openCodeProjects.isEmpty)
        #expect(report.openCodeUnattributedMessage.contains("not attributed"))
        // The attributed projects above come from the hosted views' own reload
        // reports; those views must have queried the fixture's window.
        #expect(report.attributionWindowEnd == fixture.referenceDate)
        #expect(report.attributionWindowStart
            == HistoryPresentation.TimeRange.last7Days.startDate(from: fixture.referenceDate))
    }

    /// Controlled, sanitized ledger: a real Codex rollout shape with a model
    /// change and a resumed day, a Claude row, and an OpenCode row whose only
    /// published billing identity is `litellm` (never a Go workspace). Renders
    /// the production Tokens chart and History attribution card.
    @Test func renderActivityAccountingEvidence() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRUGALBAR_RENDER_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fixtureRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("frugalbar-128-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }

        // The same fixed clock the production evidence route uses: both days
        // are behind the reference, so a morning run cannot omit day two.
        let evidence = ActivityEvidenceRenderer.Fixture.standard
        let now = evidence.referenceDate
        let calendar = evidence.calendar
        let dayOne = evidence.dayOne
        let dayTwo = evidence.dayTwo
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let codexDir = fixtureRoot.appendingPathComponent("codex/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let rollout = """
        {"type":"session_meta","timestamp":"\(iso.string(from: dayOne.addingTimeInterval(-60)))","payload":{"session_id":"fixture-session","cwd":"/controlled/codex-alpha","model_provider":"openai","creator_account_id":"fixture-account"}}
        {"type":"turn_context","timestamp":"\(iso.string(from: dayOne.addingTimeInterval(-30)))","payload":{"model":"gpt-6.1-sol","cwd":"/controlled/codex-alpha"}}
        {"type":"token_usage_record","timestamp":"\(iso.string(from: dayOne))","payload":{"session_id":"fixture-session","thread_id":"fixture-session","response_id":"fixture-day-one","turn_id":"fixture-turn-one","usage":{"input_tokens":700000,"cached_input_tokens":650000,"cache_write_input_tokens":0,"output_tokens":300000,"reasoning_output_tokens":0,"total_tokens":1000000},"thread_token_usage":{"input_tokens":700000,"output_tokens":300000,"total_tokens":1000000}}}
        {"type":"turn_context","timestamp":"\(iso.string(from: dayTwo.addingTimeInterval(-30)))","payload":{"model":"gpt-5.6-luna","cwd":"/controlled/codex-beta"}}
        {"type":"token_usage_record","timestamp":"\(iso.string(from: dayTwo))","payload":{"session_id":"fixture-session","thread_id":"fixture-session","response_id":"fixture-day-two","turn_id":"fixture-turn-two","usage":{"input_tokens":70000,"cached_input_tokens":65000,"cache_write_input_tokens":0,"output_tokens":30000,"reasoning_output_tokens":0,"total_tokens":100000},"thread_token_usage":{"input_tokens":770000,"output_tokens":330000,"total_tokens":1100000}}}
        """
        try rollout.write(to: codexDir.appendingPathComponent("rollout-fixture.jsonl"), atomically: true, encoding: .utf8)

        let store = QuotaHistoryStore(
            databaseURL: fixtureRoot.appendingPathComponent("history.sqlite3"), isTestHost: true)
        let engine = ActivityIngestionEngine(store: store, adapters: [CodexAdapter(baseURL: codexDir)])
        _ = try await engine.ingestAll()

        // Claude: 10 input + 20 output + 5 cache read + 15 cache write = 50.
        // OpenCode: published total 127, billed through litellm, no workspace.
        try await store.recordActivities([
            ActivityRecord(
                source: "claude_code", recordId: "fixture-claude", sessionId: "fixture-claude-session",
                projectPath: "/controlled/claude", gitBranch: "main", model: "claude-sonnet",
                observedAt: evidence.claudeObservedAt,
                inputTokens: 10, outputTokens: 20, cacheReadTokens: 5, cacheWriteTokens: 15),
            ActivityRecord(
                source: "opencode", recordId: "fixture-opencode", sessionId: "fixture-opencode-session",
                projectPath: "/controlled/opencode", model: "gpt-5.6-luna",
                observedAt: evidence.openCodeObservedAt,
                inputTokens: 100, outputTokens: 20, cacheReadTokens: 5, cacheWriteTokens: 2,
                totalTokens: 127, publishedProvider: "litellm"),
        ])

        let statuses = [
            ActivitySourceStatus(source: "codex", lastScanAt: now, lastSuccessfulScanAt: now,
                                 malformedRecords: 1, incompleteRecords: 0, recordsObserved: 2, lastPassComplete: true),
            ActivitySourceStatus(source: "claude_code", lastScanAt: now, lastSuccessfulScanAt: now,
                                 recordsObserved: 1, lastPassComplete: true),
            ActivitySourceStatus(source: "opencode", lastScanAt: now, lastSuccessfulScanAt: now,
                                 recordsObserved: 1, lastPassComplete: true),
        ]
        let status = ActivityIngestionEngine.Status(
            hasCompletedCleanPass: true, lastPassIncomplete: false, isRunning: false, sources: statuses)

        let window = TokenUsagePresentation.window(range: .last7Days, now: now, calendar: calendar)
        let usage = try await store.fetchTokenUsage(
            since: window.since, until: now,
            bucketSeconds: TokenUsagePresentation.bucketSeconds(for: .last7Days), anchor: window.anchor)
        let chart = TokenUsagePresentation.chart(
            usage: usage, filters: WidgetFilters(range: .last7Days, layout: .tokens), hidden: [],
            configured: [.claude, .openai, .opencode], ingestion: .complete, now: now,
            calendar: calendar, sources: statuses)
        #expect(chart.totalTokens == 1_100_177)
        #expect(chart.layers.map(\.vendorId) == [.claude, .openai, .opencode])
        #expect(chart.hasSessionTotals == false)
        #expect(chart.sourceNotes.contains { $0.contains("Codex: 1 malformed record") })
        try await save(
            VStack(spacing: 8) {
                Text("Controlled ledger · Codex request rows across two days and mixed models; OpenCode billed through litellm, not a Go workspace")
                    .font(.caption).foregroundStyle(Theme.outline)
                TokenUsageChartView(chart: chart, range: .last7Days)
            }.padding(14).frame(width: 420, height: 300).background(Theme.surface),
            name: "activity-tokens-ledger", directory: directory)

        let openAI = HistoryOverviewPresentation.Subject(
            id: VendorIdentifier.openai.rawValue, vendor: .openai, name: VendorIdentifier.openai.displayName)
        let openCode = HistoryOverviewPresentation.Subject(
            id: "opencode.fixture-workspace", vendor: .opencode, name: "OpenCode Go · Fixture workspace")
        let statusLoader: @Sendable () async -> ActivityIngestionEngine.Status? = { status }

        try await save(
            HistoryRootView(
                liveStore: store, sampleStore: store, initialRange: .last7Days,
                subjectSource: { ([openAI], []) }, activityStatus: statusLoader,
                clock: { now })
                .frame(width: 880, height: 820),
            name: "activity-attribution-openai", directory: directory)

        // The OpenCode card must not turn tool activity into this workspace's
        // usage: the only published billing identity is `litellm`, not a
        // workspace.
        try await save(
            HistoryRootView(
                liveStore: store, sampleStore: store, initialRange: .last7Days,
                subjectSource: { ([openCode], []) }, activityStatus: statusLoader,
                clock: { now })
                .frame(width: 880, height: 820),
            name: "activity-attribution-opencode", directory: directory)
    }
}
