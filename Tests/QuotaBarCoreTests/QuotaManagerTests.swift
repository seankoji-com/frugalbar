import Testing
import Foundation
@testable import QuotaBarCore

// MARK: - Test doubles

/// Counts invocations without touching a wall clock — safe for asserting
/// "fetched exactly once" style expectations.
private final class InvocationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _value += 1
        return _value
    }
}

/// Only cache-policy time advances; provider deadlines still use real time.
private final class CacheTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = Date(timeIntervalSince1970: 1_800_000_000)

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return instant
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        instant = instant.addingTimeInterval(seconds)
    }
}

/// A `QuotaProvider` whose entire behaviour is dictated by the test: succeed
/// with a given urgency, throw a given error, or hang for a given duration
/// (to be cut off by `QuotaManager`'s per-provider deadline).
private struct StubProvider: QuotaProvider {
    enum Behavior: Sendable {
        case succeed(Urgency)
        case throwError(ProviderError)
        case hang(seconds: TimeInterval)
    }

    let vendorId: VendorIdentifier
    let displayName: String = "Stub"
    let category: MetricCategory = .aiSubscriptions
    var counter: InvocationCounter?
    let behavior: Behavior

    func fetchSnapshot() async throws -> QuotaSnapshot {
        counter?.increment()
        switch behavior {
        case .succeed(let urgency):
            return QuotaSnapshot(
                id: vendorId.rawValue, vendorId: vendorId, displayName: displayName,
                category: category,
                metric: .percentage(usedFraction: 0.1, displayDetails: nil),
                status: .measured(urgency),
                resetsAt: nil, lastUpdated: Date(), auxiliaryInfo: nil
            )
        case .throwError(let error):
            throw error
        case .hang(let seconds):
            try await Task.sleep(for: .seconds(seconds))
            return QuotaSnapshot(
                id: vendorId.rawValue, vendorId: vendorId, displayName: displayName,
                category: category,
                metric: .percentage(usedFraction: 0, displayDetails: nil),
                status: .measured(.none),
                resetsAt: nil, lastUpdated: Date(), auxiliaryInfo: nil
            )
        }
    }
}

/// Holds the first provider call until the test has queued a manual refresh.
/// Later calls return immediately, including an unwanted follow-up in a mutant.
private actor AutomaticFetchGate {
    private var started = false
    private var entered: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    func run() async {
        guard !started else { return }
        started = true
        entered?.resume()
        entered = nil
        await withCheckedContinuation { release = $0 }
    }

    func waitForEntry() async {
        guard !started else { return }
        await withCheckedContinuation { entered = $0 }
    }

    func resume() {
        release?.resume()
        release = nil
    }
}

// MARK: - Suite

struct QuotaManagerTests {
    @Test("hiding the current Codex source switches inside the poll floor and hiding all clears the row")
    func codexSwitchInsideFloor() async throws {
        struct SourceProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .openai
            let displayName = "Codex"
            let category: MetricCategory = .aiSubscriptions
            let phase: InvocationCounter
            func fetchSnapshot() async throws -> QuotaSnapshot {
                if phase.value == 2 { return unavailable(CodexSource.allHidden) }
                var snap = try await StubProvider(vendorId: .openai, behavior: .succeed(.none)).fetchSnapshot()
                snap.codexSourceID = phase.value == 0 ? "a" : "b"
                return snap
            }
        }
        let phase = InvocationCounter()
        let manager = QuotaManager(providerFactory: { [SourceProvider(phase: phase)] },
            excludedAccounts: { phase.value > 2 ? [] : Set(["a", "b"].prefix(phase.value)) })
        #expect(await manager.forceRefresh().values.first?.codexSourceID == "a")
        phase.increment()
        #expect(await manager.cachedSnapshots().isEmpty)
        #expect(await manager.forceRefresh().values.first?.codexSourceID == "b")
        phase.increment()
        #expect(await manager.forceRefresh().isEmpty)
        phase.increment()
        #expect(await manager.sortedSnapshots().isEmpty)
    }


    @Test("the provider deadline preserves a measured snapshot while optional work hangs")
    func providerDeadlineKeepsPublishedReading() async throws {
        struct EnrichingProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .commandcode
            let displayName = "Command Code"
            let category: MetricCategory = .aiSubscriptions

            func fetchSnapshot() async throws -> QuotaSnapshot {
                let snapshot = QuotaSnapshot(
                    id: vendorId.rawValue, vendorId: vendorId, displayName: displayName,
                    category: category, metric: .percentage(usedFraction: 0.4, displayDetails: nil),
                    status: .healthy, resetsAt: nil, lastUpdated: Date(timeIntervalSince1970: 1_800_000_000),
                    auxiliaryInfo: nil)
                QuotaFetchContext.retainOnTimeout?(snapshot)
                try await Task.sleep(for: .seconds(30))
                return snapshot
            }
        }

        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120,
                perProviderTimeout: 1, minPollInterval: 0),
            providerFactory: { [EnrichingProvider()] })
        let reading = try #require(await manager.forceRefresh()["commandcode"])
        #expect(reading.status.confidence == .measured)
        #expect(reading.consumptionFraction == 0.4)
        #expect(reading.staleReading == nil)
    }

    @Test("a throwing provider does not prevent its peers from returning")
    func throwingProviderDoesNotBlockPeers() async {
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                [
                    StubProvider(vendorId: .claude, behavior: .throwError(.badResponse)),
                    StubProvider(vendorId: .gemini, behavior: .succeed(.none)),
                ]
            }
        )
        let results = await manager.forceRefresh()
        #expect(results[VendorIdentifier.claude.rawValue]?.status == .unavailable(.badResponse))
        #expect(results[VendorIdentifier.gemini.rawValue]?.status == .measured(.none))
    }

    @Test("a hanging provider is cut off by the per-provider deadline")
    func hangingProviderTimesOut() async {
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120, perProviderTimeout: 0.3, minPollInterval: 0),
            providerFactory: {
                [StubProvider(vendorId: .claude, behavior: .hang(seconds: 5))]
            }
        )
        let results = await manager.forceRefresh()
        #expect(results[VendorIdentifier.claude.rawValue]?.status == .unavailable(.timedOut))
    }

    @Test("a fresh cache short-circuits: two refresh() calls invoke the factory's providers once")
    func freshCacheShortCircuitsSecondRefresh() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .succeed(.none))]
            }
        )
        _ = await manager.refresh()
        _ = await manager.refresh()
        let count = counter.value
        #expect(count == 1)
    }

    @Test("forceRefresh() bypasses the cache and fetches again")
    func forceRefreshBypassesCache() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .succeed(.none))]
            }
        )
        _ = await manager.refresh()
        _ = await manager.forceRefresh()
        let count = counter.value
        #expect(count == 2)
    }

    @Test("concurrent refresh() calls collapse into a single fetch")
    func concurrentRefreshesCollapseIntoOneFetch() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                // A short hang widens the window so all three refresh() calls
                // are guaranteed to observe the in-flight fetch and join it,
                // rather than possibly racing a fast completion.
                [StubProvider(vendorId: .claude, counter: counter, behavior: .hang(seconds: 0.2))]
            }
        )
        async let a = manager.refresh()
        async let b = manager.refresh()
        async let c = manager.refresh()
        _ = await (a, b, c)
        let count = counter.value
        #expect(count == 1)
    }

    @Test("concurrent forced refreshes share a fetch before the cache floor is written")
    func concurrentForcedRefreshesCollapseIntoOneFetch() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                perProviderTimeout: 2, minPollInterval: 30),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .hang(seconds: 0.2))]
            })
        async let a = manager.forceRefresh()
        async let b = manager.forceRefresh()
        async let c = manager.forceRefresh()
        let results = await (a, b, c)
        #expect(counter.value == 1)
        #expect(results.0["claude"]?.status == .measured(.none))
        #expect(results.1["claude"]?.status == .measured(.none))
        #expect(results.2["claude"]?.status == .measured(.none))
        _ = await manager.forceRefresh()
        #expect(counter.value == 1)
    }

    @Test("a forced refresh joins a successful automatic fetch and arms the user floor")
    func forcedRefreshJoinsSuccessfulAutomaticFetch() async throws {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                perProviderTimeout: 2, minPollInterval: 30),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .hang(seconds: 0.2))]
            })
        let automatic = Task { await manager.refresh() }
        for _ in 0..<10_000 {
            if counter.value > 0 { break }
            await Task.yield()
        }
        try #require(counter.value == 1)
        let manual = await manager.forceRefresh()
        let original = await automatic.value
        #expect(counter.value == 1)
        #expect(manual["claude"]?.lastUpdated == original["claude"]?.lastUpdated)
        _ = await manager.forceRefresh()
        #expect(counter.value == 1)
    }

    @Test("a queued manual refresh excludes successful automatic reads even with no poll floor")
    func queuedManualRefreshExcludesSuccessfulReadWithoutFloor() async throws {
        struct GatedProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .claude
            let displayName = "Claude"
            let category: MetricCategory = .aiSubscriptions
            let calls: InvocationCounter
            let userCalls: InvocationCounter
            let gate: AutomaticFetchGate

            func fetchSnapshot() async throws -> QuotaSnapshot {
                calls.increment()
                if QuotaFetchContext.isUserInitiated { userCalls.increment() }
                await gate.run()
                return try await StubProvider(vendorId: .claude, behavior: .succeed(.none)).fetchSnapshot()
            }
        }
        let calls = InvocationCounter()
        let userCalls = InvocationCounter()
        let gate = AutomaticFetchGate()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                perProviderTimeout: 5, minPollInterval: 0),
            providerFactory: { [GatedProvider(calls: calls, userCalls: userCalls, gate: gate)] })
        let automatic = Task { await manager.refresh() }
        await gate.waitForEntry()
        // Register the same intent as a click in QuotaStore while its automatic
        // refresh is pending. The gate, rather than a sleep, orders the click.
        let queued = await manager.queueUserRefreshIfActive()
        await gate.resume()
        let result = await automatic.value
        #expect(queued)
        #expect(result["claude"]?.status == .measured(.none))
        #expect(calls.value == 1)
        #expect(userCalls.value == 0)

        // Zero floor really permits another explicit fetch. Only the exclusion
        // above can prevent the queued follow-up from repeating the first read.
        _ = await manager.forceRefresh()
        #expect(calls.value == 2)
        #expect(userCalls.value == 1)
    }

    @Test("a queued manual refresh re-asks a vendor skipped under Retry-After with user intent")
    func forcedRefreshJoinsAutomaticFetch() async throws {
        struct IntentProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .claude
            let displayName = "Claude"
            let category: MetricCategory = .aiSubscriptions
            let calls: InvocationCounter
            let userCalls: InvocationCounter
            func fetchSnapshot() async throws -> QuotaSnapshot {
                let call = calls.increment()
                if QuotaFetchContext.isUserInitiated { userCalls.increment() }
                if call == 1 { throw ProviderError(.rateLimited(retryAfter: Date().addingTimeInterval(600))) }
                return try await StubProvider(vendorId: .claude, behavior: .succeed(.none)).fetchSnapshot()
            }
        }
        let calls = InvocationCounter()
        let userCalls = InvocationCounter()
        let blockers = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                [IntentProvider(calls: calls, userCalls: userCalls),
                 StubProvider(vendorId: .openrouter, counter: blockers, behavior: .hang(seconds: 0.2))]
            })
        _ = await manager.refresh() // Seed Claude's vendorRetryAfter without arming the user clock.
        #expect(calls.value == 1)
        let automatic = Task { await manager.refresh() }
        for _ in 0..<10_000 {
            if blockers.value == 2 { break }
            await Task.yield()
        }
        try #require(blockers.value == 2)
        let manual = await manager.forceRefresh()
        _ = await automatic.value
        #expect(calls.value == 2)
        #expect(userCalls.value == 1)
        #expect(blockers.value == 2) // Successful in-flight providers are not re-fetched.
        #expect(manual["claude"]?.status == .measured(.none))
    }

    @Test("isCacheFresh starts stale before any fetch")
    func cacheStartsStale() async {
        let manager = QuotaManager(
            cachePolicy: .default,
            providerFactory: { [] }
        )
        let fresh = await manager.isCacheFresh()
        #expect(fresh == false)
    }

    @Test("sortedSnapshots returns entries in canonical provider order")
    func sortedSnapshotsCanonicalOrder() async {
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                [
                    StubProvider(vendorId: .githubGraphql, behavior: .succeed(.none)),
                    StubProvider(vendorId: .claude, behavior: .succeed(.none)),
                    StubProvider(vendorId: .openrouter, behavior: .succeed(.none)),
                ]
            }
        )
        _ = await manager.forceRefresh()
        let sorted = await manager.sortedSnapshots()
        #expect(sorted.map(\.vendorId) == [.claude, .openrouter, .githubGraphql])
    }

    @Test("worstUrgency reflects the highest urgency among cached snapshots")
    func worstUrgencyReflectsCache() async {
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 30, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                [
                    StubProvider(vendorId: .claude, behavior: .succeed(.warning)),
                    StubProvider(vendorId: .gemini, behavior: .succeed(.critical)),
                ]
            }
        )
        _ = await manager.forceRefresh()
        let worst = await manager.worstUrgency()
        #expect(worst == .critical)
    }

    @Test("a second ⟳ inside the poll floor is served from cache, not re-hit")
    func minPollIntervalThrottlesForceRefresh() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(
                cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2,
                minPollInterval: 3600
            ),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .succeed(.none))]
            }
        )
        let first = await manager.forceRefresh()
        #expect(first[VendorIdentifier.claude.rawValue]?.status == .measured(.none))
        #expect(counter.value == 1)

        // cacheTTL is 0, so a forced refresh would normally re-fetch — but the
        // user already forced one well inside the one-hour floor, so mashing
        // the button re-serves the cache rather than hammering the vendor.
        let second = await manager.forceRefresh()
        #expect(second[VendorIdentifier.claude.rawValue]?.status == .measured(.none))
        #expect(counter.value == 1)
    }

    /// The reported bug. Opening the popover runs a load; the user then presses
    /// ⟳. That click used to be measured against the *automatic* fetch the
    /// popover had just made, so it sat inside the floor and issued no request
    /// at all: the icon spun, the rows redrew byte-identical, and the button
    /// looked dead. A poll the user did not ask for must not swallow the click
    /// they did — while a second ⟳ of their own still must.
    @Test("an automatic poll does not throttle the user's own refresh, but two ⟳ in a row do")
    func automaticPollDoesNotThrottleAForcedRefresh() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(
                cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2,
                minPollInterval: 3600
            ),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .succeed(.none))]
            }
        )
        _ = await manager.refresh()
        #expect(counter.value == 1)

        // The user asks. Whatever an automatic poll did a moment ago, this is a
        // fresh request.
        _ = await manager.forceRefresh()
        #expect(counter.value == 2)

        // The user asks again immediately: this is the mashing the floor is for.
        _ = await manager.forceRefresh()
        #expect(counter.value == 2)
    }

    @Test("minPollInterval does not throttle notConfigured/credentialRejected — a just-fixed key must retry immediately")
    func minPollIntervalIgnoresCredentialRecoverableFailures() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(
                cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2,
                minPollInterval: 3600
            ),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .throwError(.notConfigured))]
            }
        )
        let first = await manager.forceRefresh()
        #expect(first[VendorIdentifier.claude.rawValue]?.status == .unavailable(.notConfigured))
        #expect(counter.value == 1)

        // notConfigured/credentialRejected are the two reasons a Settings
        // change can fix instantly, so they never sit under the floor — a
        // just-saved API key must be retried on the very next forceRefresh.
        let second = await manager.forceRefresh()
        #expect(second[VendorIdentifier.claude.rawValue]?.status == .unavailable(.notConfigured))
        #expect(counter.value == 2)
    }

    @Test("minPollInterval throttles a vendor-side failure (rateLimited) exactly like a measured reading")
    func minPollIntervalThrottlesRateLimitedFailure() async {
        let counter = InvocationCounter()
        let noRetryAfter: Date? = nil
        let expectedStatus = ProviderStatus.unavailable(.rateLimited(retryAfter: noRetryAfter))
        let manager = QuotaManager(
            cachePolicy: CachePolicy(
                cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2,
                minPollInterval: 3600
            ),
            providerFactory: {
                [StubProvider(vendorId: .claude, counter: counter, behavior: .throwError(ProviderError(.rateLimited(retryAfter: noRetryAfter))))]
            }
        )
        let first = await manager.forceRefresh()
        #expect(first[VendorIdentifier.claude.rawValue]?.status == expectedStatus)
        #expect(counter.value == 1)

        // rateLimited is the vendor's own signal to back off — mashing
        // refresh must not re-hit it every cycle just because the last
        // result wasn't a successful measurement. This is the exact
        // "hammering a paid provider" scenario minPollInterval exists to
        // stop, and the one case where the vendor itself asked to be left
        // alone.
        let second = await manager.forceRefresh()
        #expect(second[VendorIdentifier.claude.rawValue]?.status == expectedStatus)
        #expect(counter.value == 1)
    }

    /// A 429 that carries `Retry-After` is an instruction, and the poll loop is
    /// the thing it is addressed to. Anthropic answers the usage endpoint with
    /// `Retry-After: 2377`, so a 2-minute automatic poll spends the next 40
    /// minutes re-asking a vendor that already said no — on a budget the
    /// account shares with Claude Code itself. The user's ⟳ is exempt: a
    /// person asking is not the poll loop.
    @Test("a vendor's Retry-After gates the automatic poll, not the user's ⟳")
    func vendorRetryAfterGatesAutomaticPollOnly() async {
        let counter = InvocationCounter()
        let retryAt = Date().addingTimeInterval(600)
        let manager = QuotaManager(
            cachePolicy: CachePolicy(
                cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2,
                minPollInterval: 0
            ),
            providerFactory: {
                [StubProvider(
                    vendorId: .claude, counter: counter,
                    behavior: .throwError(ProviderError(.rateLimited(retryAfter: retryAt))))]
            }
        )
        _ = await manager.forceRefresh()
        #expect(counter.value == 1)

        // minPollInterval is 0 here on purpose: the vendor's own window is what
        // holds the poll back, not the floor.
        _ = await manager.refresh()
        #expect(counter.value == 1)

        // The user asks anyway, and is answered by the vendor rather than by
        // the cache — the dead ⟳ of #90 stays dead-free.
        _ = await manager.forceRefresh()
        #expect(counter.value == 2)
    }

    /// The gate is the vendor's window, not a permanent mute: once the instant
    /// it named has passed, automatic polling resumes.
    @Test("an elapsed Retry-After does not hold the automatic poll back")
    func elapsedVendorRetryAfterDoesNotThrottle() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(
                cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2,
                minPollInterval: 0
            ),
            providerFactory: {
                [StubProvider(
                    vendorId: .claude, counter: counter,
                    behavior: .throwError(ProviderError(
                        .rateLimited(retryAfter: Date().addingTimeInterval(-1)))))]
            }
        )
        _ = await manager.refresh()
        #expect(counter.value == 1)
        _ = await manager.refresh()
        #expect(counter.value == 2)
    }

    @Test("minPollInterval re-arms during an outage instead of re-hitting a failing vendor every cycle")
    func minPollIntervalReArmsDuringOutage() async {
        // Two independent counters: `factoryCallCount` only decides which
        // behavior providerFactory hands back next; `fetchCounter` is what
        // StubProvider bumps inside fetchSnapshot() and is the one that
        // actually proves whether the vendor was hit over the network.
        let factoryCallCount = InvocationCounter()
        let fetchCounter = InvocationCounter()
        let clock = CacheTestClock()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(
                cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2,
                minPollInterval: 0.05
            ),
            providerFactory: {
                let call = factoryCallCount.increment()
                if call == 1 {
                    return [StubProvider(vendorId: .claude, counter: fetchCounter, behavior: .succeed(.warning))]
                } else {
                    return [StubProvider(vendorId: .claude, counter: fetchCounter, behavior: .throwError(.badResponse))]
                }
            },
            clock: { clock.now() }
        )
        let first = await manager.forceRefresh()
        #expect(first[VendorIdentifier.claude.rawValue]?.status == .measured(.warning))
        #expect(fetchCounter.value == 1)

        // Advance past both floors without sleeping, then hold policy time
        // constant regardless of how long actor scheduling takes.
        clock.advance(by: 0.1)

        let second = await manager.forceRefresh()
        #expect(second[VendorIdentifier.claude.rawValue]?.status == .measured(.warning)) // stale reading preserved
        #expect(fetchCounter.value == 2)

        #expect(second[VendorIdentifier.claude.rawValue]?.metric == first[VendorIdentifier.claude.rawValue]?.metric)
        #expect(second[VendorIdentifier.claude.rawValue]?.lastUpdated == first[VendorIdentifier.claude.rawValue]?.lastUpdated)
        #expect(second[VendorIdentifier.claude.rawValue]?.staleReading == StaleReading(reason: .badResponse, at: clock.now()))

        // A failed user attempt must re-arm the user clock. Removing only
        // that write must cause a third request here.
        let third = await manager.forceRefresh()
        #expect(third[VendorIdentifier.claude.rawValue]?.status == .measured(.warning))
        #expect(fetchCounter.value == 2)

        // Independently check the automatic clock: the user floor cannot
        // mask a missing fetchedAt write on the failed attempt.
        let fourth = await manager.refresh()
        #expect(fourth[VendorIdentifier.claude.rawValue]?.metric == first[VendorIdentifier.claude.rawValue]?.metric)
        #expect(fourth[VendorIdentifier.claude.rawValue]?.staleReading == second[VendorIdentifier.claude.rawValue]?.staleReading)
        #expect(fetchCounter.value == 2)

        // The re-armed floor must expire again, rather than holding the
        // vendor indefinitely during an outage.
        clock.advance(by: 0.1)
        _ = await manager.refresh()
        #expect(fetchCounter.value == 3)
        _ = await manager.refresh()
        #expect(fetchCounter.value == 3)
    }

    @Test("transient provider error preserves existing measured cache entry")
    func transientErrorPreservesMeasuredCache() async {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                let call = counter.increment()
                if call == 1 {
                    return [StubProvider(vendorId: .claude, behavior: .succeed(.warning))]
                } else {
                    return [StubProvider(vendorId: .claude, behavior: .throwError(.badResponse))]
                }
            }
        )
        let first = await manager.forceRefresh()
        #expect(first[VendorIdentifier.claude.rawValue]?.status == .measured(.warning))

        let second = await manager.forceRefresh()
        #expect(second[VendorIdentifier.claude.rawValue]?.status == .measured(.warning))
    }

    /// Regression: retention replaced the whole cached snapshot, `status` and
    /// `lastUpdated` included, so a failed poll left no trace anywhere. The row
    /// drew hour-old figures as the provider's state now, the footer's "oldest
    /// reading" froze for the length of the outage (the reported "stuck on
    /// 57m"), and nothing could tell that the poll had failed at all.
    /// Proven red by dropping the `retained.staleReading = ...` assignment.
    @Test("a failed poll keeps the figures, marks them stale, and the next success clears the mark")
    func failedPollMarksTheReadingStale() async throws {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                switch counter.increment() {
                case 1:  return [StubProvider(vendorId: .claude, behavior: .succeed(.warning))]
                case 2:  return [StubProvider(vendorId: .claude, behavior: .throwError(ProviderError(.offline)))]
                default: return [StubProvider(vendorId: .claude, behavior: .succeed(.none))]
                }
            }
        )

        let first = await manager.forceRefresh()
        let measured = try #require(first[VendorIdentifier.claude.rawValue])
        let figuresAt = measured.lastUpdated
        #expect(measured.staleReading == nil)
        #expect(measured.consumptionFraction != nil)

        let second = await manager.forceRefresh()
        let stale = try #require(second[VendorIdentifier.claude.rawValue])
        // The last known figures survive, status included — an unreadable
        // provider must never take over the icon from a real reading...
        #expect(stale.status == .measured(.warning))
        #expect(stale.consumptionFraction == measured.consumptionFraction)
        #expect(stale.lastUpdated == figuresAt)
        // ...but the failure is carried with them, so no surface can present
        // them as this poll's reading.
        let failure = try #require(stale.staleReading)
        #expect(failure.reason == .offline)
        #expect(failure.at >= figuresAt)

        // One stale provider, no unreadable ones, and the quota pressure it
        // last reported still drives the icon.
        let during = SystemHealthSummary.compute(from: Array(second.values))
        #expect(during.staleCount == 1)
        #expect(during.unavailableCount == 0)
        #expect(during.worstUrgency == .warning)
        // The retained reading keeps its original age, so the age is
        // a fact about a provider rather than about the app.
        #expect(during.oldestReading == figuresAt)

        let third = await manager.forceRefresh()
        let recovered = try #require(third[VendorIdentifier.claude.rawValue])
        #expect(recovered.staleReading == nil)
        #expect(recovered.status == .measured(.none))
        #expect(SystemHealthSummary.compute(from: Array(third.values)).staleCount == 0)
    }

    @Test("quota retention replaces monthly credit with its independent read outcome")
    func monthlyCreditFreshnessIsIndependentOfQuotaFailure() async throws {
        struct SnapshotProvider: QuotaProvider {
            let snapshot: QuotaSnapshot
            var vendorId: VendorIdentifier { .claude }
            var displayName: String { "Claude" }
            var category: MetricCategory { .aiSubscriptions }
            func fetchSnapshot() async throws -> QuotaSnapshot { snapshot }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"25.00"}"#.utf8), now: now))
        let updated = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"50.00"}"#.utf8), now: now.addingTimeInterval(400)))
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                                     perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                let pass = counter.increment()
                var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
                    category: .aiSubscriptions, metric: .percentage(usedFraction: 0.5, displayDetails: nil),
                    status: pass == 1 ? .measured(.warning) : .unavailable(.offline),
                    resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
                snapshot.monthlyAPICredit = pass == 1 ? grant : (pass == 2 ? updated : nil)
                return [SnapshotProvider(snapshot: snapshot)]
            })
        let first = await manager.forceRefresh()
        #expect(first["claude"]?.monthlyAPICredit == grant)
        let second = await manager.forceRefresh()
        #expect(second["claude"]?.staleReading?.reason == .offline)
        #expect(second["claude"]?.consumptionFraction == 0.5)
        #expect(second["claude"]?.monthlyAPICredit == updated)
        #expect(second["claude"]?.monthlyAPICredit?.detail() == nil)
        let third = await manager.forceRefresh()
        #expect(third["claude"]?.staleReading?.reason == .offline)
        #expect(third["claude"]?.monthlyAPICredit == nil)
    }

    @Test("cycle attachment and removal preserve monthly entitlements")
    func monthlyCreditSurvivesCycleRebuilds() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"25.00"}"#.utf8), now: now))
        var snapshot = QuotaSnapshot(id: "claude", vendorId: .claude, displayName: "Claude",
            category: .aiSubscriptions, metric: .percentage(usedFraction: 0.5, displayDetails: nil),
            status: .measured(.warning), resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
        snapshot.monthlyAPICredit = grant
        let attached = QuotaManager.attachingCycleRow(to: snapshot,
            cycle: SubscriptionCycle(anchorDate: now), now: now)
        #expect(attached.resetsAt != nil)
        #expect(attached.monthlyAPICredit == grant)
        let removed = QuotaManager.removingStaleCycleRow(from: attached)
        #expect(removed.resetsAt == nil)
        #expect(removed.monthlyAPICredit == grant)
    }

    @Test("disconnect clears a fresh cached monthly credit without polling quota")
    func disconnectClearsCachedMonthlyCredit() async throws {
        struct CreditProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .claude
            let displayName = "Claude"
            let category: MetricCategory = .aiSubscriptions
            let grant: ClaudeMonthlyCredit
            let calls: InvocationCounter
            func fetchSnapshot() async throws -> QuotaSnapshot {
                calls.increment()
                var snapshot = try await StubProvider(vendorId: .claude, behavior: .succeed(.none)).fetchSnapshot()
                snapshot.monthlyAPICredit = grant
                return snapshot
            }
        }
        let grant = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"25.00"}"#.utf8), now: Date(timeIntervalSince1970: 1_800_000_000)))
        let calls = InvocationCounter()
        let manager = QuotaManager(providerFactory: { [CreditProvider(grant: grant, calls: calls)] })
        #expect(await manager.refresh()["claude"]?.monthlyAPICredit == grant)
        await manager.clearMonthlyCredit()
        #expect(await manager.cachedSnapshots()["claude"]?.monthlyAPICredit == nil)
        #expect(await manager.refresh()["claude"]?.monthlyAPICredit == nil)
        #expect(await manager.sortedSnapshots().first?.monthlyAPICredit == nil)
        #expect(calls.value == 1)
    }

    @Test("disconnect rejects pending monthly results and deadline carry-forward")
    func disconnectRejectsPendingMonthlyCredit() async throws {
        actor Connection {
            var generation: String? = "first"
            func value() -> String? { generation }
            func set(_ value: String?) { generation = value }
        }
        struct PendingProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .claude
            let displayName = "Claude"
            let category: MetricCategory = .aiSubscriptions
            let grant: ClaudeMonthlyCredit
            let calls: InvocationCounter
            let gate: AutomaticFetchGate
            let timesOut: Bool
            func fetchSnapshot() async throws -> QuotaSnapshot {
                if calls.increment() > 1 {
                    await gate.run()
                    if timesOut { try await Task.sleep(for: .seconds(60)) }
                }
                var snapshot = try await StubProvider(vendorId: .claude, behavior: .succeed(.none)).fetchSnapshot()
                snapshot.monthlyAPICredit = grant
                return snapshot
            }
        }
        let grant = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"25.00"}"#.utf8), now: Date(timeIntervalSince1970: 1_800_000_000)))
        // Test both a completed provider and the engine's real deadline. Do
        // not clear the cache here: independently test the source-lifetime guard.
        for timesOut in [false, true] {
            let connection = Connection()
            let gate = AutomaticFetchGate()
            let calls = InvocationCounter()
            let manager = QuotaManager(
                cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                    perProviderTimeout: 2, minPollInterval: 0),
                providerFactory: { [PendingProvider(grant: grant, calls: calls, gate: gate, timesOut: timesOut)] },
                monthlyCreditConnection: { await connection.value() })
            #expect(await manager.refresh()["claude"]?.monthlyAPICredit == grant)
            let pending = Task { await manager.refresh() }
            await gate.waitForEntry()
            await connection.set(nil)
            await gate.resume()
            let result = await pending.value
            #expect(result["claude"]?.monthlyAPICredit == nil)
            #expect(await manager.cachedSnapshots()["claude"]?.monthlyAPICredit == nil)
            if timesOut { #expect(result["claude"]?.staleReading?.reason == .timedOut) }
        }
        // Independently exercise a generation change and explicit local
        // invalidation, so neither guard can mask the other's regression.
        for reconnect in [false, true] {
            let connection = Connection()
            let gate = AutomaticFetchGate()
            let calls = InvocationCounter()
            let manager = QuotaManager(
                cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                    perProviderTimeout: 2, minPollInterval: 0),
                providerFactory: { [PendingProvider(grant: grant, calls: calls, gate: gate, timesOut: false)] },
                monthlyCreditConnection: { await connection.value() })
            _ = await manager.refresh()
            let pending = Task { await manager.refresh() }
            await gate.waitForEntry()
            if reconnect { await connection.set("second") }
            else { await manager.clearMonthlyCredit() }
            await gate.resume()
            #expect(await pending.value["claude"]?.monthlyAPICredit == nil)
        }
    }

    @Test("a whole-provider timeout retains the monthly entitlement as stale")
    func monthlyCreditSurvivesProviderDeadline() async throws {
        struct DeadlineProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .claude
            let displayName = "Claude"
            let category: MetricCategory = .aiSubscriptions
            let grant: ClaudeMonthlyCredit
            let calls: InvocationCounter
            func fetchSnapshot() async throws -> QuotaSnapshot {
                if calls.increment() > 1 { try await Task.sleep(for: .seconds(60)) }
                var snapshot = try await StubProvider(vendorId: .claude, behavior: .succeed(.none)).fetchSnapshot()
                snapshot.monthlyAPICredit = grant
                return snapshot
            }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grant = try #require(try ClaudeMonthlyCredit.decode(Data(
            #"{"status":"linked","monthly_credit_usd":"25.00"}"#.utf8), now: now))
        let calls = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: { [DeadlineProvider(grant: grant, calls: calls)] })
        _ = await manager.refresh()
        let failed = await manager.refresh()
        #expect(calls.value == 2)
        #expect(failed["claude"]?.monthlyAPICredit?.amountUSD == 25)
        #expect(failed["claude"]?.monthlyAPICredit?.measuredAt == now)
        #expect(failed["claude"]?.monthlyAPICredit?.refreshFailed == true)
        #expect(failed["claude"]?.staleReading?.reason == .timedOut)
    }

    @Test("a fresh OpenAI monthly credit survives quota failure and a valid empty read clears it")
    func openAIMonthlyCreditFreshnessIsIndependentOfQuotaFailure() async throws {
        struct SnapshotProvider: QuotaProvider {
            let snapshot: QuotaSnapshot
            var vendorId: VendorIdentifier { .openai }
            var displayName: String { "OpenAI" }
            var category: MetricCategory { .aiSubscriptions }
            func fetchSnapshot() async throws -> QuotaSnapshot { snapshot }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = OpenAIMonthlyCredit(grantUSD: 200, remainingUSD: 180,
            periodStart: now, periodEnd: now.addingTimeInterval(30 * 86_400), measuredAt: now)
        let updated = OpenAIMonthlyCredit(grantUSD: 200, remainingUSD: 150,
            periodStart: now, periodEnd: now.addingTimeInterval(30 * 86_400),
            measuredAt: now.addingTimeInterval(400))
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                                     perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                let pass = counter.increment()
                var snapshot = QuotaSnapshot(id: "openai", vendorId: .openai, displayName: "OpenAI",
                    category: .aiSubscriptions,
                    metric: .percentage(usedFraction: 0.5, displayDetails: nil),
                    status: pass == 1 ? .measured(.warning) : .unavailable(.offline),
                    resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
                if pass == 1 {
                    snapshot.openAIMonthlyCredit = first
                    snapshot.openAIMonthlyCreditReadAt = now
                } else if pass == 2 {
                    snapshot.openAIMonthlyCredit = updated
                    snapshot.openAIMonthlyCreditReadAt = now.addingTimeInterval(400)
                } else {
                    // A valid read clears the old amount and keeps the billing outcome.
                    snapshot.openAIMonthlyCredit = nil
                    snapshot.openAIMonthlyCreditStatus = .noCurrentGrant
                    snapshot.openAIMonthlyCreditReadAt = now.addingTimeInterval(800)
                }
                return [SnapshotProvider(snapshot: snapshot)]
            })
        let cached = await manager.forceRefresh()
        #expect(cached["openai"]?.openAIMonthlyCredit == first)
        let second = await manager.forceRefresh()
        #expect(second["openai"]?.staleReading?.reason == .offline)
        #expect(second["openai"]?.openAIMonthlyCredit == updated)
        #expect(second["openai"]?.openAIMonthlyCredit?.refreshFailed == false)
        let third = await manager.forceRefresh()
        #expect(third["openai"]?.staleReading?.reason == .offline)
        #expect(third["openai"]?.openAIMonthlyCredit == nil)
        #expect(third["openai"]?.openAIMonthlyCreditStatus == .noCurrentGrant)
    }

    @Test("a quota failure with no billing read keeps the last OpenAI monthly credit")
    func openAIMonthlyCreditSurvivesUnreadQuotaFailure() async throws {
        struct SnapshotProvider: QuotaProvider {
            let snapshot: QuotaSnapshot
            var vendorId: VendorIdentifier { .openai }
            var displayName: String { "OpenAI" }
            var category: MetricCategory { .aiSubscriptions }
            func fetchSnapshot() async throws -> QuotaSnapshot { snapshot }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let credit = OpenAIMonthlyCredit(grantUSD: 200, remainingUSD: 180,
            periodStart: now, periodEnd: now.addingTimeInterval(30 * 86_400), measuredAt: now)
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                                     perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                let pass = counter.increment()
                var snapshot = QuotaSnapshot(id: "openai", vendorId: .openai, displayName: "OpenAI",
                    category: .aiSubscriptions,
                    metric: .percentage(usedFraction: 0.5, displayDetails: nil),
                    status: pass == 1 ? .measured(.warning) : .unavailable(.offline),
                    resetsAt: nil, lastUpdated: now, auxiliaryInfo: nil)
                if pass == 1 {
                    snapshot.openAIMonthlyCredit = credit
                    snapshot.openAIMonthlyCreditReadAt = now
                }
                // No billing session observation this pass: readAt stays nil.
                return [SnapshotProvider(snapshot: snapshot)]
            })
        _ = await manager.forceRefresh()
        let failed = await manager.forceRefresh()
        #expect(failed["openai"]?.staleReading?.reason == .offline)
        #expect(failed["openai"]?.openAIMonthlyCredit == credit)
    }

    @Test("disconnect clears a cached OpenAI monthly credit without polling quota")
    func disconnectClearsCachedOpenAIMonthlyCredit() async throws {
        struct CreditProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .openai
            let displayName = "OpenAI"
            let category: MetricCategory = .aiSubscriptions
            let credit: OpenAIMonthlyCredit
            let calls: InvocationCounter
            func fetchSnapshot() async throws -> QuotaSnapshot {
                calls.increment()
                var snapshot = try await StubProvider(vendorId: .openai, behavior: .succeed(.none)).fetchSnapshot()
                snapshot.openAIMonthlyCredit = credit
                snapshot.openAIMonthlyCreditReadAt = Date(timeIntervalSince1970: 1_800_000_000)
                return snapshot
            }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let credit = OpenAIMonthlyCredit(grantUSD: 200, remainingUSD: 180,
            periodStart: now, periodEnd: now.addingTimeInterval(30 * 86_400), measuredAt: now)
        let calls = InvocationCounter()
        let manager = QuotaManager(providerFactory: { [CreditProvider(credit: credit, calls: calls)] })
        #expect(await manager.refresh()["openai"]?.openAIMonthlyCredit == credit)
        await manager.clearOpenAIMonthlyCredit()
        #expect(await manager.cachedSnapshots()["openai"]?.openAIMonthlyCredit == nil)
        #expect(await manager.refresh()["openai"]?.openAIMonthlyCredit == nil)
        #expect(await manager.sortedSnapshots().first?.openAIMonthlyCredit == nil)
        #expect(calls.value == 1)
    }

    @Test("disconnect rejects a pending OpenAI monthly credit result")
    func disconnectRejectsPendingOpenAIMonthlyCredit() async throws {
        struct PendingProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .openai
            let displayName = "OpenAI"
            let category: MetricCategory = .aiSubscriptions
            let credit: OpenAIMonthlyCredit
            let calls: InvocationCounter
            let gate: AutomaticFetchGate
            func fetchSnapshot() async throws -> QuotaSnapshot {
                if calls.increment() > 1 { await gate.run() }
                var snapshot = try await StubProvider(vendorId: .openai, behavior: .succeed(.none)).fetchSnapshot()
                snapshot.openAIMonthlyCredit = credit
                snapshot.openAIMonthlyCreditReadAt = Date(timeIntervalSince1970: 1_800_000_000)
                return snapshot
            }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let credit = OpenAIMonthlyCredit(grantUSD: 200, remainingUSD: 180,
            periodStart: now, periodEnd: now.addingTimeInterval(30 * 86_400), measuredAt: now)
        let calls = InvocationCounter()
        let gate = AutomaticFetchGate()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: { [PendingProvider(credit: credit, calls: calls, gate: gate)] })
        #expect(await manager.refresh()["openai"]?.openAIMonthlyCredit == credit)
        let pending = Task { await manager.refresh() }
        await gate.waitForEntry()
        await manager.clearOpenAIMonthlyCredit()
        await gate.resume()
        let result = await pending.value
        #expect(result["openai"]?.openAIMonthlyCredit == nil)
        #expect(await manager.cachedSnapshots()["openai"]?.openAIMonthlyCredit == nil)
        #expect(calls.value == 2)
    }

    @Test("a whole-provider timeout retains the OpenAI monthly credit as stale")
    func openAIMonthlyCreditSurvivesProviderDeadline() async throws {
        struct DeadlineProvider: QuotaProvider {
            let vendorId: VendorIdentifier = .openai
            let displayName = "OpenAI"
            let category: MetricCategory = .aiSubscriptions
            let credit: OpenAIMonthlyCredit
            let calls: InvocationCounter
            func fetchSnapshot() async throws -> QuotaSnapshot {
                if calls.increment() > 1 { try await Task.sleep(for: .seconds(60)) }
                var snapshot = try await StubProvider(vendorId: .openai, behavior: .succeed(.none)).fetchSnapshot()
                snapshot.openAIMonthlyCredit = credit
                snapshot.openAIMonthlyCreditReadAt = Date(timeIntervalSince1970: 1_800_000_000)
                return snapshot
            }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let credit = OpenAIMonthlyCredit(grantUSD: 200, remainingUSD: 180,
            periodStart: now, periodEnd: now.addingTimeInterval(30 * 86_400), measuredAt: now)
        let calls = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120,
                perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: { [DeadlineProvider(credit: credit, calls: calls)] })
        _ = await manager.refresh()
        let failed = await manager.refresh()
        #expect(calls.value == 2)
        #expect(failed["openai"]?.openAIMonthlyCredit?.remainingUSD == 180)
        #expect(failed["openai"]?.openAIMonthlyCredit?.refreshFailed == true)
        #expect(failed["openai"]?.openAIMonthlyCreditReadAt != nil)
        #expect(failed["openai"]?.staleReading?.reason == .timedOut)
    }

    /// Two failures in a row report the newest reason. Retention exists to keep
    /// *figures*, and a placeholder carries none, so freezing the first failure's
    /// reason would leave a provider whose key was rejected reading "Not
    /// configured" for as long as the outage lasted.
    @Test("consecutive failed polls report the newest reason, not the first")
    func consecutiveFailuresReportTheNewestReason() async throws {
        let counter = InvocationCounter()
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120, perProviderTimeout: 2, minPollInterval: 0),
            providerFactory: {
                switch counter.increment() {
                case 1:  return [StubProvider(vendorId: .claude, behavior: .throwError(.notConfigured))]
                default: return [StubProvider(vendorId: .claude, behavior: .throwError(ProviderError(.offline)))]
                }
            }
        )
        _ = await manager.forceRefresh()
        let second = await manager.forceRefresh()
        let snapshot = try #require(second[VendorIdentifier.claude.rawValue])
        #expect(snapshot.status == .unavailable(.offline))
        // Nothing was carried over, so there is no reading to call stale.
        #expect(snapshot.staleReading == nil)
    }
}
