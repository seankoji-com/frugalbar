import AppKit
import SwiftUI
import Testing
@testable import QuotaBarCore
@testable import QuotaBarUI

/// Automated WCAG 2.1 contrast and Reduce Motion invariant checks for the
/// core daily glance loop (Menu bar, Popover, Inline Inspector) plus shared
/// `Theme` tokens that also style out-of-scope views.
@MainActor
@Suite("Glance accessibility invariants")
struct GlanceAccessibilityInvariantTests {

    // MARK: - WCAG 2.1 Luminance & Contrast

    private struct SRGB: Equatable {
        let r: Double
        let g: Double
        let b: Double
        let a: Double

        func over(_ background: SRGB) -> SRGB {
            SRGB(
                r: r * a + background.r * (1 - a),
                g: g * a + background.g * (1 - a),
                b: b * a + background.b * (1 - a),
                a: 1
            )
        }

        var relativeLuminance: Double {
            func linearize(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        }
    }

    /// The appearance a token resolves under when a pair does not name one.
    /// The token tests run once per appearance (owner, 2 Dec 2026: the app
    /// follows the system), so every pair must hold in light and in dark.
    @TaskLocal static var appearance: NSAppearance.Name = .darkAqua

    nonisolated static let appearances: [String] = ["dark", "light"]

    private static func named(_ mode: String) -> NSAppearance.Name {
        mode == "light" ? .aqua : .darkAqua
    }

    private func resolve(_ color: Color, appearance name: NSAppearance.Name? = nil) -> SRGB {
        resolveNSColor(NSColor(color), appearance: name)
    }

    /// The pace tick is a light line in a dark knockout in dark mode and the
    /// reverse in light. Over a fill, whichever edge stands off it carries the
    /// tick's shape.
    private func tickEdge(on fill: SRGB) -> SRGB {
        let knockout = resolve(Theme.surface), core = resolve(Theme.onSurface)
        return contrastRatio(foreground: knockout, background: fill)
            >= contrastRatio(foreground: core, background: fill) ? knockout : core
    }

    private func resolveNSColor(_ nsColor: NSColor, appearance name: NSAppearance.Name? = nil) -> SRGB {
        let appearance = NSAppearance(named: name ?? Self.appearance) ?? NSApp.effectiveAppearance
        var result = SRGB(r: 0, g: 0, b: 0, a: 1)
        appearance.performAsCurrentDrawingAppearance {
            if let srgb = nsColor.usingColorSpace(.sRGB) {
                result = SRGB(
                    r: Double(srgb.redComponent),
                    g: Double(srgb.greenComponent),
                    b: Double(srgb.blueComponent),
                    a: Double(srgb.alphaComponent)
                )
            }
        }
        return result
    }

    private func contrastRatio(foreground: SRGB, background: SRGB) -> Double {
        let fg = foreground.a < 1 ? foreground.over(background) : foreground
        let l1 = max(fg.relativeLuminance, background.relativeLuminance)
        let l2 = min(fg.relativeLuminance, background.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    private func hex(_ value: Int) -> SRGB {
        SRGB(
            r: Double((value >> 16) & 0xff) / 255.0,
            g: Double((value >> 8) & 0xff) / 255.0,
            b: Double(value & 0xff) / 255.0,
            a: 1
        )
    }

    // MARK: - WCAG AA Small Text (>= 4.5:1)

    @Test("All small-text foreground/background token pairs meet WCAG AA (>= 4.5:1)", arguments: appearances)
    func smallTextContrastMeetsWCAGAA(mode: String) {
        Self.$appearance.withValue(Self.named(mode)) { smallTextContrast(mode: mode) }
    }

    private func smallTextContrast(mode: String) {
        let surface = resolve(Theme.surface)
        let card = resolve(Theme.card)
        let containerLow = resolve(Theme.surfaceContainerLow)
        let containerHigh = resolve(Theme.surfaceContainerHigh)
        let containerLowest = resolve(Theme.surfaceContainerLowest)
        let expandedRowBg = resolve(Theme.surfaceContainerHighest.opacity(0.25)).over(card)
        let inspectorInnerCard = resolve(Theme.surfaceContainerLowest.opacity(0.6)).over(card)
        let lightSettingsBg = hex(0xebebec)

        let pairs: [(String, SRGB, SRGB)] = [
            ("onSurface on surface", resolve(Theme.onSurface), surface),
            ("onSurface on card", resolve(Theme.onSurface), card),
            ("onSurface on surfaceContainerLow", resolve(Theme.onSurface), containerLow),
            ("onSurface on surfaceContainerHigh", resolve(Theme.onSurface), containerHigh),
            ("onSurface on surfaceContainerLowest", resolve(Theme.onSurface), containerLowest),
            ("onSurface on expandedRowBg", resolve(Theme.onSurface), expandedRowBg),
            ("onSurface on inspectorInnerCard", resolve(Theme.onSurface), inspectorInnerCard),

            ("onSurfaceVariant on surface", resolve(Theme.onSurfaceVariant), surface),
            ("onSurfaceVariant on card", resolve(Theme.onSurfaceVariant), card),
            ("onSurfaceVariant on surfaceContainerHigh", resolve(Theme.onSurfaceVariant), containerHigh),
            ("onSurfaceVariant on inspectorInnerCard", resolve(Theme.onSurfaceVariant), inspectorInnerCard),
            ("onSurfaceVariant(0.8) on card", resolve(Theme.onSurfaceVariant.opacity(0.8)), card),
            ("onSurfaceVariant(0.8) on surfaceContainerHigh", resolve(Theme.onSurfaceVariant.opacity(0.8)), containerHigh),

            // An open group's card (surfaceContainerHigh) carries the pool rows'
            // captions: reset countdowns, stale notes, spent words.
            ("outline on open group card", resolve(Theme.outline), containerHigh),
            ("tertiary on open group card", resolve(Theme.tertiary), containerHigh),
            ("error on open group card", resolve(Theme.error), containerHigh),
            // The same captions on a hovered row inside the card.
            ("outline on hovered open group row", resolve(Theme.outline), resolve(Theme.rowHover).over(containerHigh)),
            ("tertiary on hovered open group row", resolve(Theme.tertiary), resolve(Theme.rowHover).over(containerHigh)),
            ("error on hovered open group row", resolve(Theme.error), resolve(Theme.rowHover).over(containerHigh)),
            ("outline on surface", resolve(Theme.outline), surface),
            ("outline on card", resolve(Theme.outline), card),
            ("outline on expandedRowBg", resolve(Theme.outline), expandedRowBg),
            ("outline on inspectorInnerCard", resolve(Theme.outline), inspectorInnerCard),

            ("primary on card", resolve(Theme.primary), card),
            ("primary on inspectorInnerCard", resolve(Theme.primary), inspectorInnerCard),
            ("secondary on card", resolve(Theme.secondary), card),
            ("tertiary on card", resolve(Theme.tertiary), card),
            ("tertiary on inspectorInnerCard", resolve(Theme.tertiary), inspectorInnerCard),
            ("error on card", resolve(Theme.error), card),
            ("error on inspectorInnerCard", resolve(Theme.error), inspectorInnerCard),

            // Exhausted countdown badge small text (9.5pt white on Theme.errorBadge)
            ("exhausted countdown badge white text on errorBadge", hex(0xffffff), resolve(Theme.errorBadge)),
            // Blocked / exhausted inspector headline (14.5pt semibold) on tinted errorBold summary card
            ("blocked inspector headline on tinted errorBold card",
             resolve(MetricDetailModalView.headlineColor(for: .blocked, warnsEarlyRunOut: false)),
             resolve(Theme.errorBold.opacity(0.12)).over(card)),
            // Stale reset caption on expanded row surface (full opacity Theme.outline)
            ("stale reset caption (outline) on expandedRow", resolve(Theme.outline), resolve(Theme.surfaceContainerHighest.opacity(0.22)).over(card)),

            // Menu bar caveat & critical text on dark and light menu bars
            ("MenuBar caveat on dark menu bar", resolveNSColor(MenuBarGlance.color(for: .caveat), appearance: .darkAqua), resolve(Theme.card, appearance: .darkAqua)),
            ("MenuBar caveat on light menu bar (#f0f0f0)", resolveNSColor(MenuBarGlance.color(for: .caveat), appearance: .aqua), hex(0xf0f0f0)),
            ("MenuBar caveat on white menu bar", resolveNSColor(MenuBarGlance.color(for: .caveat), appearance: .aqua), hex(0xffffff)),
            ("MenuBar critical on dark menu bar", resolveNSColor(MenuBarGlance.color(for: .critical), appearance: .darkAqua), resolve(Theme.card, appearance: .darkAqua)),
            ("MenuBar critical on light menu bar (#f0f0f0)", resolveNSColor(MenuBarGlance.color(for: .critical), appearance: .aqua), hex(0xf0f0f0)),
            ("MenuBar critical on white menu bar", resolveNSColor(MenuBarGlance.color(for: .critical), appearance: .aqua), hex(0xffffff)),

            // Inspector segmented control text (selected dark text on primary pill; unselected on well)
            ("chart mode selected text on primary pill", resolve(Theme.surfaceContainerLowest), resolve(Theme.primary)),
            ("chart mode unselected text on well", resolve(Theme.onSurfaceVariant), containerLowest),

            // Out-of-scope Settings light appearance secondary text coherence
            ("systemSecondaryText on light Settings form", resolve(Theme.systemSecondaryText, appearance: .aqua), lightSettingsBg),
        ]

        // A History filter chip's label: onSurface on a selected chip's 16%
        // wash of its kind's tint, onSurfaceVariant on an unselected one.
        let chips = AIEventKind.allCases.flatMap { kind -> [(String, SRGB, SRGB)] in
            let wash = resolve(EventsPresentation.kindTint(kind).opacity(0.16)).over(surface)
            return [("\(kind) selected chip label", resolve(Theme.onSurface), wash),
                    ("unselected chip label", resolve(Theme.onSurfaceVariant), surface)]
        }

        // The stale-count badge on a group header: its count on the badge's
        // amber wash, on a collapsed row and on an open group's header.
        let headers = [("row", card),
                       ("open header", resolve(Theme.onSurface.opacity(ProviderGridView.openHeaderTint)).over(containerHigh)),
                       ("hovered open header", resolve(Theme.onSurface.opacity(ProviderGridView.openHeaderHoverTint)).over(containerHigh))]
        let badges = headers.map { name, ground in
            ("stale badge count on \(name)", resolve(Theme.onSurface), resolve(Theme.tertiary.opacity(0.16)).over(ground))
        }

        for (label, fg, bg) in pairs + chips + badges {
            let ratio = contrastRatio(foreground: fg, background: bg)
            #expect(ratio >= 4.5, "\(mode): \(label) measured \(String(format: "%.2f", ratio)):1 (required >= 4.5:1)")
        }
    }

    // MARK: - WCAG AA Non-Text UI Components (>= 3.0:1)

    @Test("All non-text UI component token pairs meet WCAG AA (>= 3.0:1)", arguments: appearances)
    func uiComponentContrastMeetsWCAGAA(mode: String) {
        Self.$appearance.withValue(Self.named(mode)) { uiComponentContrast(mode: mode) }
    }

    private func uiComponentContrast(mode: String) {
        let surface = resolve(Theme.surface)
        let card = resolve(Theme.card)
        let track = resolve(Theme.surfaceContainerHighest)
        let inspectorInnerCard = resolve(Theme.surfaceContainerLowest.opacity(0.6)).over(card)

        let pairs: [(String, SRGB, SRGB)] = [
            ("healthy fill on card", resolve(Theme.healthy), card),
            ("healthy fill on track", resolve(Theme.healthy), track),
            ("caution fill on card", resolve(Theme.cautionFill), card),
            ("caution fill on track", resolve(Theme.cautionFill), track),
            ("error fill on card", resolve(Theme.error), card),
            ("error fill on track", resolve(Theme.error), track),
            ("errorBold fill on card", resolve(Theme.errorBold), card),
            ("errorBold fill on track", resolve(Theme.errorBold), track),
            ("errorBold fill on surface", resolve(Theme.errorBold), surface),
            ("errorBold fill on inspectorInnerCard", resolve(Theme.errorBold), inspectorInnerCard),
            ("primary fill on card", resolve(Theme.primary), card),
            ("primary fill on track", resolve(Theme.primary), track),
            ("pace marker (onSurface) on track", resolve(Theme.onSurface), track),
            // Over a fill the tick's knockout or its core is its edge.
            ("pace marker on healthy fill", tickEdge(on: resolve(Theme.healthy)), resolve(Theme.healthy)),
            ("pace marker on caution fill", tickEdge(on: resolve(Theme.cautionFill)), resolve(Theme.cautionFill)),
            ("pace marker on error fill", tickEdge(on: resolve(Theme.error)), resolve(Theme.error)),
            // A spent track's stripes against their own wash, which sits on an
            // opaque `Theme.surface` base whatever the row behind it is.
            ("spent stripes on spent wash", resolve(Theme.errorBold),
             resolve(Theme.errorBold.opacity(SpentTrack.baseOpacity)).over(surface)),
            // The stripes against every row a spent bar sits on carry the
            // bar's shape: a row, a hovered row, an open group's card and its
            // header (resting and hovered), as the views draw them.
            ("spent stripes on card", resolve(Theme.errorBold), card),
            ("spent stripes on hovered row", resolve(Theme.errorBold), resolve(Theme.rowHover).over(card)),
            ("spent stripes on open group card", resolve(Theme.errorBold), resolve(Theme.surfaceContainerHigh)),
            ("spent stripes on hovered open group row", resolve(Theme.errorBold),
             resolve(Theme.rowHover).over(resolve(Theme.surfaceContainerHigh))),
            ("spent stripes on open group header", resolve(Theme.errorBold),
             resolve(Theme.onSurface.opacity(ProviderGridView.openHeaderTint)).over(resolve(Theme.surfaceContainerHigh))),
            ("spent stripes on hovered open group header", resolve(Theme.errorBold),
             resolve(Theme.onSurface.opacity(ProviderGridView.openHeaderHoverTint)).over(resolve(Theme.surfaceContainerHigh))),
            // A track's extent: its hairline edge against the row and hover.
            ("usage track edge on card", resolve(Theme.outline.opacity(GlanceColors.trackEdgeOpacity)).over(card), card),
            ("usage track edge on hovered row",
             resolve(Theme.outline.opacity(GlanceColors.trackEdgeOpacity)).over(resolve(Theme.rowHover).over(card)),
             resolve(Theme.rowHover).over(card)),
            // A stale bar dims its track and fill but not its tick
            // (`UsageBar.dimmed`): the knockout against a dimmed fill.
            ("pace marker on dimmed caution fill",
             tickEdge(on: resolve(Theme.cautionFill.opacity(UsageBar.dimmedOpacity)).over(card)),
             resolve(Theme.cautionFill.opacity(UsageBar.dimmedOpacity)).over(card)),
            ("pace marker on stale healthy fill",
             tickEdge(on: resolve(Theme.healthy.opacity(0.55)).over(card)),
             resolve(Theme.healthy.opacity(0.55)).over(card)),
            ("chart mode selected pill (primary) on well", resolve(Theme.primary), resolve(Theme.surfaceContainerLowest)),
            ("MenuBar critical on menu bar", resolveNSColor(MenuBarGlance.color(for: .critical)), card),
            // An open group's card edge against the card around it.
            ("open group card edge on card", resolve(ProviderGridView.cardEdge).over(card), card),
        ]

        // Health rails, on a row and inside an open group's card. The
        // neutral rail is deliberately faint: it carries no verdict.
        let containerHigh = resolve(Theme.surfaceContainerHigh)
        let rails = [ProviderGridPresentation.Health.healthy, .caution, .spent].flatMap { health in
            [("\(health) rail on card", resolve(ProviderGridView.railColor(health)), card),
             ("\(health) rail on open group card", resolve(ProviderGridView.railColor(health)), containerHigh)]
        }
        // Event markers on the History and inspector charts, and a selected
        // chip's glyph on its own wash.
        let markers = AIEventKind.allCases.flatMap { kind in
            let tint = resolve(EventsPresentation.kindTint(kind))
            return [("\(kind) marker on card", tint, card),
                    ("\(kind) marker on chart well", tint, resolve(Theme.surfaceContainerLowest)),
                    ("\(kind) chip glyph on its wash", tint,
                     resolve(EventsPresentation.kindTint(kind).opacity(0.16)).over(surface))]
        }

        // The Tokens chart's stacked layers, at the opacity this appearance
        // draws them, on the widget panel.
        let lightMode = Self.appearance == .aqua
        let layers = TokenUsagePresentation.tokenVendors.map { vendor in
            ("\(vendor) token layer on widget panel",
             resolve(TokenUsageChartView.layerColor(vendor).opacity(TokenUsageChartView.layerOpacity(light: lightMode))).over(surface),
             surface)
        }
        // History's pace card: the allowance bar's fill on its track, which
        // sits on the card. Amber here is the fill token, not the text one.
        let paceTrack = resolve(Theme.surfaceContainerHigh).over(card)
        let paceFills = [HistoryPresentation.PaceStatus.aheadOfPace, .onPace, .underPace].map { status in
            ("History \(status) allowance fill on its track", resolve(HistoryRootView.paceFillColor(status)), paceTrack)
        }
        // The stale badge's warning glyph on its own wash.
        let staleGlyph = [("stale badge glyph on its wash", resolve(Theme.tertiary), resolve(Theme.tertiary.opacity(0.16)).over(card))]

        for (label, fg, bg) in pairs + rails + markers + layers + paceFills + staleGlyph {
            let ratio = contrastRatio(foreground: fg, background: bg)
            #expect(ratio >= 3.0, "\(mode): \(label) measured \(String(format: "%.2f", ratio)):1 (required >= 3.0:1)")
        }
    }

    /// Amber is two tokens in light mode. A bar takes the fill amber: the
    /// text amber also clears 3:1 on the track, so contrast alone cannot
    /// catch the bar turning brown again.
    @Test("History's ahead-of-pace bar uses the fill amber, not the text amber, in light mode")
    func paceBarUsesFillAmberInLight() {
        let bar = resolve(HistoryRootView.paceFillColor(.aheadOfPace), appearance: .aqua)
        let textAmber = resolve(Theme.tertiary, appearance: .aqua)
        let fillAmber = resolve(Theme.cautionFill, appearance: .aqua)
        #expect(bar != textAmber)
        #expect(bar == fillAmber)
    }

    // MARK: - Reduce Motion Compliance

    @Test("Reduce Motion disables golden ticket glints without hiding the ticket")
    func reduceMotionDisablesTicketGlints() throws {
        #expect(!GoldenTicketGlintState.motionAdjusted(isGlinting: true, reduceMotion: true))
        #expect(!GoldenTicketGlintState.shouldContinueAnimation(isCancelled: false, reduceMotion: true))
        #expect(GoldenTicketGlintState.shouldContinueAnimation(isCancelled: false, reduceMotion: false))

        // Verify GoldenTicketView renders cleanly in the host
        let view = GoldenTicketView(index: 0)
            .environment(\.colorScheme, .dark)
            .frame(width: 24, height: 24)
            .background(Theme.card)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
    }

    @Test("PopoverInspection and FooterActionsView disable motion under Reduce Motion")
    func reduceMotionDisablesInspectorAndRefreshMotion() {
        // Inspector open/close animations & scale transition
        #expect(PopoverInspection.openAnimation(reduceMotion: true) == nil)
        #expect(PopoverInspection.closeAnimation(reduceMotion: true) == nil)
        #expect(!PopoverInspection.usesScaleTransition(reduceMotion: true))
        #expect(PopoverInspection.openAnimation(reduceMotion: false) != nil)
        #expect(PopoverInspection.closeAnimation(reduceMotion: false) != nil)
        #expect(PopoverInspection.usesScaleTransition(reduceMotion: false))

        let inspection = PopoverInspection()
        inspection.snapshot = GlanceFixtures.batch.first
        #expect(inspection.snapshot != nil)
        #expect(inspection.dismiss(reduceMotion: true))
        #expect(inspection.snapshot == nil)
        #expect(!inspection.dismiss(reduceMotion: true))

        // Footer refresh icon rotation
        #expect(FooterActionsView.refreshRotationDegrees(isRefreshing: true, reduceMotion: true) == 0)
        #expect(FooterActionsView.refreshAnimation(isRefreshing: true, reduceMotion: true) == nil)
        #expect(FooterActionsView.refreshRotationDegrees(isRefreshing: true, reduceMotion: false) == 360)
        #expect(FooterActionsView.refreshAnimation(isRefreshing: true, reduceMotion: false) != nil)
    }

    @Test("Stale Wallet credit rows preserve freshness in spoken labels")
    func staleWalletCreditRowsSpeakFreshness() {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        var claude = GlanceFixtures.snapshot(
            "claude-stale", .claude, "Claude", plan: "Max",
            [GlanceFixtures.bar("WK", 0.3, resetsInHours: 100, windowHours: 168)]
        )
        claude.apiCredits = [
            APICreditEntry(
                id: "claude-stale|claude.extra-usage",
                vendorId: .claude,
                label: "Extra usage",
                metric: .currency(balance: 42, limit: 200, spent: nil, currencyCode: "USD"),
                poolID: "claude.extra-usage",
                accountID: claude.id
            )
        ]
        claude.staleReading = StaleReading(reason: .offline, at: now)

        let wallet = WalletPresentation(snapshots: [claude], now: now)
        #expect(wallet.rows.count == 1)
        #expect(wallet.rows[0].tag == "last reading")
        #expect(wallet.rows[0].spoken.localizedCaseInsensitiveContains("stale"))
        #expect(wallet.rows[0].spoken.localizedCaseInsensitiveContains("last poll failed"))
    }

    @Test("Inspector forecast verdict warns only on early run-out and preserves spoken facts")
    func inspectorForecastVerdictOnlyWarnsOnEarlyRunOutAndPreservesSpeech() throws {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        // Behind pace: 20% used at 50% elapsed -> lasts until the reset (must NOT warn)
        let lastingBar = DualBarMetrics(
            primaryFraction: 0.20,
            expectedPaceFraction: 0.50,
            label: "WK",
            resetsAt: now.addingTimeInterval(84 * 3600),
            windowLength: 168 * 3600
        )
        let lastingResult = try #require(InspectorRunOut.compute(for: lastingBar, snapshotID: "c1", readings: nil, now: now))
        #expect(!lastingResult.runsOutBeforeReset)
        #expect(lastingResult.text.contains("lasts until the reset"))

        // Ahead of pace: 58% used at 28% elapsed -> runs out before reset (MUST warn)
        let earlyBar = DualBarMetrics(
            primaryFraction: 0.58,
            expectedPaceFraction: 0.28,
            label: "WK",
            resetsAt: now.addingTimeInterval(120 * 3600),
            windowLength: 168 * 3600
        )
        let earlyResult = try #require(InspectorRunOut.compute(for: earlyBar, snapshotID: "c2", readings: nil, now: now))
        #expect(earlyResult.runsOutBeforeReset)
        #expect(earlyResult.text.contains("before the reset"))

        let snap = GlanceFixtures.snapshot("c2", .claude, "Primary", plan: "Max", [earlyBar])
        let detail = MetricDetailPresentation(snapshot: snap, now: now)
        let spoken = MetricDetailModalView.summaryAccessibilityLabel(
            summary: detail.summary,
            warnsEarlyRunOut: true,
            isAheadOfPace: true,
            runOutText: earlyResult.text
        )
        #expect(spoken.contains("Primary"))
        #expect(spoken.contains("On track to run out"))
        #expect(!spoken.contains("Healthy"))
        #expect(spoken.contains("58 percent used"))
        #expect(spoken.contains("Resets in"))
        #expect(spoken.contains("before the reset"))

        // Unknown reset with rising recent history: must NOT set runsOutBeforeReset or claim "before the reset"
        let undatedBar = DualBarMetrics(primaryFraction: 0.58, label: "5H")
        let undatedReadings = (0..<4).map { i in
            QuotaHistoryStore.ReadingRecord(
                vendor: "opencode-go", barLabel: "5H",
                measuredAt: now.addingTimeInterval(-Double(30 - i * 10) * 60),
                fraction: 0.40 + Double(i) * 0.06,
                isBlocked: false, confidence: .measured, urgency: .none,
                resetsAt: nil, windowLength: nil, elapsedOnly: false
            )
        }
        let undatedResult = try #require(InspectorRunOut.compute(for: undatedBar, snapshotID: "opencode-go", readings: undatedReadings, now: now))
        #expect(!undatedResult.runsOutBeforeReset)
        #expect(!undatedResult.text.contains("before the reset"))
    }

    @Test("Collapsed group subtitle distinguishes vendor-blocked pools from exhausted ones")
    func collapsedGroupSubtitleDistinguishesBlockedFromSpent() {
        let now = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let blockedBar = DualBarMetrics(
            primaryFraction: 0.40,
            label: "MO",
            isBlocked: true,
            resetsAt: now.addingTimeInterval(48 * 3600),
            windowLength: 30 * 86_400
        )
        let blockedSnap = GlanceFixtures.snapshot("opencode", .opencode, "OpenCode Go", [blockedBar])
        let exhaustedBar = DualBarMetrics(
            primaryFraction: 1.0,
            label: "WK",
            resetsAt: now.addingTimeInterval(24 * 3600),
            windowLength: 168 * 3600
        )
        let exhaustedSnap = GlanceFixtures.snapshot("claude-spent", .claude, "Secondary", [exhaustedBar])
        let grid = ProviderGridPresentation(snapshots: [blockedSnap, exhaustedSnap], serviceOrder: [.deepseek, .claude], now: now)
        #expect(grid.groups.first(where: { $0.id == .deepseek })?.subtitle == "1 blocked")
        #expect(grid.groups.first(where: { $0.id == .claude })?.subtitle == "1 spent")
    }
}
