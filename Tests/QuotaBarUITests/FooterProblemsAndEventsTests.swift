import Foundation
import Testing
import QuotaBarCore
@testable import QuotaBarUI

/// The footer's "4 not readable" names its providers, and its events pill counts
/// only events the owner has not opened the list past.
@MainActor
struct FooterProblemsAndEventsTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func snapshot(_ vendor: VendorIdentifier, _ status: ProviderStatus,
                          stale: UnavailableReason? = nil) -> QuotaSnapshot {
        var snapshot = QuotaSnapshot(
            id: vendor.rawValue, vendorId: vendor, displayName: vendor.displayName,
            category: .aiSubscriptions, metric: .subscription(tierName: "x", renewalDate: nil),
            status: status, resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        if let stale { snapshot.staleReading = StaleReading(reason: stale, at: now.addingTimeInterval(60)) }
        return snapshot
    }

    @Test("the tooltip and the spoken label name each unreadable and stale provider with its reason")
    func problemsAreNamed() throws {
        let summary = SystemHealthSummary.compute(from: [
            snapshot(.deepseek, .unavailable(.rateLimited(retryAfter: nil))),
            snapshot(.kiro, .unavailable(.offline)),
            snapshot(.claude, .healthy, stale: .offline),
            snapshot(.gemini, .healthy),
            snapshot(.openrouter, .unavailable(.notConfigured)),  // Skipped, never a failure.
        ])
        #expect(summary.failedProviders.map(\.name) == [VendorIdentifier.deepseek.displayName, VendorIdentifier.kiro.displayName])
        #expect(summary.staleProviders.map(\.name) == [VendorIdentifier.claude.displayName])

        let detail = try #require(SystemHealthPresentation.problemsDetail(for: summary))
        #expect(detail.contains("Not readable"))
        #expect(detail.contains("• \(VendorIdentifier.deepseek.displayName): "))
        #expect(detail.contains("• \(VendorIdentifier.kiro.displayName): "))
        #expect(detail.contains("Stale"))
        #expect(detail.contains("• \(VendorIdentifier.claude.displayName): "))
        #expect(!detail.contains(VendorIdentifier.openrouter.displayName))
        #expect(!detail.contains(VendorIdentifier.gemini.displayName))

        let spoken = try #require(SystemHealthPresentation.problemsSpoken(for: summary))
        #expect(spoken.hasPrefix("Not readable: \(VendorIdentifier.deepseek.displayName), "))
        #expect(spoken.contains("Stale: \(VendorIdentifier.claude.displayName), "))
        // The counts the footer prints are the lengths of the lists it names.
        #expect(SystemHealthPresentation.checkProblems(for: summary) == "2 not readable · 1 stale")
    }

    @Test("a check that read everything has no problems to name")
    func noProblems() {
        let summary = SystemHealthSummary.compute(from: [snapshot(.claude, .healthy)])
        #expect(SystemHealthPresentation.problemsDetail(for: summary) == nil)
        #expect(SystemHealthPresentation.problemsSpoken(for: summary) == nil)
    }

    // MARK: - Events seen

    private func event(_ id: String, minute: Int) -> AIEvent {
        AIEvent(id: id, kind: .usageRestored, vendorId: .claude, title: "Event \(id)", detail: nil,
                occurredAt: now.addingTimeInterval(Double(minute) * 60),
                observedAt: now.addingTimeInterval(Double(minute) * 60),
                source: .quotaPoll, url: nil)
    }

    private func suite() throws -> (UserDefaults, String) {
        let name = "frugalbar-test-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    private func store(_ defaults: UserDefaults, events: @escaping @Sendable () -> [AIEvent]) -> QuotaStore {
        QuotaStore(manager: QuotaManager(providerFactory: { [] }),
                   eventsLoader: { _, _, _, _, _ in events() }, preferences: defaults)
    }

    @Test("opening the list clears the count, later events are new, and the mark survives a restart")
    func unseenEvents() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let box = EventBox([event("a", minute: 1), event("b", minute: 2)])

        let first = store(defaults) { box.events }
        await first.reloadRecentEvents(now: now)
        #expect(first.unseenEventCount == 2)

        first.markEventsSeen()
        #expect(first.unseenEventCount == 0)
        #expect(first.eventsSeenThrough == now.addingTimeInterval(120))

        // An event recorded after the mark is new again, and only it.
        box.events = [event("c", minute: 5), event("a", minute: 1), event("b", minute: 2)]
        await first.reloadRecentEvents(now: now)
        #expect(first.unseenEventCount == 1)

        // A new process reads the same mark from the preference suite.
        let second = store(defaults) { box.events }
        await second.reloadRecentEvents(now: now)
        #expect(second.unseenEventCount == 1)
        second.markEventsSeen()
        #expect(second.unseenEventCount == 0)
        #expect(store(defaults) { [] }.eventsSeenThrough == now.addingTimeInterval(300))
    }

    @Test("nothing read means nothing to mark, and the mark never moves backwards")
    func markNeverGuesses() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let box = EventBox([])
        let store = store(defaults) { box.events }
        await store.reloadRecentEvents(now: now)
        store.markEventsSeen()
        #expect(store.eventsSeenThrough == nil)
        #expect(defaults.object(forKey: QuotaStore.eventsSeenThroughKey) == nil)

        box.events = [event("a", minute: 9)]
        await store.reloadRecentEvents(now: now)
        store.markEventsSeen()
        box.events = [event("old", minute: 1)]
        await store.reloadRecentEvents(now: now)
        store.markEventsSeen()
        #expect(store.eventsSeenThrough == now.addingTimeInterval(540))
    }
}

/// A mutable event list a `@Sendable` loader can read.
private final class EventBox: @unchecked Sendable {
    var events: [AIEvent]
    init(_ events: [AIEvent]) { self.events = events }
}
