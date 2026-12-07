import Foundation
import Observation
import QuotaBarCore

/// Observable view state for the popover and the menu bar.
///
/// Exists so that neither surface has to rebuild the other. The previous
/// revision rebuilt the popover's `NSHostingController` on every refresh —
/// destroying view state, re-triggering `onAppear`, and so kicking off another
/// refresh in a loop — and had two components racing to own a single
/// `BackgroundScheduler.onRefresh` closure.
@MainActor
@Observable
public final class QuotaStore {

    public private(set) var snapshots: [QuotaSnapshot] = []
    public private(set) var summary: SystemHealthSummary = .compute(from: [])
    public private(set) var isRefreshing = false
    /// True once a poll has completed. Lets the popover tell "still loading"
    /// from "loaded, and every provider is hidden".
    public private(set) var hasLoaded = false
    public let claudeConsole: ClaudeConsoleCreditMonitor?
    /// claude.ai answered that the billing session is signed out. Asked on
    /// every redraw (the session is not observable); tests leave it false so
    /// no real web view is created.
    @ObservationIgnored public let claudeWebStatus: @MainActor () -> ClaudeWebStatus
    /// Asks the claude.ai session to re-check a sign-out on every load and
    /// refresh, independently of the Claude quota poll, which may not reach
    /// it (a locked vault, discovery failing). The session keeps its cadence.
    @ObservationIgnored let claudeWebRecheck: @MainActor () -> Void
    /// Recent-pace forecast per provider instance, from recorded history. Empty
    /// when no `readingsLoader` was given or history is too thin to fit a trend.
    /// Keyed by `snapshot.id`, so two OpenCode Go workspaces get their own
    /// forecast rather than one overwriting the other.
    public private(set) var forecasts: [String: BurnRateForecast] = [:]
    /// The most recent AI-platform events, newest first, for the popover's
    /// events section. Empty when no `eventsLoader` was given.
    public private(set) var recentEvents: [AIEvent] = []
    /// The latest `recentEvents` read failed; `recentEvents` is the last good one.
    public private(set) var recentEventsReadFailed = false
    /// A recent-events read has completed at least once. Before it, the
    /// empty list is "not read yet", never "no events".
    public private(set) var recentEventsLoaded = false
    private(set) var resetNews: ResetNewsState?
    private(set) var strataUsage: StrataUsageReport?
    private(set) var strataUsageReadFailed = false
    private var eventReadSerial = 0
    private var strataUsageReadSerial = 0
    /// The ids of events the owner has opened the list past, oldest first, kept in
    /// the explicit preference suite. An event not in it is "new". Ids, not a time
    /// mark: the history stores whole seconds, an external poll stamps an event
    /// with the time it started fetching, and a clock can move, so a later event
    /// can carry an earlier or equal time and a time mark would call it seen.
    public private(set) var seenEventIDs: [String]
    private let preferences: UserDefaults
    static let seenEventIDsKey = "frugalbar.events.seenIDs"
    /// The oldest ids drop first. A seen event older than the counting window
    /// cannot be counted again, so nothing is lost by forgetting it.
    static let seenEventIDsLimit = 1_000
    /// When `recentEvents` was last read. The counting window is measured from it.
    private var recentEventsReadAt = Date()
    /// Only events inside the History window's default range ("Last 7 days") are
    /// counted, because opening the list is what clears them and it would not
    /// show an older one.
    static let unseenEventWindow: TimeInterval = 7 * 86_400
    /// The latest balance-history read failed; `balanceSeries` is the last good one.
    public private(set) var balanceSeriesReadFailed = false
    /// Recorded balance-over-time points per series id, for the popover's inline
    /// sparklines. Empty when no loader was given or a series has no history.
    /// A short window on purpose: the strip answers "which way is this moving",
    /// not "what did I hold a month ago" — the inspector reads the long window.
    public private(set) var balanceSeries: [String: [BalancePoint]] = [:]
    /// How far back the inline sparklines read.
    public static let balanceLookback: TimeInterval = 7 * 86_400
    /// The inline read's bucket width: hourly keeps a week under ~170 points,
    /// which is more than a 46pt strip can resolve.
    public static let balanceBucketSeconds = 3_600
    /// How many events `recentEvents` holds at most. The popover draws none of
    /// them; the footer counts the unseen ones, so the read is wide enough that
    /// a week of surfaced events fits and an older-looking new one is not cut off.
    public static let recentEventsLimit = 2_000
    public let googleDeveloperGrants: GoogleDeveloperGrantSession?

    /// Called on the main actor whenever `summary` changes.
    ///
    /// A plain callback rather than observation plumbing: there is exactly one
    /// owner (the AppDelegate, which redraws the status item), and it is set
    /// once at construction. This is not the shared-mutable-callback pattern
    /// that previously let the popover clobber the menu bar's refresh handler.
    public var onSummaryChange: (@MainActor (SystemHealthSummary) -> Void)?

    /// Observes each published pass in order, including user refreshes that
    /// join a load already in progress. The observer ignores cached repeats.
    public var onQuotaRefreshCompleted: (@MainActor ([QuotaSnapshot]) async -> Void)?

    private let manager: QuotaManager
    private let historyRecorder: (@Sendable ([QuotaSnapshot]) async -> Void)?
    private let readingsLoader: (@Sendable (_ since: Date) async -> [QuotaHistoryStore.ReadingRecord])?
    private let vendorReadingsLoader: (@Sendable (_ vendor: VendorIdentifier, _ since: Date?) async -> [QuotaHistoryStore.ReadingRecord]?)?
    private let eventsLoader: (@Sendable (_ vendor: VendorIdentifier?, _ instanceId: String?, _ kinds: Set<AIEventKind>?, _ since: Date?, _ limit: Int?) async -> [AIEvent]?)?
    private let resetNewsLoader: (@Sendable (Date) async -> [AIEvent]?)?
    private let strataUsageURL: URL?
    private let tokenUsageLoader: (@Sendable (_ since: Date, _ until: Date, _ bucketSeconds: Int, _ anchor: Date) async -> QuotaHistoryStore.TokenUsage?)?
    private let balanceSeriesLoader: (@Sendable (_ since: Date, _ until: Date, _ bucketSeconds: Int, _ seriesIds: [String]?) async -> [String: [BalancePoint]]?)?
    private let activityStatusLoader: (@Sendable () async -> ActivityIngestionEngine.Status?)?

    /// - Parameters:
    ///   - readingsLoader: every vendor's readings since a date, for the
    ///     recent-pace forecast computed on each reload.
    ///   - vendorReadingsLoader: one vendor's readings, for the detail
    ///     inspector's history and burndown charts. Fetched on demand, never
    ///     on the refresh path. Returns nil when the history could not be
    ///     read, which the inspector says rather than counting zero readings.
    ///   - eventsLoader: recorded AI-platform events, newest first, optionally
    ///     narrowed to one vendor and one instance. Used both for
    ///     `recentEvents` on each reload and on demand by the inspector.
    ///     Returns nil when the events could not be read.
    ///   - tokenUsageLoader: raw token consumption per source per time bucket,
    ///     for the desktop widget's Tokens layout. Returns nil when the
    ///     history could not be read, which the widget says rather than
    ///     drawing an empty chart.
    ///   - balanceSeriesLoader: recorded balance-over-time points per series id,
    ///     for the popover's inline sparklines and the inspector's balance
    ///     chart. `seriesIds` nil reads every series. Returns nil when the
    ///     history could not be read.
    ///   - activityStatusLoader: whether the local-activity ingestion has
    ///     finished its first pass. Without it an empty token chart cannot be
    ///     told from a chart that is still being filled.
    public init(
        manager: QuotaManager = .shared,
        historyRecorder: (@Sendable ([QuotaSnapshot]) async -> Void)? = nil,
        readingsLoader: (@Sendable (_ since: Date) async -> [QuotaHistoryStore.ReadingRecord])? = nil,
        vendorReadingsLoader: (@Sendable (_ vendor: VendorIdentifier, _ since: Date?) async -> [QuotaHistoryStore.ReadingRecord]?)? = nil,
        eventsLoader: (@Sendable (_ vendor: VendorIdentifier?, _ instanceId: String?, _ kinds: Set<AIEventKind>?, _ since: Date?, _ limit: Int?) async -> [AIEvent]?)? = nil,
        resetNewsLoader: (@Sendable (Date) async -> [AIEvent]?)? = nil,
        strataUsageURL: URL? = nil,
        tokenUsageLoader: (@Sendable (_ since: Date, _ until: Date, _ bucketSeconds: Int, _ anchor: Date) async -> QuotaHistoryStore.TokenUsage?)? = nil,
        balanceSeriesLoader: (@Sendable (_ since: Date, _ until: Date, _ bucketSeconds: Int, _ seriesIds: [String]?) async -> [String: [BalancePoint]]?)? = nil,
        activityStatusLoader: (@Sendable () async -> ActivityIngestionEngine.Status?)? = nil,
        googleDeveloperGrants: GoogleDeveloperGrantSession? = nil,
        claudeConsole: ClaudeConsoleCreditMonitor? = nil,
        claudeWebStatus: @escaping @MainActor () -> ClaudeWebStatus = { .notTracked },
        claudeWebRecheck: @escaping @MainActor () -> Void = {},
        preferences: UserDefaults = CredentialStore.preferences
    ) {
        self.preferences = preferences
        self.seenEventIDs = preferences.stringArray(forKey: Self.seenEventIDsKey) ?? []
        self.manager = manager
        self.claudeConsole = claudeConsole
        self.claudeWebStatus = claudeWebStatus
        self.claudeWebRecheck = claudeWebRecheck
        self.historyRecorder = historyRecorder
        self.readingsLoader = readingsLoader
        self.vendorReadingsLoader = vendorReadingsLoader
        self.eventsLoader = eventsLoader
        self.resetNewsLoader = resetNewsLoader
        self.resetNews = resetNewsLoader == nil ? nil : .loading
        self.strataUsageURL = strataUsageURL
        self.tokenUsageLoader = tokenUsageLoader
        self.balanceSeriesLoader = balanceSeriesLoader
        self.activityStatusLoader = activityStatusLoader
        self.googleDeveloperGrants = googleDeveloperGrants
    }

    /// One vendor's recorded readings since `since` (all of them when nil).
    /// Empty when no loader was injected; nil when the history could not be
    /// read — a failure to read, not an absence of readings.
    public func readings(for vendor: VendorIdentifier, since: Date?) async -> [QuotaHistoryStore.ReadingRecord]? {
        guard let vendorReadingsLoader else { return [] }
        return await vendorReadingsLoader(vendor, since)
    }

    /// How far the local-activity ingestion has got. nil when it cannot be
    /// said, which callers must not read as "complete".
    public func activityIngestionStatus() async -> ActivityIngestionEngine.Status? {
        guard let activityStatusLoader else { return nil }
        return await activityStatusLoader()
    }

    /// Raw token consumption per source per time bucket. nil when the history
    /// could not be read, or no loader was injected — a failure to read, not
    /// an absence of activity.
    public func tokenUsage(
        since: Date, until: Date, bucketSeconds: Int, anchor: Date
    ) async -> QuotaHistoryStore.TokenUsage? {
        guard let tokenUsageLoader else { return nil }
        return await tokenUsageLoader(since, until, bucketSeconds, anchor)
    }

    /// One balance series' points over `since ... until`, thinned to
    /// `bucketSeconds`-wide buckets. nil when no loader was injected or the
    /// history could not be read — a failure to read, which the inspector says
    /// rather than drawing an empty chart.
    public func balancePoints(
        seriesId: String, since: Date, until: Date, bucketSeconds: Int
    ) async -> [BalancePoint]? {
        guard let balanceSeriesLoader else { return nil }
        guard let series = await balanceSeriesLoader(since, until, bucketSeconds, [seriesId]) else {
            return nil
        }
        return series[seriesId] ?? []
    }

    /// Recorded events, newest first, optionally scoped to one vendor and one
    /// of its instances. Empty when no loader was injected; nil when the
    /// events could not be read.
    ///
    /// `instanceId` keeps two OpenCode Go workspaces from reading each other's
    /// resets and restores; the vendor's own events (no instance) are returned
    /// either way.
    public func events(
        for vendor: VendorIdentifier?,
        instanceId: String? = nil,
        kinds: Set<AIEventKind>? = nil,
        since: Date?,
        limit: Int?
    ) async -> [AIEvent]? {
        guard let eventsLoader else { return [] }
        return await eventsLoader(vendor, instanceId, kinds, since, limit)
    }

    /// The kinds the popover's card shows: resets, outages and newly
    /// selectable models. Scheduled rollovers are logged for every vendor
    /// and would otherwise take every one of the `recentEventsLimit` slots
    /// before the card filters them.
    public static let recentEventKinds: Set<AIEventKind> = Set(AIEventKind.surfaced)

    /// The vendors with a credential FrugalBar could use, whatever their last
    /// reading was. External sources (status pages, reset trackers, model
    /// lists) are only read for these: an outage on a product the user does
    /// not have is not their event.
    public var configuredVendors: Set<VendorIdentifier> {
        Set(snapshots.filter { $0.status.unavailableReason != .notConfigured }.map(\.vendorId))
    }

    /// Surfaced events in the list's default range that the owner has not opened the
    /// list past: the number the footer's pill shows.
    public var unseenEvents: [AIEvent] {
        let since = recentEventsReadAt.addingTimeInterval(-Self.unseenEventWindow)
        let seen = Set(seenEventIDs)
        return EventsPresentation.popoverEvents(recentEvents)
            .filter { $0.occurredAt >= since && !seen.contains($0.id) }
    }

    public var unseenEventCount: Int { unseenEvents.count }

    /// Marks every event counted so far as seen, by id. An event recorded while the
    /// list was opening was not in this read, so it stays new. Nothing counted,
    /// nothing marked.
    public func markEventsSeen() {
        let fresh = unseenEvents.map(\.id)
        guard !fresh.isEmpty else { return }
        seenEventIDs = Array((seenEventIDs + fresh).suffix(Self.seenEventIDsLimit))
        preferences.set(seenEventIDs, forKey: Self.seenEventIDsKey)
    }

    /// Re-reads `recentEvents`. Called after every reload and by whoever
    /// records new events, so the popover section is never a poll behind.
    public func reloadRecentEvents(now: Date = Date()) async {
        guard eventsLoader != nil || resetNewsLoader != nil else { return }
        eventReadSerial += 1
        let serial = eventReadSerial
        // Bounded by time, the same range the badge counts and the Events tab shows,
        // so a busy week cannot be cut off by the row limit before it is counted.
        async let eventRead = eventsLoader?(nil, nil, Self.recentEventKinds,
                                            now.addingTimeInterval(-Self.unseenEventWindow), Self.recentEventsLimit)
        async let newsRead = resetNewsLoader?(now)
        let (read, news) = await (eventRead, newsRead)
        guard serial == eventReadSerial else { return }
        // A failed read keeps what was last read and says it failed: an
        // empty list here was announced as "0 recent events", a known zero.
        if eventsLoader != nil {
            recentEventsReadFailed = read == nil
            if let read { recentEvents = read; recentEventsLoaded = true; recentEventsReadAt = now }
        }
        if resetNewsLoader != nil {
            resetNews = news.map(ResetNewsState.loaded) ?? .readFailed
        }
    }

    /// Loads from cache when fresh, otherwise fetches.
    public func load() async {
        googleDeveloperGrants?.scheduleRefresh()
        claudeConsole?.refreshIfNeeded()
        claudeWebRecheck()
        await run { await self.manager.refresh() }
    }

    public func clearMonthlyCredit() async {
        await manager.clearMonthlyCredit()
        await reloadFromCache()
    }

    /// Removes a disconnected sign-in provider's readings without polling.
    /// Deliberately not `reloadFromCache`: that runs the history recorder,
    /// which would stamp every other provider's cached figures as a fresh
    /// poll at the moment of the disconnect.
    public func forgetReadings(of vendor: VendorIdentifier) async {
        await manager.forgetReadings(of: vendor)
        await publishCachedReadings()
    }

    public func forgetReadings(for instanceIDs: Set<String>) async {
        await manager.forgetReadings(for: instanceIDs)
        await publishCachedReadings()
    }

    private func publishCachedReadings() async {
        let snaps = await manager.sortedSnapshots()
        snapshots = snaps
        summary = SystemHealthSummary.compute(from: snaps)
        onSummaryChange?(summary)
    }

    public func clearOpenAIMonthlyCredit() async {
        await manager.clearOpenAIMonthlyCredit()
        await reloadFromCache()
    }

    /// Re-reads the configured Gemini API credit from preferences without
    /// polling any vendor.
    ///
    /// The credit is attached to the Gemini snapshot on read, so a local
    /// preference change needs only a new snapshot list. A force refresh here
    /// would re-ask every provider — including one holding a vendor
    /// `Retry-After` — for a figure no vendor supplies. `reloadFromCache` is
    /// also deliberately not used: it runs the history recorder, which stamps a
    /// reading at `now`, and a settings save is not a poll.
    public func reloadConfiguredCredit() async {
        snapshots = await manager.sortedSnapshots()
    }

    /// Explicit user action — bypasses the cache.
    ///
    /// `allowInteractiveUnlock` defaults to `false`: only explicit refresh/unlock
    /// clicks carry interactive Keychain unlock intent.
    public func forceRefresh(allowInteractiveUnlock: Bool = false) async {
        claudeConsole?.refreshIfNeeded(force: allowInteractiveUnlock)
        claudeWebRecheck()
        if isRefreshing {
            // Join the manager's pass while it can still select only skipped
            // or failed providers. Queuing a separate forced pass here would
            // re-fetch every provider the automatic pass just read successfully.
            if !(await manager.queueUserRefreshIfActive(allowInteractiveUnlock: allowInteractiveUnlock)) {
                forcedRefreshPending = true
                if allowInteractiveUnlock { forcedRefreshInteractivePending = true }
            }
            return
        }
        await run { await self.manager.forceRefresh(allowInteractiveUnlock: allowInteractiveUnlock) }
    }

    /// Re-applies Settings → Services: a hidden provider is dropped and a
    /// newly shown one fetched. Vendors the user has already refreshed inside
    /// the poll floor are served from cache, so repeated toggles cannot hammer
    /// a vendor.
    ///
    /// If a refresh is already running it was planned against the old
    /// preferences (a provider shown meanwhile was left out of that fetch),
    /// so this queues one more pass for when it ends instead of dropping the
    /// request. Deliberately non-interactive so workspace edits never prompt.
    public func applyProviderPreferences() async {
        googleDeveloperGrants?.applyMonitoringPreference()
        claudeConsole?.refreshIfNeeded()
        if isRefreshing {
            forcedRefreshPending = true
            return
        }
        await forceRefresh(allowInteractiveUnlock: false)
    }

    private var forcedRefreshPending = false
    private var forcedRefreshInteractivePending = false

    private func run(_ fetch: @escaping @Sendable () async -> [String: QuotaSnapshot]) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        _ = await fetch()
        await publishRefresh()
        while forcedRefreshPending {
            let interactive = forcedRefreshInteractivePending
            forcedRefreshPending = false
            forcedRefreshInteractivePending = false
            _ = await manager.forceRefresh(allowInteractiveUnlock: interactive)
            await publishRefresh()
        }
    }

    private func publishRefresh() async {
        await reloadFromCache()
        await onQuotaRefreshCompleted?(snapshots)
    }

    private func reloadFromCache() async {
        let snaps = await manager.sortedSnapshots()
        self.hasLoaded = true
        self.snapshots = snaps
        self.summary = SystemHealthSummary.compute(from: snaps)
        await reloadStrataUsage()
        if let historyRecorder {
            await historyRecorder(snaps)
        }
        // After recording, so this poll's reading is part of the trend.
        if let readingsLoader {
            let now = Date()
            let readings = await readingsLoader(now.addingTimeInterval(-BurnRateForecast.defaultLookback))
            var next: [String: BurnRateForecast] = [:]
            for snapshot in snaps {
                next[snapshot.id] = BurnRateForecast.binding(for: snapshot, readings: readings, now: now)
            }
            self.forecasts = next
        }
        // The tray also reads forecasts. Notify after this poll's history and
        // forecasts are loaded, so it cannot render the previous poll's pace.
        onSummaryChange?(self.summary)
        // After recording, so this poll's balance is the strip's right-hand end.
        // A read that fails leaves the last good series in place rather than
        // blanking every strip on a transient error; the next reload replaces it.
        // The kept series is said to be kept (`balanceSeriesReadFailed`), so
        // the Wallet does not draw an older trend as fresh evidence.
        if let balanceSeriesLoader {
            let now = Date()
            let ids = BalanceSeries.seriesIDs(in: snaps)
            if !ids.isEmpty {
                let series = await balanceSeriesLoader(
                    now.addingTimeInterval(-Self.balanceLookback), now,
                    Self.balanceBucketSeconds, ids)
                balanceSeriesReadFailed = series == nil
                if let series { self.balanceSeries = series }
            }
        }
        await reloadRecentEvents()
    }

    private func reloadStrataUsage() async {
        guard let strataUsageURL else { return }
        strataUsageReadSerial += 1
        let serial = strataUsageReadSerial
        let read = await Task.detached(priority: .utility) {
            StrataUsageReport.read(from: strataUsageURL, now: Date())
        }.value
        guard serial == strataUsageReadSerial, !Task.isCancelled else { return }
        switch read {
        case .missing:
            strataUsageReadFailed = strataUsage != nil
        case .failed:
            strataUsageReadFailed = true
        case .report(let report):
            strataUsage = report
            strataUsageReadFailed = false
        }
    }
}
