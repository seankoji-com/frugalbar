import SwiftUI
import QuotaBarCore

enum ResetNewsState: Equatable {
    case loading
    case loaded([AIEvent])
    case readFailed
}

struct ResetNewsSection: View {
    let state: ResetNewsState
    let now: Date
    var onSeeAll: () -> Void = { HistoryWindow.show(tab: .events) }

    @Environment(\.timeZone) private var timeZone

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.stackGap) {
            HStack(alignment: .firstTextBaseline) {
                Text("Reset News")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.onSurface)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(action: onSeeAll) {
                    HStack(spacing: 4) {
                        Text("See all")
                        Image(systemName: "chevron.right")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("See all events in History")
            }
            .padding(.horizontal, 4)

            GlanceCard {
                switch state {
                case .loading:
                    message("Reading reset history…", symbol: "clock", tint: Theme.outline)
                case .readFailed:
                    message("Couldn’t read reset history", symbol: "exclamationmark.triangle", tint: Theme.error)
                case .loaded(let events) where events.isEmpty:
                    message("No unusual resets recorded in the last 7 days", symbol: "checkmark.circle", tint: Theme.secondary)
                case .loaded(let events):
                    ForEach(events) { event in
                        row(event)
                        Divider()
                    }
                    HStack {
                        Text("Last 7 days")
                        Spacer()
                        Text(timeCaption(for: events))
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.onSurfaceVariant)
                    .padding(.horizontal, Theme.cardPadding)
                    .padding(.vertical, 7)
                }
            }
        }
    }

    private func message(_ title: String, symbol: String, tint: Color) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.cardPadding)
            .padding(.vertical, 12)
    }

    private func row(_ event: AIEvent) -> some View {
        HStack(alignment: .top, spacing: 9) {
            VendorAvatarView(vendorId: event.vendorId, status: .healthy, size: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(event.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                evidence(for: event)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            let stamp = timestamp(event.occurredAt)
            VStack(alignment: .trailing, spacing: 1) {
                Text(stamp.time).font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                Text(stamp.day).font(.system(size: 10.5))
            }
            .foregroundStyle(Theme.onSurfaceVariant)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(stamp.day), \(stamp.time), \(timeZone.abbreviation(for: event.occurredAt) ?? "local time")")
        }
        .padding(.horizontal, Theme.cardPadding)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func evidence(for event: AIEvent) -> some View {
        if case .resetTracker(let name) = event.source {
            let link = EventsPresentation.openableURL(for: event)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                sourceTag(link == nil ? "Public tracker" : "Vendor post", symbol: "megaphone", tint: Theme.onSurfaceVariant)
                Text("Via \(ResetTracker.named(name)?.host ?? name)")
                    .fixedSize(horizontal: false, vertical: true)
                if let link {
                    Link("Open post ↗", destination: link)
                        .foregroundStyle(Theme.primary)
                        .fixedSize()
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.onSurfaceVariant)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                sourceTag("Your account", symbol: "person.fill", tint: Theme.primary)
                if let detail = Self.accountEvidence(for: event) {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func sourceTag(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }

    /// The restore detail starts with the measured change. Later clauses can
    /// contain likely causes or a countdown relative to the original poll.
    static func accountEvidence(for event: AIEvent) -> String? {
        guard let detail = event.detail else { return nil }
        if event.kind == .usageRestored {
            return detail.split(separator: ";", maxSplits: 1).first.map(String.init)
        }
        return detail
    }

    private func timestamp(_ date: Date) -> (time: String, day: String) {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: date)
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return (time, formatter.string(from: date))
    }

    private func timeCaption(for events: [AIEvent]) -> String {
        let zone = timeZone.abbreviation(for: now)
        if let zone, events.allSatisfy({ timeZone.abbreviation(for: $0.occurredAt) == zone }) {
            return "Times \(zone)"
        }
        return "Local times"
    }
}
