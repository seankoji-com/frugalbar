import AppKit
import SwiftUI

/// Design system tokens for FrugalBar matching DESIGN.md and stitch designs.
///
/// Every colour follows the system appearance (owner, 2 Dec 2026): each token
/// is an `NSColor` with a dynamic provider, so SwiftUI resolves it against the
/// view's own appearance and AppKit against the window's. The dark values are
/// the original palette; the light ones were chosen to hold the same WCAG
/// pairs, and `GlanceAccessibilityInvariantTests` checks every pair in both.
public enum Theme {
    /// A colour with one value for the light appearance and one for dark.
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: adaptiveNSColor(light: light, dark: dark))
    }

    static func adaptiveNSColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static func adaptive(light: Int, dark: Int) -> Color {
        adaptive(light: rgb(light), dark: rgb(dark))
    }

    static func rgb(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    /// The page behind the cards, for AppKit windows that paint it themselves.
    public static let surfaceNSColor = adaptiveNSColor(light: rgb(0xececef), dark: rgb(0x0a0a0b))

    // MARK: - Surface colors
    /// The page behind the cards. Near-black rather than the previous #121317
    /// so the card surface below reads as genuinely lifted off it. The floating
    /// card look needs contrast between ground and card; translucent cards on a
    /// near-identical ground collapsed the whole popover into one slab. In
    /// light, a pale grey under white cards does the same job.
    public static let surface = Color(nsColor: surfaceNSColor)                        // #ececef / #0a0a0b
    public static let surfaceDim = adaptive(light: 0xececef, dark: 0x0a0a0b)

    /// Card fill. Solid on purpose: stacking `.opacity()` over a near-identical
    /// ground is what made the old cards indistinguishable from the page.
    public static let card = adaptive(light: 0xffffff, dark: 0x1c1d20)
    public static let surfaceContainerLow = adaptive(light: 0xf6f6f8, dark: 0x1a1b1f)
    public static let surfaceContainer = adaptive(light: 0xf2f2f5, dark: 0x1e1f23)
    /// Also an open group's card: lifted in dark, a faint inset grey in light.
    public static let surfaceContainerHigh = adaptive(light: 0xf1f1f4, dark: 0x292a2e)
    /// Usage tracks. Every quota fill clears 3:1 against it in both. The light
    /// track is pale so an orange fill can still read as orange; its extent is
    /// carried by the hairline edge (`GlanceColors.trackEdge`).
    public static let surfaceContainerHighest = adaptive(light: 0xe6e6ea, dark: 0x343539)
    public static let surfaceContainerLowest = adaptive(light: 0xf8f8fa, dark: 0x0d0e12)

    /// The track and chosen segment of a small custom segmented control, matched to
    /// the system one beside it.
    static let segmentTrack = adaptive(light: 0xe6e6ea, dark: 0x2c2d31)
    static let segmentSelected = adaptive(light: 0xffffff, dark: 0x5b5c61)

    // MARK: - Content colors
    public static let onSurface = adaptive(light: 0x1b1c1f, dark: 0xe3e2e7)
    public static let onSurfaceVariant = adaptive(light: 0x3f4450, dark: 0xc1c6d7)
    /// Lightened from #8b90a0, which measured 4.27:1 as tile metadata on the
    /// History window's selected tile (#2b2e36): under WCAG's 4.5:1 for small
    /// text. #9a9fae is about 5.1:1 there and 6.4:1 on `card`.
    public static let outline = adaptive(light: 0x5f6471, dark: 0x9a9fae)
    public static let outlineVariant = adaptive(light: 0xc3c6cf, dark: 0x414755)

    // MARK: - Accent & Status colors
    public static let primary = adaptive(light: 0x2a5bb5, dark: 0xadc6ff)
    /// Success / healthy green. The dark neon is far under 3:1 on white, so
    /// light uses a deep green that still clears 3:1 on the track.
    public static let secondary = adaptive(light: 0x1a7f37, dark: 0x53e16f)
    public static let healthy = adaptive(light: 0x1a7f37, dark: 0x53e16f)
    /// Warning amber for text. Light needs a burnt amber to clear 4.5:1 on a
    /// hovered row inside an open group's card.
    public static let tertiary = adaptive(light: 0x9c5100, dark: 0xffb874)
    /// Warning amber for fills and rails, which need 3:1, not 4.5:1. Light
    /// mode keeps it orange: the text amber read as brown on a bar (review of
    /// the 2 Dec 2026 light mode). Dark is the same as `tertiary`.
    public static let cautionFill = adaptive(light: 0xc86400, dark: 0xffb874)
    public static let tertiaryContainer = adaptive(light: 0xd47b00, dark: 0xd47b00)
    /// Critical coral for text that is critically low but not spent.
    public static let error = adaptive(light: 0xb3261e, dark: 0xffb4ab)
    public static let errorContainer = adaptive(light: 0x93000a, dark: 0x93000a)
    /// Saturated red for filled shapes. `error` is tuned for text on a dark
    /// ground and reads as pink once it is 8pt tall and 130pt wide — which put
    /// an exhausted quota and a merely over-pace one in the same colour. The
    /// over-pace delta keeps `error`; only "there is nothing left" gets this.
    /// Tuned to #ea4444 so partial blocked fills on `surfaceContainerHighest`
    /// (#343539) clear WCAG 1.4.11 (>= 3.0:1).
    /// Light uses #cf222e, which clears 3:1 on the track and the page.
    public static let errorBold = adaptive(light: 0xcf222e, dark: 0xea4444)
    /// Deeper crimson for white-on-red small-text badges (e.g. exhausted countdown
    /// pill): #c42727 yields 5.66:1 against #ffffff, meeting WCAG AA >= 4.5:1.
    public static let errorBadge = adaptive(light: 0xc42727, dark: 0xc42727)
    /// Subtle top rim light for floating dark cards and tactile hover fill for
    /// rows. In light the rim is a faint shade and hover darkens the row.
    public static let cardRimTop = adaptive(light: rgb(0x000000, alpha: 0.08), dark: rgb(0xffffff, alpha: 0.11))
    public static let rowHover = adaptive(light: rgb(0x000000, alpha: 0.04), dark: rgb(0xffffff, alpha: 0.045))

    /// Secondary text in the system-appearance windows (Settings). The system
    /// `.secondary` label is 50% black, which on a grouped form's #ebebec ground
    /// renders #767676 — 3.8:1, under WCAG's 4.5:1 for text this size — and
    /// `.tertiary` was fainter still. `primary` is itself black at 85% in the
    /// light appearance, so 62% of it measured #707070 (4.2:1); 75% renders
    /// about #555555 (6.6:1) there, stays adaptive, and is light grey on dark.
    public static let systemSecondaryText = Color.primary.opacity(0.75)

    // MARK: - Spacing & Geometry
    public static let popoverWidth: CGFloat = 384
    public static let edgeMargin: CGFloat = 12
    public static let sectionGap: CGFloat = 12
    public static let stackGap: CGFloat = 6
    public static let cornerRadius: CGFloat = 16
    /// Breathing room inside a card, distinct from the gutter between cards.
    public static let cardPadding: CGFloat = 14
    /// Comfortable row height. Two lines of 17pt/12.5pt text plus padding, or
    /// up to three stacked window bars, both land near this.
    public static let rowMinHeight: CGFloat = 56

    /// Width of the vendor name column. Narrowed from 132 when the bars moved
    /// into the three-column window grid: the card's 332pt of content is
    /// avatar 28 + 8 + name 112 + 8 + grid 176 (three 53pt columns, 8pt
    /// apart). The longest subtitle, "Resets on 1st of month", now scales a
    /// little and truncates past that; the row's tooltip carries it whole.
    public static let nameColumnWidth: CGFloat = 112

    /// Vendor mark in a popover row.
    public static let rowAvatarSize: CGFloat = 28
    /// Gap between a row's avatar, name column and window grid.
    public static let rowSpacing: CGFloat = 8
    /// Gap between the grid's 5H / WK / MO columns.
    public static let gridColumnSpacing: CGFloat = 8
    /// Where the grid starts, measured from the row's leading edge. The column
    /// header and the lines for non-window pools indent by exactly this, so
    /// both stay aligned with the cells if any of the three widths changes.
    public static let gridLeadingInset: CGFloat = rowAvatarSize + rowSpacing + nameColumnWidth

    /// Shared by the bar labels and the spend-window labels, so every token in
    /// the popover sits in one right-aligned column. 40pt fits the two-letter
    /// windows with room to spare; only the developer-limits section, which is
    /// suppressed unless a limit is elevated, has longer names.
    public static let tokenColumnWidth: CGFloat = 40

    // MARK: - Typography

    /// One scale, one role per token.
    ///
    /// The popover previously carried seventeen distinct font declarations
    /// across nine sizes and five weights, and set the same role — a plan name,
    /// a money figure — differently in different rows. Roles are distinguished
    /// by size and colour; weight is held as steady as the hierarchy allows.
    public enum Typography {
        /// Card headings.
        public static let cardTitle = Font.system(size: 20, weight: .semibold)
        /// Body copy inside a card.
        public static let cardBody  = Font.system(size: 14.5, weight: .regular)
        /// Primary call to action.
        public static let button    = Font.system(size: 16, weight: .semibold)

        /// Vendor names. Semibold, not bold: at 17pt in a 384pt popover bold
        /// reads as shouting, and every row shouting is the same as none.
        public static let title     = Font.system(size: 17, weight: .semibold)
        /// Plan names and reset text. One treatment for both — colour tells
        /// them apart, never size or weight.
        public static let subtitle  = Font.system(size: 12.5, weight: .regular)
        /// Every money figure in a row, balance and spend alike. Monospaced
        /// digits so the column does not jitter between refreshes.
        public static let numeric   = Font.system(size: 15, weight: .semibold).monospacedDigit()
        /// Boxed values in the no-denominator fallback layout.
        public static let chip      = Font.system(size: 12.5, weight: .semibold).monospacedDigit()
        /// Window tokens (5H / WK / MO / 1D). Monospaced so a stacked column
        /// has one width whatever the labels are.
        public static let token     = Font.system(size: 10.5, weight: .bold).monospaced()

        /// Percentage figure in window grid cells. Semibold tabular digits keep
        /// column figures aligned without bloating "%" or triggering downscaling
        /// in compact columns.
        public static let gridPercent = Font.system(size: 11, weight: .semibold).monospacedDigit()
        /// High-contrast compact reset countdown beneath or alongside grid bars.
        public static let gridReset   = Font.system(size: 10, weight: .medium).monospacedDigit()

        public static let footer     = Font.system(size: 12.5, weight: .semibold)
        public static let footerMeta = Font.system(size: 11, weight: .regular).monospacedDigit()
    }

    /// Tracking is a `Text` modifier rather than part of `Font`, so it travels
    /// alongside the scale. Large text tightens; small tokens open up.
    public enum Tracking {
        public static let cardTitle: CGFloat = -0.3
        public static let title: CGFloat = -0.2
        public static let numeric: CGFloat = -0.1
        // 0.8 was too loose on a monospaced face — the glyphs are already
        // padded to a fixed advance, so added tracking reads as "5 H".
        public static let token: CGFloat = 0.3
    }
}
