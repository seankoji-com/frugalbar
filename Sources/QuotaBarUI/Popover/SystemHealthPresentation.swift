import SwiftUI
import QuotaBarCore

/// Shared presentation mapping from a `SystemHealthSummary` to the header and
/// footer indicators.
///
/// The popover footer and the desktop widget header each render an aggregate
/// health indicator (symbol, colour, text). The footer names the most recent
/// check separately from the age of the figures retained after a failed poll.
enum SystemHealthPresentation {

    // `nonisolated`: pure functions of their arguments, so synchronous,
    // non-isolated `@Test`s can call them directly. Kept deliberately free of
    // any main-actor isolation inference so the presentation logic stays
    // purely testable.
    nonisolated static func symbol(for summary: SystemHealthSummary) -> String {
        guard summary.hasAnyReading else { return "minus.circle" }
        switch summary.worstUrgency {
        case .none:     return "checkmark.circle.fill"
        case .warning:  return "exclamationmark.circle.fill"
        case .critical: return "exclamationmark.octagon.fill"
        }
    }

    nonisolated static func color(for summary: SystemHealthSummary) -> Color {
        guard summary.hasAnyReading else { return Theme.outline }
        switch summary.worstUrgency {
        case .none:     return Theme.secondary
        case .warning:  return Theme.tertiary
        case .critical: return Theme.error
        }
    }

    nonisolated static func text(for summary: SystemHealthSummary) -> String {
        var parts: [String] = []
        if summary.hasAnyReading {
            switch summary.worstUrgency {
            case .none:     parts.append("All quotas healthy")
            case .warning:  parts.append("\(summary.warningCount) running low")
            case .critical: parts.append("\(summary.criticalCount) critical")
            }
        } else {
            parts.append("No readings")
        }
        if summary.unavailableCount > 0 {
            parts.append("\(summary.unavailableCount) not readable")
        }
        // Said separately from "not readable": a stale provider still has a
        // reading, so it counts as read everywhere else — but the person
        // looking at hour-old figures needs to know they are hour-old.
        if summary.staleCount > 0 {
            parts.append("\(summary.staleCount) stale")
        }
        return parts.joined(separator: " · ")
    }

    /// What the popover footer says about the last check, for sight and
    /// speech alike: only the check's own failures. Quota and balance
    /// pressure live in Subscriptions and the Wallet; the worst-urgency
    /// wording here counted a low OpenRouter balance as "1 critical", and its
    /// glyph showed a green check beside an offline provider.
    enum CheckState: Equatable { case noReadings, partial, complete }

    nonisolated static func checkState(for summary: SystemHealthSummary) -> CheckState {
        if !summary.hasAnyReading { return .noReadings }
        return summary.failedCount > 0 || summary.staleCount > 0 ? .partial : .complete
    }

    /// "1 not readable · 1 stale", or nil when the check read everything.
    nonisolated static func checkProblems(for summary: SystemHealthSummary) -> String? {
        let parts = [summary.failedCount > 0 ? "\(summary.failedCount) not readable" : nil,
                     summary.staleCount > 0 ? "\(summary.staleCount) stale" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Which providers the footer's counts are about, one per line with the reason,
    /// for the tooltip ("4 not readable" said how many, never which). Nil when the
    /// check read everything. Names come from the summary, never inferred.
    nonisolated static func problemsDetail(for summary: SystemHealthSummary) -> String? {
        func lines(_ problems: [SystemHealthSummary.Problem]) -> String {
            problems.map { "• \($0.name): \($0.reason)" }.joined(separator: "\n")
        }
        var sections: [String] = []
        if !summary.failedProviders.isEmpty {
            sections.append("Not readable (the newest poll returned nothing):\n" + lines(summary.failedProviders))
        }
        if !summary.staleProviders.isEmpty {
            sections.append("Stale (the newest poll failed, so the figures are from an earlier one):\n"
                            + lines(summary.staleProviders))
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    /// The same providers in one spoken sentence per kind.
    nonisolated static func problemsSpoken(for summary: SystemHealthSummary) -> String? {
        func names(_ problems: [SystemHealthSummary.Problem]) -> String {
            problems.map { "\($0.name), \($0.reason)" }.joined(separator: "; ")
        }
        var parts: [String] = []
        if !summary.failedProviders.isEmpty { parts.append("Not readable: " + names(summary.failedProviders)) }
        if !summary.staleProviders.isEmpty { parts.append("Stale: " + names(summary.staleProviders)) }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }

    nonisolated static func checkSpoken(for summary: SystemHealthSummary) -> String {
        // Said about what was checked: a provider nobody set up was skipped,
        // not failed, and "every provider" overstated a check that skipped some.
        switch checkState(for: summary) {
        case .noReadings:
            summary.failedCount > 0 ? "No provider could be read" : "Nothing set up to check"
        case .complete: "Every configured provider was read"
        case .partial: checkProblems(for: summary) ?? "Some providers could not be read"
        }
    }

    /// `now` is a parameter, not a captured `Date()`, so a test can assert an
    /// exact boundary ("59s", not "60s") instead of racing the clock between
    /// building the input date and reading it back.
    nonisolated static func elapsed(since date: Date, now: Date = Date()) -> String {
        let interval = max(0, now.timeIntervalSince(date))
        if interval < 60 { return "\(Int(interval.rounded()))s" }
        if interval < 3600 { return "\(Int((interval / 60).rounded()))m" }
        return "\(Int((interval / 3600).rounded()))h"
    }

    nonisolated static func pollStatus(
        lastAttemptAt: Date?, isRefreshing: Bool, now: Date
    ) -> String {
        if isRefreshing { return "Checking…" }
        guard let lastAttemptAt else { return "Not checked" }
        if now.timeIntervalSince(lastAttemptAt) < 60 { return "Checked now" }
        return "Checked \(elapsed(since: lastAttemptAt, now: now)) ago"
    }
}
