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
        let rateLimited = UnavailableReason.rateLimited(retryAfter: nil)
        let summary = SystemHealthSummary.compute(from: [
            snapshot(.deepseek, .unavailable(rateLimited)),
            snapshot(.kiro, .unavailable(.offline)),
            snapshot(.claude, .healthy, stale: .timedOut),
            snapshot(.gemini, .healthy),
            snapshot(.openrouter, .unavailable(.notConfigured)),  // Skipped, never a failure.
        ])
        #expect(summary.failedProviders.map(\.name) == [VendorIdentifier.deepseek.displayName, VendorIdentifier.kiro.displayName])
        #expect(summary.staleProviders.map(\.name) == [VendorIdentifier.claude.displayName])

        // Each line carries its own provider's reason, not a shared placeholder.
        let detail = try #require(SystemHealthPresentation.problemsDetail(for: summary))
        #expect(detail.contains("• \(VendorIdentifier.deepseek.displayName): \(rateLimited.headline)"))
        #expect(detail.contains("• \(VendorIdentifier.kiro.displayName): \(UnavailableReason.offline.headline)"))
        #expect(detail.contains("• \(VendorIdentifier.claude.displayName): \(UnavailableReason.timedOut.headline)"))
        #expect(rateLimited.headline != UnavailableReason.offline.headline)
        #expect(detail.contains("Not readable"))
        #expect(detail.contains("Stale"))
        #expect(!detail.contains(VendorIdentifier.openrouter.displayName))
        #expect(!detail.contains(VendorIdentifier.gemini.displayName))

        let spoken = try #require(SystemHealthPresentation.problemsSpoken(for: summary))
        #expect(spoken.hasPrefix("Not readable: \(VendorIdentifier.deepseek.displayName), \(rateLimited.headline)"))
        #expect(spoken.contains("Stale: \(VendorIdentifier.claude.displayName), \(UnavailableReason.timedOut.headline)"))
        // The counts the footer prints are the lengths of the lists it names.
        #expect(SystemHealthPresentation.checkProblems(for: summary) == "2 not readable · 1 stale")
    }

    @Test("two accounts of one vendor are told apart by name")
    func accountsAreNamed() throws {
        func gemini(_ id: String, _ name: String) -> QuotaSnapshot {
            var snapshot = self.snapshot(.gemini, .unavailable(.offline))
            snapshot.antigravityAccount = AntigravityAccount(
                id: id, badge: "AGY", sourceLabel: "AGY", fallbackName: name)
            return snapshot
        }
        let summary = SystemHealthSummary.compute(from: [gemini("a", "Work"), gemini("b", "Home")])
        #expect(summary.failedProviders.map(\.name).sorted()
                == ["\(VendorIdentifier.gemini.displayName) · Home", "\(VendorIdentifier.gemini.displayName) · Work"])
        // A name that is already the title is not repeated.
        #expect(SystemHealthSummary.compute(from: [gemini("c", VendorIdentifier.gemini.displayName)])
            .failedProviders.map(\.name) == [VendorIdentifier.gemini.displayName])
    }

    @Test("a check that read everything has no problems to name")
    func noProblems() {
        let summary = SystemHealthSummary.compute(from: [snapshot(.claude, .healthy)])
        #expect(SystemHealthPresentation.problemsDetail(for: summary) == nil)
        #expect(SystemHealthPresentation.problemsSpoken(for: summary) == nil)
    }

    // MARK: - Events seen

    private func event(_ id: String, minute: Int, at observed: Date? = nil) -> AIEvent {
        let occurred = now.addingTimeInterval(Double(minute) * 60)
        return AIEvent(id: id, kind: .usageRestored, vendorId: .claude, title: "Event \(id)", detail: nil,
                       occurredAt: occurred, observedAt: observed ?? occurred, source: .quotaPoll, url: nil)
    }

    private func suite() throws -> (UserDefaults, String) {
        let name = "frugalbar-test-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    private func store(_ defaults: UserDefaults, events: @escaping @Sendable () -> [AIEvent]) -> QuotaStore {
        QuotaStore(manager: QuotaManager(providerFactory: { [] }),
                   eventsLoader: { _, _, _, _, _ in events() }, preferences: defaults)
    }

    @Test("opening the list clears the count, later events are new, and the marks survive a restart")
    func unseenEvents() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let box = EventBox([event("a", minute: 1), event("b", minute: 2)])

        let first = store(defaults) { box.events }
        await first.reloadRecentEvents(now: now)
        #expect(first.unseenEventCount == 2)

        first.markEventsSeen()
        #expect(first.unseenEventCount == 0)
        #expect(Set(first.seenEventIDs) == ["a", "b"])

        // An event recorded after the mark is new again, and only it.
        box.events = [event("c", minute: 5), event("a", minute: 1), event("b", minute: 2)]
        await first.reloadRecentEvents(now: now)
        #expect(first.unseenEventCount == 1)

        // A new process reads the same marks from the preference suite.
        let second = store(defaults) { box.events }
        await second.reloadRecentEvents(now: now)
        #expect(second.unseenEventCount == 1)
        second.markEventsSeen()
        #expect(second.unseenEventCount == 0)
        #expect(Set(store(defaults) { [] }.seenEventIDs) == ["a", "b", "c"])
    }

    @Test("a new event with an equal or earlier time than one already seen is still new")
    func equalAndEarlierTimesStayNew() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let box = EventBox([event("a", minute: 5)])
        let store = store(defaults) { box.events }
        await store.reloadRecentEvents(now: now)
        store.markEventsSeen()

        // The history keeps whole seconds, an external poll stamps the time it started
        // fetching, and a clock can move: all give a later event an equal or earlier time.
        let same = event("same-second", minute: 5)
        let earlier = event("slow-poll", minute: 3)
        box.events = [same, earlier, event("a", minute: 5)]
        await store.reloadRecentEvents(now: now)
        #expect(Set(store.unseenEvents.map(\.id)) == ["same-second", "slow-poll"])
    }

    @Test("only events the Events tab would show by default are counted")
    func windowMatchesTheList() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let eightDays = -8 * 24 * 60
        let box = EventBox([event("old", minute: eightDays), event("recent", minute: -60)])
        let store = store(defaults) { box.events }
        await store.reloadRecentEvents(now: now)
        #expect(store.unseenEvents.map(\.id) == ["recent"])
        store.markEventsSeen()
        #expect(store.seenEventIDs == ["recent"])
    }

    @Test("the read is bounded by the counting window, so a busy week is counted whole")
    func readIsTimeBounded() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let seen = ArgumentBox()
        let week = (0..<500).map { event("busy\($0)", minute: -($0 % 9_000)) }
        let store = QuotaStore(
            manager: QuotaManager(providerFactory: { [] }),
            eventsLoader: { _, _, _, since, limit in
                seen.record(since: since, limit: limit)
                return week
            }, preferences: defaults)
        await store.reloadRecentEvents(now: now)
        // The loader is asked for exactly the last 7 days, with room for far more than
        // the 200 the badge used to read, and every returned event is counted.
        #expect(seen.since == now.addingTimeInterval(-QuotaStore.unseenEventWindow))
        #expect((seen.limit ?? 0) > 500)
        #expect(store.unseenEventCount == 500)
        store.markEventsSeen()
        #expect(store.unseenEventCount == 0)
    }

    @Test("nothing counted means nothing to mark, and the stored ids stay bounded")
    func markNeverGuesses() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let box = EventBox([])
        let store = store(defaults) { box.events }
        await store.reloadRecentEvents(now: now)
        store.markEventsSeen()
        #expect(store.seenEventIDs.isEmpty)
        #expect(defaults.object(forKey: QuotaStore.seenEventIDsKey) == nil)

        box.events = (0..<(QuotaStore.seenEventIDsLimit + 50)).map { event("e\($0)", minute: -($0 % 600)) }
        await store.reloadRecentEvents(now: now)
        store.markEventsSeen()
        #expect(store.seenEventIDs.count == QuotaStore.seenEventIDsLimit)
        #expect(store.seenEventIDs.last == "e\(QuotaStore.seenEventIDsLimit + 49)")
    }
}

/// Records what a `@Sendable` events loader was asked for.
private final class ArgumentBox: @unchecked Sendable {
    private(set) var since: Date?
    private(set) var limit: Int?
    func record(since: Date?, limit: Int?) { self.since = since; self.limit = limit }
}

/// A mutable event list a `@Sendable` loader can read.
private final class EventBox: @unchecked Sendable {
    var events: [AIEvent]
    init(_ events: [AIEvent]) { self.events = events }
}
