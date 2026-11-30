import AppKit
import SwiftUI
import Testing
@testable import QuotaBarCore
@testable import QuotaBarUI

/// The Wallet's own row widths (owner, 26 Nov 2026): a line with no meter had
/// its description squeezed into three lines beside a blank meter column.
@Suite("Wallet row layout")
@MainActor
struct WalletRowLayoutTests {
    /// The row the owner reported: Claude's plan is spent, so the Fable ticket
    /// falls to the Wallet, carried over (the clock glyph tag), expiring in 104
    /// days. The figure column is the batch's own — realistically wide, which is
    /// what made the description wrap.
    private var wallet: WalletPresentation {
        let now = GlanceFixtures.now
        var ticket = GlanceFixtures.claude(GlanceFixtures.primary,
            [GlanceFixtures.bar("WK", 1.0, resetsInHours: 76, windowHours: 168)])
        ticket.resetCreditGroups = [ResetCreditGroup(scope: .model("Fable"), count: 1,
            expiries: [now.addingTimeInterval(104 * 86_400)])]
        ticket.staleReading = StaleReading(reason: .offline, at: now)
        return WalletPresentation(snapshots: GlanceFixtures.batchWithWallet + [ticket], now: now)
    }

    /// The section's laid-out height at a given width. `fittingSize` reads the
    /// width from the view's own frame, so the width is applied inside it.
    private func height(at width: CGFloat) throws -> CGFloat {
        let host = NSHostingView(rootView: WalletSection(presentation: wallet, now: GlanceFixtures.now)
            .frame(width: width))
        host.frame.size = CGSize(width: width, height: 600)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test("a line with no meter gives its spare column to the description")
    func ticketDescriptionTakesTheMeterColumn() throws {
        let rows = wallet.rows
        let ticket = try #require(rows.first { $0.title.contains("Fable") })
        #expect(ticket.meter == nil && ticket.balanceSeriesID == nil)

        // A title that fits needs no extra line, so the popover width and a
        // generous one lay out to the same height. With an empty meter column
        // reserved this row was 14pt taller at the popover's width — one extra
        // wrapped line.
        #expect(try height(at: PopoverRootView.popoverWidth) == height(at: 800))
    }

    // MARK: Trend width (owner, 30 Nov 2026)

    /// The Wallet hosted with two readings behind every balance, and the frames
    /// it laid out. The shared column widths are measured from the rows
    /// themselves and applied on a second pass, so this pumps the run loop until
    /// two successive passes agree instead of reading the first layout.
    private func laidOutFrames(width: CGFloat = PopoverRootView.popoverWidth,
                               carriedOver: Bool = false) -> [String: CGRect] {
        let now = GlanceFixtures.now
        let refuseless = GlanceFixtures.balance("refuseless", .refuseless, "Refuseless", Decimal(string: "24.88")!)
        let presentation = WalletPresentation(snapshots: GlanceFixtures.batchWithWallet + [refuseless], now: now)
        var series: [String: [BalancePoint]] = [:]
        for id in presentation.rows.compactMap(\.balanceSeriesID) {
            series[id] = [BalancePoint(measuredAt: now.addingTimeInterval(-3600), value: 5),
                          BalancePoint(measuredAt: now, value: 6)]
        }
        var frames: [String: CGRect] = [:]
        let host = NSHostingView(rootView: WalletSection(
            presentation: presentation, balanceSeries: series, trendIsCarriedOver: carriedOver, now: now,
            onGeometry: { frames = $0 }).frame(width: width))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host

        var previous: [String: CGRect] = [:]
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if !frames.isEmpty && frames == previous { break }
            previous = frames
        }
        return frames
    }

    @Test("every trend runs the same full-width span, from the bars' left edge to just short of its figure")
    func trendsShareOneWideColumn() throws {
        let frames = laidOutFrames()
        let trends = frames.filter { $0.key.hasPrefix("trend:") }.map(\.value)
        let meters = frames.filter { $0.key.hasPrefix("meter:") }.map(\.value)
        // The measured trends must be the three balances, with a bar beside them.
        try #require(trends.count >= 3, "the Wallet laid out no trends: \(frames.keys.sorted())")
        try #require(!meters.isEmpty, "the Wallet laid out no bars to align with")

        // One width, one left edge, one right edge — whichever figure each line has.
        let left = try #require(trends.map(\.minX).min())
        let right = try #require(trends.map(\.maxX).max())
        #expect(trends.allSatisfy { abs($0.minX - left) < 0.5 && abs($0.maxX - right) < 0.5 })

        // It starts where every bar starts, and it is wider than the 46pt stub it
        // replaced: it is the column, not a mark inside it.
        #expect(meters.allSatisfy { abs($0.minX - left) < 0.5 }, "trend and bars start at different x")
        #expect(right - left > 80)
        // It leaves the figure the card's edge: a bar runs through that column,
        // a trend stops short of it.
        let barRight = try #require(meters.map(\.maxX).max())
        #expect(right < barRight)
    }

    @Test("a trend kept from an earlier read has the same frame as a fresh one: its clock takes no width from the chart")
    func carriedOverTrendKeepsItsFrame() throws {
        let fresh = laidOutFrames().filter { $0.key.hasPrefix("trend:") }
        let kept = laidOutFrames(carriedOver: true).filter { $0.key.hasPrefix("trend:") }
        try #require(fresh.count >= 3 && fresh.count == kept.count)
        for (key, frame) in fresh {
            let other = try #require(kept[key], "\(key) lost its trend when carried over")
            #expect(abs(other.minX - frame.minX) < 0.5 && abs(other.maxX - frame.maxX) < 0.5,
                    "\(key): fresh \(frame.minX)–\(frame.maxX), carried over \(other.minX)–\(other.maxX)")
        }
    }

    @Test("the trend width is the meter column less the widest trend figure, and never collapses before one is measured")
    func trendWidthArithmetic() {
        // Nothing measured yet: the meter's own width, not zero or negative.
        #expect(WalletColumns.trendWidth(meterColumn: 142, trendFigureColumn: 0) == WalletColumns.meterWidth)
        // The column is the meter width plus the shared figure column; the
        // trend takes it all but the trend figure and the gap before it.
        let column = WalletColumns.meterColumn(minimum: 0, figureColumn: 150)
        let expectedColumn: CGFloat = 84 + 8 + 150
        let expectedTrend: CGFloat = 242 - 8 - 45
        #expect(column == expectedColumn)
        #expect(WalletColumns.trendWidth(meterColumn: column, trendFigureColumn: 45) == expectedTrend)
        // A figure that is as wide as the shared column cannot squeeze it below
        // the meter's own width.
        #expect(WalletColumns.trendWidth(meterColumn: column, trendFigureColumn: 150) == WalletColumns.meterWidth)
    }
}
