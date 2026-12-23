import SwiftUI
import AppKit
import Foundation
import QuotaBarCore
import QuotaBarUI

/// Status item + popover lifecycle.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    /// The popover's open inspector, so Escape can close it rather than the
    /// whole popover (`popoverShouldClose`).
    private let inspection = PopoverInspection()

    /// Single source of truth, shared by the popover and the status item, so
    /// neither has to rebuild the other to see new data.
    private let historyStore: QuotaHistoryStore
    private let activityEngine: ActivityIngestionEngine
    private let store: QuotaStore
    private let eventEngine: AIEventEngine
    /// Sync to phone & watch. nil in a build with no sync client, which then
    /// never contacts Google and shows no sync setting.
    private let sync: SyncController?
    /// Active only when launched with `FRUGALBAR_LIVE_HARNESS_DIR` set: keeps
    /// all state isolated from Keychain, live preferences, history and network
    /// while driving the exact production `NSStatusItem` / `NSPopover` lifecycle.
    private let liveHarness: LiveGlanceHarness?

    override init() {
        if let harnessDir = LiveGlanceHarness.outputDirectory {
            let harness = LiveGlanceHarness(outputDir: harnessDir)
            self.liveHarness = harness
            self.historyStore = harness.historyStore
            self.activityEngine = ActivityIngestionEngine(store: harness.historyStore, adapters: [])
            self.eventEngine = AIEventEngine(store: harness.historyStore)
            self.store = harness.store
            self.sync = nil
            super.init()
            return
        }
        self.liveHarness = nil
        let hStore = QuotaHistoryStore()
        let aEngine = ActivityIngestionEngine(store: hStore)
        self.historyStore = hStore
        self.activityEngine = aEngine
        self.eventEngine = AIEventEngine(store: hStore)
        self.store = QuotaStore(
            manager: QuotaManager.shared,
            historyRecorder: { snapshots in
                // Recording is a small insert and stays on the refresh path, so a
                // reading is never lost. Both errors used to be discarded with
                // `try?`, which meant a history database that stopped accepting
                // writes looked exactly like one with nothing to record.
                do {
                    try await hStore.record(snapshots)
                    await MainActor.run {
                        NotificationCenter.default.post(name: .frugalbarHistoryDidRecord, object: nil)
                    }
                } catch {
                    NSLog("frugalbar: failed to record quota history: \(error)")
                }

                // Ingestion walks every CLI transcript and a multi-gigabyte
                // database, so it runs separately. It used to run inline, where
                // QuotaStore held `isRefreshing` for its whole duration and
                // silently dropped any refresh the user asked for meanwhile.
                Task.detached(priority: .utility) {
                    do {
                        _ = try await aEngine.ingestAll()
                    } catch {
                        NSLog("frugalbar: activity ingestion failed: \(error)")
                    }
                }
            },
            readingsLoader: { since in
                do {
                    return try await hStore.fetchReadings(since: since)
                } catch {
                    NSLog("frugalbar: failed to read quota history for forecast: \(error)")
                    return []
                }
            },
            // nil, not empty, on a failed read: the inspector says it could
            // not read the history rather than "0 readings" or "no events".
            vendorReadingsLoader: { vendor, since in
                do {
                    return try await hStore.fetchReadings(vendor: vendor, since: since)
                } catch {
                    NSLog("frugalbar: failed to read quota history for \(vendor.rawValue): \(error)")
                    return nil
                }
            },
            eventsLoader: { vendor, instanceId, kinds, since, limit in
                do {
                    return try await hStore.fetchEvents(
                        vendor: vendor, instanceID: instanceId, kinds: kinds, since: since, limit: limit)
                } catch {
                    NSLog("frugalbar: failed to read AI events: \(error)")
                    return nil
                }
            },
            resetNewsLoader: { now in
                do {
                    return try await hStore.fetchResetNews(now: now)
                } catch {
                    NSLog("frugalbar: failed to read reset news: \(error)")
                    return nil
                }
            },
            strataUsageURL: QuotaHistoryStore.databaseURL(filename: "strata-usage.json"),
            tokenUsageLoader: { since, until, bucketSeconds, anchor in
                do {
                    return try await hStore.fetchTokenUsage(
                        since: since, until: until, bucketSeconds: bucketSeconds, anchor: anchor)
                } catch {
                    // nil, not an empty usage: the widget says it could not
                    // read the history rather than drawing "no activity".
                    NSLog("frugalbar: failed to read token usage: \(error)")
                    return nil
                }
            },
            // nil, not empty, on a failed read: the inspector says it could not
            // read the balance rather than drawing an empty history.
            balanceSeriesLoader: { since, until, bucketSeconds, seriesIds in
                do {
                    return try await hStore.fetchBalanceSeries(
                        since: since, until: until, bucketSeconds: bucketSeconds, seriesIds: seriesIds)
                } catch {
                    NSLog("frugalbar: failed to read balance history: \(error)")
                    return nil
                }
            },
            activityStatusLoader: { await aEngine.status() },
            googleDeveloperGrants: .shared,
            claudeConsole: ClaudeConsoleCreditMonitor(),
            claudeWebStatus: { ClaudeMonthlyCreditSession.shared.webStatus },
            claudeWebRecheck: { ClaudeMonthlyCreditSession.shared.recheckSignInIfDue(now: Date()) }
        )
        // Seven days of surfaced events, the window the export reads.
        self.sync = SyncController.makeIfAvailable(eventsLoader: {
            do {
                return try await hStore.fetchEvents(
                    kinds: Set(AIEventKind.surfaced), since: Date().addingTimeInterval(-SnapshotExporter.eventHorizon))
            } catch {
                return []
            }
        })
        super.init()
    }
    private var schedulerToken: UUID?
    private var statusRedrawTimer: Timer?
    private var providerPreferencesObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private let notificationObserver = QuotaNotificationObserver()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep the accessory policy explicit for bare and wrapped executables.
        NSApp.setActivationPolicy(.accessory)

        if liveHarness == nil {
            let activity = activityEngine
            HistoryWindow.activityStatusLoader = { await activity.status() }

            // Adopt a choice made under an older, process-name-keyed preference
            // domain before deciding whether this is a first launch — otherwise
            // renaming the binary reads as a fresh install.
            CredentialStore.migrateLegacyPreferences()

            // The banner identity and (when a banner kind is on) the one-time
            // macOS permission prompt. No-op outside an app bundle.
            NotificationDelivery.prepare()

            // Seed the legacy OpenCode Go workspace once, on a first run. Kept off
            // the fetch path (`resolved()` reads without writing) so a poll never
            // writes preferences or posts the refresh such a write triggers.
            OpenCodeGoWorkspaceStore.persistLegacyIfNeeded()
            // Before the first poll: entries the Console sign-in replaced must
            // not come back as rows now that keyed accounts are read beside it.
            OpenCodeGoWorkspaceStore.retireSuperseded()
        }

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.target = self
        self.statusItem = statusItem

        // Built once and kept. Rebuilding the hosting controller on every
        // refresh destroyed view state and re-triggered a fetch on each cycle.
        let popover = NSPopover()
        popover.behavior = .transient
        // An initial hint only. `sizingOptions` below hands sizing to SwiftUI,
        // which is what keeps a taller-than-expected card from being clipped.
        popover.contentSize = NSSize(width: PopoverRootView.popoverWidth, height: PopoverRootView.popoverHeight)
        let hostingController = NSHostingController(
            rootView: PopoverRootView(
                store: store,
                inspection: inspection,
                onOpenSettings: { [weak self] in self?.openSettings() },
                availableHeightProvider: { [weak statusItem] in
                    statusItem?.button?.window?.screen?.visibleFrame.height
                        ?? NSScreen.main?.visibleFrame.height
                }
            )
        )
        // Let the popover track the view's own height. Without this the
        // hardcoded contentSize wins and any content past it is cut off.
        hostingController.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hostingController
        popover.delegate = self
        self.popover = popover

        // One owner for status item redraws.
        store.onSummaryChange = { [weak self] _ in
            self?.applyStatusItemPresentation()
        }
        applyStatusItemPresentation()
        // The title is a function of the time too: a pick whose window reset
        // passes between polls must stop being the pick at that moment, not
        // at the next poll. Redrawn on every `GlanceClock` tick from the cached
        // snapshots, the same boundaries the popover and inspector use.
        let redraw = Timer(fire: GlanceClock.nextTick(after: Date()), interval: GlanceClock.interval,
                           repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyStatusItemPresentation() }
        }
        RunLoop.main.add(redraw, forMode: .common)
        statusRedrawTimer = redraw

        if let liveHarness {
            Task { @MainActor [weak self] in
                guard let self else { exit(1) }
                let code = await liveHarness.run(
                    statusItem: statusItem,
                    popover: popover,
                    inspection: inspection,
                    applyStatusItemPresentation: { [weak self] in
                        self?.applyStatusItemPresentation()
                    }
                )
                exit(code)
            }
            return
        }

        // A clicked banner with no link of its own opens this popover; see
        // `NotificationPresenter.didReceive`.
        NotificationPresenter.activateHandler = { [weak self] in
            self?.presentPopoverFromNotification()
        }

        store.onQuotaRefreshCompleted = { [weak self] snapshots in
            await self?.checkForQuotaTransitions(snapshots)
        }
        DesktopWidgetWindow.configure(store: store)

        // A change in Settings → Services takes effect now rather than on
        // the next two-minute poll. Captures `store`, not `self`.
        providerPreferencesObserver = NotificationCenter.default.addObserver(
            forName: .frugalbarProviderPreferencesDidChange, object: nil, queue: .main
        ) { [store] _ in
            Task { @MainActor in await store.applyProviderPreferences() }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [store] _ in
            // Use the automatic path so the vendor's Retry-After still holds.
            Task { @MainActor in await store.load() }
        }

        // Capture `store` rather than `self`: an implicit strong `self` here
        // makes the handler's `[weak self]` meaningless (and is an error under
        // Swift 6.4 with warnings-as-errors).
        // Resumes an unfinished Stop and publishes off the poll path; it does
        // nothing until the owner turns sync on.
        sync?.start()

        Task { [weak self, store] in
            await store.load()
            self?.sync?.submit(snapshots: store.snapshots)
            if CredentialStore.isDesktopWidgetVisible { DesktopWidgetWindow.show() }
            await BackgroundScheduler.shared.start(interval: 120)
            // One handler for both jobs: adding a second would make the
            // recovery check race the refresh it depends on for no reason.
            let token = await BackgroundScheduler.shared.addHandler { [weak self] in
                await self?.store.load()
                // Hands the poll to sync and returns; the upload runs elsewhere.
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.sync?.submit(snapshots: self.store.snapshots)
                }
                await self?.checkExternalEvents()
            }
            self?.schedulerToken = token
        }
    }

    /// Diffs the latest snapshots against the previous poll and delivers a
    /// notification for any critical→recovered transitions, when the user
    /// has opted in, and for window resets on providers the user opted in.
    ///
    /// `observeTransitions` runs on every poll regardless of the toggles, so
    /// the observer's "previous" state stays current even while notifications
    /// are off — only delivery is gated below.
    private func checkForQuotaTransitions(_ snapshots: [QuotaSnapshot]) async {
        let now = Date()
        let transitions = await notificationObserver.observeTransitions(current: snapshots, now: now)
        if CredentialStore.isNotificationsEnabled, !transitions.recoveries.isEmpty {
            deliverRecoveryNotification(for: transitions.recoveries)
        }
        let optedIn = CredentialStore.resetAlertVendors
        let resets = QuotaResetEvent.bannerWorthy(transitions.resets, optedIn: optedIn)
        if !resets.isEmpty {
            deliverResetNotification(for: resets)
        }
        let fresh = await eventEngine.recordPollEvents(
            resets: transitions.resets,
            restores: transitions.restores,
            creditGrants: transitions.creditGrants,
            now: now
        )
        await postEventBanners(fresh, now: now)
    }

    private func checkExternalEvents() async {
        let now = Date()
        let fresh = await eventEngine.pollExternalSources(now: now, vendors: store.configuredVendors)
        await postEventBanners(fresh, now: now)
    }

    private func postEventBanners(_ fresh: [AIEvent], now: Date) async {
        guard !fresh.isEmpty else { return }
        await store.reloadRecentEvents()
        let banners = AIEventNotification.banners(
            for: fresh, enabledKinds: CredentialStore.eventNotificationKinds, now: now)
        for banner in banners {
            NotificationDelivery.post(banner)
        }
    }

    private func deliverRecoveryNotification(for events: [QuotaRecoveryEvent]) {
        let title: String
        let body: String
        if events.count == 1, let event = events.first {
            title = "\(event.displayName) quota recovered"
            body = "\(event.displayName) has headroom again."
        } else {
            title = "Quota recovered"
            let names = events.map(\.displayName).joined(separator: ", ")
            body = "\(names) have headroom again."
        }
        NotificationDelivery.post(AIEventBanner(title: title, body: body))
    }

    /// One banner per poll, however many windows reset in it.
    private func deliverResetNotification(for events: [QuotaResetEvent]) {
        let title: String
        let body: String
        if events.count == 1, let event = events.first {
            title = "\(event.displayName) \(event.barLabel) window reset"
            body = "\(event.displayName)'s \(event.barLabel) allowance has started a new window."
        } else {
            title = "Quota windows reset"
            let names = events.map { "\($0.displayName) \($0.barLabel)" }.joined(separator: ", ")
            body = "New windows started: \(names)."
        }
        NotificationDelivery.post(AIEventBanner(title: title, body: body))
    }

    /// A banner's click lands here when it has no link of its own. FrugalBar
    /// owns no window, so activating the app alone would show nothing.
    private func presentPopoverFromNotification() {
        NSApp.activate(ignoringOtherApps: true)
        guard let button = statusItem?.button, let popover, !popover.isShown else { return }
        // Opens on the list, as the status item does (`togglePopover`).
        inspection.dismiss(reduceMotion: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        Task { await store.load() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        let token = schedulerToken
        Task {
            await BackgroundScheduler.shared.stop()
            if let token { await BackgroundScheduler.shared.removeHandler(token) }
        }
    }

    func openSettings() {
        popover?.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            return
        }

        // Sized by the view, which fixes its own frame; a fixed content rect
        // used to clip it. The store lets each provider show what the last
        // poll made of it.
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store, sync: sync)))
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "FrugalBar Settings"
        window.center()
        window.isReleasedWhenClosed = false
        self.settingsWindow = window
        window.makeKeyAndOrderFront(nil)
    }


    private func applyStatusItemPresentation() {
        guard let button = statusItem?.button else { return }
        let snapshots = store.snapshots

        // The title is the top Use-now pick, from the same presentation the
        // popover's strip is drawn from, so the two can never disagree.
        let glance = MenuBarGlance.presentation(snapshots: snapshots, now: Date(), hasLoaded: store.hasLoaded)
        if let vendorId = glance.vendor, let rawImg = VendorSVGLogo.nsImage(for: vendorId) {
            let icon = NSImage(size: NSSize(width: 18, height: 18))
            icon.isTemplate = false
            icon.lockFocus()
            NSGraphicsContext.current?.imageInterpolation = .high
            rawImg.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18), from: .zero, operation: .sourceOver, fraction: 1.0)
            icon.unlockFocus()
            button.image = icon
            button.imagePosition = .imageLeft
        } else {
            let symbol = glance.symbolName ?? "gauge.with.dots.needle.67percent"
            let image: NSImage?
            if glance.tone == .critical {
                let config = NSImage.SymbolConfiguration(paletteColors: [MenuBarGlance.color(for: .critical)])
                image = NSImage(systemSymbolName: symbol, accessibilityDescription: glance.accessibilityLabel)?
                    .withSymbolConfiguration(config)
            } else {
                let img = NSImage(systemSymbolName: symbol, accessibilityDescription: glance.accessibilityLabel)
                img?.isTemplate = true
                image = img
            }
            button.image = image
            button.imagePosition = .imageLeft
        }

        // The title's colour describes the pick (normal, amber, red only when
        // nothing is usable), and the glyph beside it carries the same state.
        button.attributedTitle = NSAttributedString(
            string: " " + glance.text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold),
                .foregroundColor: MenuBarGlance.color(for: glance.tone)
            ]
        )
        button.toolTip = glance.accessibilityLabel
        button.setAccessibilityLabel(glance.accessibilityLabel)
    }


    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        // However the popover last closed (a click outside, the status item,
        // Escape on the list), a new glance opens on the list. A retained
        // selection reopened the old inspector over it. Cleared here, before
        // showing, rather than in `popoverDidClose`, whose late delivery could
        // clear a selection made after the popover had already reopened.
        inspection.dismiss(reduceMotion: true)
        // Show immediately with cached values, then update in place.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        Task { await store.load() }
    }
}

extension AppDelegate: NSPopoverDelegate {
    /// Escape with an inspector open goes back to the list; only Escape on the
    /// list closes the popover. A click outside or on the status item still
    /// closes it as before — only a key press is intercepted.
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        if let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 53,
           inspection.dismiss() {
            return false
        }
        return true
    }
}

/// SwiftUI app entry point.
@main
struct QuotaBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    /// Runs before any Scene is built, and before `applicationDidFinishLaunching`
    /// fires on the `@NSApplicationDelegateAdaptor`-constructed app delegate —
    /// so a CLI invocation exits here, before the app's window/menu-bar
    /// machinery ever starts, rather than after a status item has already
    /// appeared.
    init() {
        if let exitCode = CLIArguments.handleIfPresent() {
            exit(exitCode)
        }
        // Controlled activity evidence: render the production views from a
        // throwaway store and exit before any delegate, poll, preference or
        // credential is touched. This is the route a downloaded release is
        // verified through; it must stay after the CLI early exits so --help
        // and --version never depend on it.
        let evidenceDirectory =
            ProcessInfo.processInfo.environment[ActivityEvidenceRenderer.environmentKey]
        if let evidenceDirectory, !evidenceDirectory.isEmpty {
            ActivityEvidenceRenderer.runFromEnvironmentAndExit()
        }
    }

    var body: some Scene {
        Settings { SettingsView() }
    }
}
