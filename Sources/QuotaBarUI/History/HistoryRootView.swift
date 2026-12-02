import SwiftUI
import AppKit
import QuotaBarCore

/// Main view for the History and Allowance Attribution window.
///
/// Reads top to bottom: an at-a-glance strip of every visible provider's
/// recent readings, then the selected provider's pace, an inspectable
/// timeline, and the local activity behind it.
public struct HistoryRootView: View {
    @State private var timeRange: HistoryPresentation.TimeRange = .last24Hours
    /// The selected provider or OpenCode Go workspace, by instance key.
    @State private var selectedSubjectID: String?
    /// Set once the user picks a subject, so a reload never moves them off it.
    @State private var userChoseSubject = false
    @State private var subjects: [HistoryOverviewPresentation.Subject] = []
    @State private var hiddenNames: [String] = []
    @State private var overviewCards: [HistoryOverviewPresentation.Card] = []
    @State private var overviewUnread: [HistoryOverviewPresentation.Unread] = []
    @State private var overviewEmpty: [HistoryOverviewPresentation.Subject] = []
    @State private var overviewFailed = false
    /// Set once the strip has been read at least once, so a reload keeps the
    /// cards on screen instead of flashing "Reading…".
    @State private var overviewLoaded = false
    /// Bumped when Preferences changes which providers show, or the
    /// workspace order, so the strip and picker follow without a reopen.
    @State private var preferencesSerial = 0
    /// Bumped when a poll records new readings, and by the reload button, so
    /// the page follows the data instead of only the controls.
    @State private var dataSerial = 0
    /// The "At a glance" grid folded to its header. Its tiles fill more than
    /// the first screen with a dozen providers, which pushed the selected
    /// provider's chart below the fold on every visit; folding it is
    /// remembered. A view preference only — no figure depends on it.
    @AppStorage("historyOverviewCollapsed", store: CredentialStore.preferences)
    private var overviewCollapsed = false
    @State private var lastReloadKey: ReloadKey?
    /// How far local-activity ingestion has got, read before the records.
    @State private var activityProgress: TokenUsagePresentation.IngestionProgress = .indexing
    /// Retained per-source scan diagnostics, read before the records so a
    /// malformed or incomplete source is named rather than silently averaged.
    @State private var activitySources: [ActivitySourceStatus] = []
    @State private var strataReport: StrataUsageReport?
    @State private var strataReadFailed = false
    @State private var segments: [HistoryPresentation.TimelineSegment] = []
    /// What the timeline says when `segments` is empty: no polls recorded,
    /// or polls that returned no figure.
    @State private var timelineEmpty: (title: String, detail: String)?
    @State private var pace: HistoryPresentation.PaceComparison?
    @State private var attribution: AttributionSummary?
    /// Resolved once, in `init`, from the injected `SampleModeConfiguration`.
    /// It is deliberately not an eager stored-property initializer: one that
    /// read `CredentialStore.isSampleModeEnabled` fired even when the caller
    /// supplied an explicit value, so the controlled evidence route inherited
    /// whatever the running user had last chosen and generated synthetic quota
    /// into its fixture store.
    @State private var isSampleMode: Bool
    @State private var isLoading: Bool = true
    /// The chart is drawn; the local activity behind the attribution card is
    /// still being read.
    @State private var isAttributionLoading: Bool = false
    /// Non-nil when the history could not be read at all. Distinct from an empty
    /// history, which is a fact about the user's data rather than about us.
    @State private var loadError: String?
    /// Readings existed but none of them measure consumption (a billing-cycle
    /// row, say), so there is nothing legitimate to plot on a "Used %" axis.
    @State private var hasOnlyElapsedReadings: Bool = false
    @State private var selectedTab: HistoryTab
    /// Reset-type events for the selected subject, drawn on the timeline.
    /// Always from the live store: the sample fixture records no events, and
    /// live markers over synthetic readings would assert a correlation that
    /// never happened.
    @State private var markers: [AIEvent] = []
    /// Set when the marker read failed, so missing markers are not mistaken
    /// for "no resets happened".
    @State private var markerLoadFailed: Bool = false

    private let liveStore: QuotaHistoryStore
    private let sampleStore: QuotaHistoryStore
    /// Where the initial sample-mode state came from and where a user's toggle
    /// goes. Production reads and writes the stored preference; the controlled
    /// evidence route supplies a fixed value and a writer that does nothing.
    private let sampleModeConfiguration: SampleModeConfiguration
    private let tabRequest: HistoryTabRequest?
    private let subjectSource: @MainActor () -> (subjects: [HistoryOverviewPresentation.Subject], hidden: [String])
    private let activityStatus: (@Sendable () async -> ActivityIngestionEngine.Status?)?
    private let strataUsageURL: URL?
    /// The clock every reload reads. Production leaves it at the real current
    /// instant; the activity evidence route passes its fixture reference so the
    /// hosted view queries the window the fixture describes instead of the
    /// wall clock.
    private let clock: @Sendable () -> Date
    /// Reports what a reload resolved, so the evidence route can assert the
    /// hosted view's own window and attribution rather than recompute them.
    private let loadObserver: (@MainActor (ReloadedState) -> Void)?

    /// What one `reloadData` pass queried and drew.
    ///
    /// `windowStart` and `referenceDate` are the instants that pass actually
    /// used for its store reads and pace/attribution presentation, so a caller
    /// cannot mistake a separately computed window for the rendered one.
    public struct ReloadedState: Sendable, Equatable {
        public let subjectID: String?
        public let windowStart: Date?
        public let referenceDate: Date
        public let attribution: AttributionSummary?
        public let failed: Bool

        public init(
            subjectID: String?,
            windowStart: Date?,
            referenceDate: Date,
            attribution: AttributionSummary?,
            failed: Bool
        ) {
            self.subjectID = subjectID
            self.windowStart = windowStart
            self.referenceDate = referenceDate
            self.attribution = attribution
            self.failed = failed
        }
    }

    /// Where the History window's sample-mode state comes from, and where the
    /// user's toggle is written.
    ///
    /// The default, `.userPreference`, reads and writes the stored preference
    /// on demand so ordinary app use keeps its existing behaviour. The
    /// controlled `ActivityEvidenceRenderer` route supplies `.explicit(false)`:
    /// hosting a view must not consult the running user's preference at all,
    /// because an enabled preference would otherwise draw sample mode over the
    /// fixture store and call `SampleDataGenerator` into it.
    public struct SampleModeConfiguration {
        /// Resolved exactly once, when the view is created.
        public let initial: () -> Bool
        /// Called when the user flips the sample-mode control.
        public let persist: (Bool) -> Void

        public init(initial: @escaping () -> Bool, persist: @escaping (Bool) -> Void) {
            self.initial = initial
            self.persist = persist
        }

        /// The user's stored preference, read on creation and written on a
        /// toggle. Never evaluated for a caller that passes its own value.
        public static var userPreference: SampleModeConfiguration {
            SampleModeConfiguration(
                initial: { CredentialStore.isSampleModeEnabled },
                persist: { CredentialStore.isSampleModeEnabled = $0 })
        }

        /// A fixed state that neither reads nor writes any preference.
        public static func explicit(_ value: Bool) -> SampleModeConfiguration {
            SampleModeConfiguration(initial: { value }, persist: { _ in })
        }
    }

    /// - Parameters:
    ///   - subjectSource: the providers to offer and the hidden ones to name.
    ///     Defaults to the user's preferences; a test passes a fixture so a
    ///     render never depends on the shared preference file.
    ///   - activityStatus: this process's local-activity ingestion status.
    ///     Without it the breakdown never claims to be complete.
    ///   - clock: the instant a reload treats as "now". Defaults to the real
    ///     clock; the evidence route injects its fixture reference.
    ///   - loadObserver: called once at the end of every reload with the window
    ///     it used and the attribution it drew.
    ///   - sampleMode: where the starting sample state comes from. Leave it at
    ///     `.userPreference` for the app; a controlled render passes
    ///     `.explicit(false)` so no preference is read or written.
    public init(
        liveStore: QuotaHistoryStore? = nil,
        sampleStore: QuotaHistoryStore? = nil,
        initialTab: HistoryTab = .timeline,
        initialRange: HistoryPresentation.TimeRange = .last24Hours,
        tabRequest: HistoryTabRequest? = nil,
        subjectSource: (@MainActor () -> (subjects: [HistoryOverviewPresentation.Subject], hidden: [String]))? = nil,
        activityStatus: (@Sendable () async -> ActivityIngestionEngine.Status?)? = nil,
        strataUsageURL: URL? = nil,
        clock: (@Sendable () -> Date)? = nil,
        loadObserver: (@MainActor (ReloadedState) -> Void)? = nil,
        sampleMode: SampleModeConfiguration = .userPreference
    ) {
        self.liveStore = liveStore ?? QuotaHistoryStore(databaseURL: QuotaHistoryStore.databaseURL())
        self.sampleStore = sampleStore ?? QuotaHistoryStore(databaseURL: QuotaHistoryStore.sampleDatabaseURL())
        self.sampleModeConfiguration = sampleMode
        self.tabRequest = tabRequest
        self.activityStatus = activityStatus
        self.strataUsageURL = strataUsageURL
        self.clock = clock ?? { Date() }
        self.loadObserver = loadObserver
        self.subjectSource = subjectSource ?? {
            let prefs = CredentialStore.providerDisplayPreferences
            return (
                HistoryOverviewPresentation.subjects(
                    order: prefs.order, hidden: prefs.hidden, workspaces: OpenCodeGoWorkspaceStore.resolved(),
                    openDesignConnections: OpenDesignConnections.load(), goAccounts: GoWorkspaceAccountSettings.load()),
                HistoryOverviewPresentation.hiddenNames(order: prefs.order, hidden: prefs.hidden)
            )
        }
        _selectedTab = State(initialValue: initialTab)
        _timeRange = State(initialValue: initialRange)
        _isSampleMode = State(initialValue: sampleMode.initial())
    }

    private var activeStore: QuotaHistoryStore {
        isSampleMode ? sampleStore : liveStore
    }

    private var selectedSubject: HistoryOverviewPresentation.Subject? {
        subjects.first { $0.id == selectedSubjectID } ?? subjects.first
    }

    /// One identity for everything a reload depends on.
    ///
    /// Three separate `.task(id:)` modifiers used to each fire `reloadData()` on
    /// first render — three concurrent reads, three concurrent fixture
    /// generations, and `isLoading` flapping between them.
    private struct ReloadKey: Hashable {
        let range: HistoryPresentation.TimeRange
        let subject: String?
        let sampleMode: Bool
        let preferencesSerial: Int
        let dataSerial: Int

        /// Only new data arrived: reload in place, without the loading state.
        func isDataRefresh(of previous: ReloadKey?) -> Bool {
            guard let previous else { return false }
            return range == previous.range && subject == previous.subject && sampleMode == previous.sampleMode
                && preferencesSerial == previous.preferencesSerial && dataSerial != previous.dataSerial
        }
    }

    private var reloadKey: ReloadKey {
        ReloadKey(range: timeRange, subject: selectedSubjectID, sampleMode: isSampleMode,
                  preferencesSerial: preferencesSerial, dataSerial: dataSerial)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar

            if isSampleMode {
                sampleModeBanner
            }

            switch selectedTab {
            case .timeline:
                // Pool list + one chart (owner, 23 Nov 2026): the list is the
                // selection, so the page opens on the chart, not on a grid.
                HStack(spacing: 0) {
                    poolSidebar
                    Rectangle().fill(Theme.outlineVariant.opacity(0.25)).frame(width: 1)
                    ScrollView {
                        VStack(spacing: 14) {
                            if let loadError {
                                failureCard(loadError)
                            }
                            if selectedSubject != nil {
                                if !isLoading, let pace {
                                    paceCard(pace)
                                }
                                chartCard
                            } else {
                                overviewNote(symbol: "sidebar.left", text: "Choose a pool on the left.")
                            }
                        }
                        .padding(16)
                    }
                }
            case .tokens:
                HStack(spacing: 0) {
                    poolSidebar
                    Rectangle().fill(Theme.outlineVariant.opacity(0.25)).frame(width: 1)
                    ScrollView {
                        VStack(spacing: 14) {
                            if selectedSubject != nil {
                                if !isLoading {
                                    if isAttributionLoading, attribution == nil,
                                       let subject = selectedSubject,
                                       !HistoryOverviewPresentation.localActivitySources(for: subject).isEmpty {
                                        attributionLoadingCard
                                    } else {
                                        attributionCard
                                    }
                                }
                                telemetryCard
                            }
                            if !isSampleMode, strataReport != nil || strataReadFailed {
                                StrataUsageCard(report: strataReport, readFailed: strataReadFailed)
                            }
                        }
                        .padding(16)
                    }
                    .task(id: isSampleMode ? nil : dataSerial) {
                        await reloadStrataUsage()
                    }
                }
            case .events:
                EventsListView(store: liveStore, isSampleMode: isSampleMode)
            }
        }
        .frame(minWidth: 640, minHeight: 460)
        .background(Theme.surface)
        .task(id: reloadKey) {
            await reloadData()
        }
        .onChange(of: tabRequest?.serial) {
            if let tabRequest { selectedTab = tabRequest.tab }
        }
        .onReceive(NotificationCenter.default.publisher(for: .frugalbarProviderPreferencesDidChange)) { _ in
            preferencesSerial += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .frugalbarGoAccountHistoryDidChange)) { _ in
            preferencesSerial += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .frugalbarHistoryDidRecord)) { _ in
            dataSerial += 1
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Allowance History")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.onSurface)

                        if isSampleMode {
                            Text("SAMPLE DATA")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.tertiary.opacity(0.2))
                                .foregroundStyle(Theme.tertiary)
                                .clipShape(Capsule())
                        }
                    }
                    Text("How each pool's allowance went over time.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.onSurfaceVariant.opacity(0.8))
                }

                Spacer()

                Button {
                    dataSerial += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.onSurfaceVariant.opacity(0.8))
                }
                .buttonStyle(.plain)
                .disabled(selectedTab == .events)
                .accessibilityLabel("Reload history")
                .help("Read the history again. It also reloads whenever a poll records new readings.")

                Picker("View", selection: $selectedTab) {
                    ForEach(HistoryTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityLabel("History view")

                // Sample Mode Toggle Button
                Button {
                    let next = !isSampleMode
                    isSampleMode = next
                    sampleModeConfiguration.persist(next)
                } label: {
                    Image(systemName: isSampleMode ? "flask.fill" : "flask")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSampleMode ? Theme.tertiary : Theme.onSurfaceVariant.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSampleMode ? "Exit sample data mode" : "View sample data")
                .help(isSampleMode ? "Exit sample data mode" : "Switch to sample data mode")
                .padding(.horizontal, 4)
            }
            // The events tab has its own filter bar. The pool list on the
            // left replaces the old provider picker.
            if selectedTab != .events {
                HStack(spacing: 12) {
                    Picker("Time range", selection: $timeRange) {
                        ForEach(HistoryPresentation.TimeRange.allCases) { range in
                            Text(range.title).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("History time range")
                    Spacer(minLength: 0)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.card)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.outlineVariant.opacity(0.25))
                .frame(height: 1)
        }
    }

    private var sampleModeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)

            Text("Viewing synthetic sample fixture data. Real historical readings remain untouched.")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.onSurface)

            Spacer()

            Button("Exit Sample Mode") {
                isSampleMode = false
                sampleModeConfiguration.persist(false)
            }
            .font(.system(size: 11, weight: .semibold))
            .buttonStyle(.plain)
            .foregroundStyle(Theme.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Theme.tertiary.opacity(0.12))
    }

    // MARK: - Pace Card

    private func paceCard(_ pace: HistoryPresentation.PaceComparison) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                let name = selectedSubject?.name
                    ?? ClaudeAccountStore.displayName(forInstanceKey: pace.vendor)
                    ?? AntigravityAccountStore.displayName(forInstanceKey: pace.vendor)
                    ?? OpenCodeGoWorkspaceStore.displayName(forInstanceKey: pace.vendor)
                    ?? OpenCodeGoWorkspaceStore.vendor(forInstanceKey: pace.vendor)?.displayName
                    ?? pace.vendor
                let window = WindowColumn.column(forLabel: pace.barLabel)?.spokenName ?? pace.barLabel
                Text("\(name) · this \(window) window")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.onSurface)

                Spacer()

                Text(pace.status.rawValue)
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(paceBadgeBackground(pace.status))
                    .foregroundStyle(paceBadgeColor(pace.status))
                    .clipShape(Capsule())
            }

            // In "% left", as everywhere else: what is left of the allowance
            // beside what is left of the window. Left below time-left is
            // ahead of pace.
            let left = GlancePresentation.percent(1 - pace.consumedFraction)
            let timeLeft = Int(((1 - min(max(pace.elapsedFraction, 0), 1)) * 100).rounded())
            Text("\(left)% of the allowance left with \(timeLeft)% of the window to go")
                .font(.system(size: 12))
                .foregroundStyle(Theme.onSurfaceVariant)

            // Each bar prints the figure the sentence above says: rounding
            // the allowance again here printed 39% beside "38% left".
            VStack(spacing: 6) {
                paceProgressBar(
                    label: "Allowance left",
                    fraction: 1 - pace.consumedFraction,
                    percent: left,
                    color: Self.paceFillColor(pace.status)
                )
                paceProgressBar(
                    label: "Window left",
                    fraction: 1 - pace.elapsedFraction,
                    percent: timeLeft,
                    color: Theme.primary.opacity(0.85)
                )
            }
        }
        .padding(14)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.outlineVariant.opacity(0.3), lineWidth: 0.5)
        )
    }

    private func paceProgressBar(label: String, fraction: Double, percent: Int, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant.opacity(0.8))
                .frame(width: 100, alignment: .leading)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.surfaceContainerHigh)
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, proxy.size.width * CGFloat(min(1.0, max(0.0, fraction)))))
                    // The track alone is 1.1:1 on the card; its edge carries
                    // the bar's extent, as on every usage bar.
                    Capsule().strokeBorder(GlanceColors.trackEdge, lineWidth: 0.75)
                }
            }
            .frame(height: 6)

            Text("\(percent)%")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.onSurface)
                .frame(width: 36, alignment: .trailing)
        }
    }

    private func paceBadgeColor(_ status: HistoryPresentation.PaceStatus) -> Color {
        switch status {
        case .aheadOfPace: Theme.tertiary
        case .onPace: Theme.primary
        case .underPace: Theme.healthy
        }
    }

    /// The allowance bar's fill. Amber is two tokens in light mode: the
    /// badge's text amber read as brown on this bar (light render, 2 Dec 2026).
    nonisolated static func paceFillColor(_ status: HistoryPresentation.PaceStatus) -> Color {
        switch status {
        case .aheadOfPace: Theme.cautionFill
        case .onPace: Theme.primary
        case .underPace: Theme.healthy
        }
    }

    private func paceBadgeBackground(_ status: HistoryPresentation.PaceStatus) -> Color {
        paceBadgeColor(status).opacity(0.18)
    }

    // MARK: - Chart Card

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(selectedSubject?.name ?? "") · % left over time")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.onSurface)

                Spacer()

                if isLoading {
                    ProgressView()
                        .scaleEffect(0.6)
                }
            }

            Group {
                if isLoading {
                    Text("Loading readings…")
                        .font(Theme.Typography.subtitle)
                        .foregroundStyle(Theme.onSurfaceVariant)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if loadError != nil {
                    Label("Timeline unavailable", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    QuotaTimelineChart(
                        segments: segments, timeRange: timeRange, markers: markers,
                        emptyMessage: timelineEmpty?.detail ?? HistoryOverviewPresentation.emptyExplanation(
                            isSampleMode: isSampleMode, range: timeRange),
                        emptyTitle: timelineEmpty?.title)
                }
            }
            .frame(height: 240)

            if markerLoadFailed {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                    Text("Reset markers could not be read, so resets may be missing from this chart.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.onSurfaceVariant.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }

            if !isLoading, loadError == nil, !segments.isEmpty {
                Text("Hover the chart, or click it and use the arrow keys, to read an exact reading and when it was taken.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.outline)
                    .accessibilityHidden(true)
            }

            if hasOnlyElapsedReadings {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.onSurfaceVariant)
                    Text("This vendor's readings for the window measure elapsed time, not consumption, so there is nothing to plot as used percentage.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.onSurfaceVariant.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.outlineVariant.opacity(0.3), lineWidth: 0.5)
        )
    }

    // MARK: - Attribution Card

    /// The chart is up; the project breakdown is still reading local activity.
    private var attributionLoadingCard: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Project Activity Breakdown")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.onSurface)
                Text("Reading local activity for this range…")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.onSurfaceVariant.opacity(0.8))
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var attributionCard: some View {
        if selectedSubject.map({ HistoryOverviewPresentation.localActivitySources(for: $0).isEmpty }) ?? true {
            noLocalTelemetryCard
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Project Activity Breakdown")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.onSurface)
                        if let attribution {
                            Text(attributionSubtitle(attribution))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.onSurfaceVariant.opacity(0.8))
                        }
                    }

                    Spacer()

                    if let attribution, !attribution.projectAttributions.isEmpty {
                        Text(formatTokenCount(attribution.totalObservedTokens) + " observed tokens")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Theme.primary.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }

                if let subject = selectedSubject,
                   let scope = HistoryPresentation.activityScopeNote(vendor: subject.vendor, subjectName: subject.name) {
                    activityNote(symbol: "person.2", text: scope)
                }

                if let attribution, !attribution.projectAttributions.isEmpty {
                    if let note = HistoryPresentation.activityProgressNote(activityProgress) {
                        activityNote(symbol: activityProgress == .indexing ? "hourglass" : "exclamationmark.triangle",
                                     text: note)
                    }
                    ForEach(
                        HistoryPresentation.activitySourceNotes(
                            activitySources, vendor: selectedSubject?.vendor ?? .claude),
                        id: \.self
                    ) { note in
                        activityNote(symbol: "doc.text.magnifyingglass", text: note)
                    }
                    projectBars(attribution)
                    caveatList(attribution.caveats)
                } else {
                    activityNote(
                        symbol: activityProgress == .complete ? "tray" : "hourglass",
                        text: HistoryPresentation.activityEmptyMessage(
                            activityProgress,
                            vendorName: selectedSubject?.vendor.displayName ?? "",
                            recordsWithoutTokenTotals: attribution?.recordsWithoutTokenTotals ?? 0,
                            recordsWithoutMatchingBillingIdentity: attribution?.recordsWithoutMatchingBillingIdentity ?? 0))
                    ForEach(
                        HistoryPresentation.activitySourceNotes(
                            activitySources, vendor: selectedSubject?.vendor ?? .claude),
                        id: \.self
                    ) { note in
                        activityNote(symbol: "doc.text.magnifyingglass", text: note)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.outlineVariant.opacity(0.3), lineWidth: 0.5)
            )
        }
    }

    private func projectBars(_ attribution: AttributionSummary) -> some View {
        VStack(spacing: 8) {
            ForEach(attribution.projectAttributions) { project in
                VStack(spacing: 4) {
                    HStack {
                        Text(project.displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.onSurface)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer()

                        Text("\(formatTokenCount(project.tokenCount)) (\(Int(round(project.tokenShare * 100)))%)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Theme.onSurfaceVariant)
                    }

                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Theme.surfaceContainerHigh)
                            Capsule()
                                .fill(Theme.primary)
                                .frame(width: max(0, proxy.size.width * CGFloat(min(1.0, max(0.0, project.tokenShare)))))
                        }
                    }
                    .frame(height: 5)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(project.displayName), \(formatTokenCount(project.tokenCount)) tokens, \(Int(round(project.tokenShare * 100))) percent of observed tokens, \(project.sessionCount) sessions")
            }
        }
    }

    private func activityNote(symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// Shown for a vendor with no local activity adapter. Rendering another
    /// tool's tokens here would imply they explain this vendor's allowance.
    private var noLocalTelemetryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Project Activity Breakdown")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.onSurface)

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.onSurfaceVariant)
                Text(selectedSubject.map { HistoryOverviewPresentation.activityExplanation(for: $0) }
                     ?? "Select a provider to see its activity coverage.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.onSurfaceVariant.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.outlineVariant.opacity(0.3), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    private func attributionSubtitle(_ attribution: AttributionSummary) -> String {
        if let label = attribution.barLabel {
            return "Share of locally observed tokens in this window · \(label) window"
        }
        return "Share of locally observed tokens in this window"
    }

    @ViewBuilder
    private func caveatList(_ caveats: [AttributionCaveat]) -> some View {
        if !caveats.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(caveats, id: \.rawValue) { caveat in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: caveat == .concurrentSessionsDetected
                              ? "clock.arrow.2.circlepath"
                              : "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiary)
                        Text(caveat.explanation)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.onSurfaceVariant.opacity(0.8))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(8)
            .background(Theme.tertiary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Telemetry & Attribution Card

    private var telemetryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Activity & Observed Tokens")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.onSurface)

            Text("Local coding sessions are monitored from CLI telemetry (Claude Code, Codex, OpenCode). Observed tokens are tracked in their native token counts and are never converted to vendor quota percentages.")
                .font(.system(size: 11))
                .lineSpacing(1.5)
                .foregroundStyle(Theme.onSurfaceVariant.opacity(0.85))

            Divider()
                .background(Theme.outlineVariant.opacity(0.25))
                .padding(.vertical, 2)

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary.opacity(0.9))

                // Derived from the engine's own set rather than restated here, so
                // the copy cannot drift from the caveat logic. States what
                // FrugalBar knows — that it has no adapter — rather than making a
                // claim about what those tools write to disk.
                Text("No local activity adapter: \(unmonitoredVendorNames). FrugalBar cannot read session token counts for these tools, so their usage is not represented above.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.onSurfaceVariant.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.outlineVariant.opacity(0.3), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    /// Sorted so the copy is stable between launches.
    private var unmonitoredVendorNames: String {
        AttributionEngine.unmonitoredVendorIdentifiers
            .map(\.displayName)
            .sorted()
            .joined(separator: ", ")
    }

    // MARK: - Overview

    /// Small multiples: one card per visible provider or workspace, each its
    /// own longest window. Nothing here sums or averages across cards.
    // MARK: - Pool sidebar

    /// Every pool, grouped by service as the popover groups them, with its
    /// latest "% left" in its longest window. The selection drives the
    /// chart. Pools with nothing to draw, and hidden ones, are named at the
    /// foot rather than given a row that reads as 0%.
    private var poolSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if subjects.isEmpty {
                    overviewNote(symbol: "eye.slash",
                                 text: "Every provider is hidden. Open Settings → Services to turn monitoring on.")
                } else if overviewFailed {
                    overviewNote(symbol: "exclamationmark.triangle",
                                 text: "Could not read the recorded history. This is a failure to read, not an absence of data.")
                }
                ForEach(sidebarGroups, id: \.service) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.service)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.outline)
                            .padding(.horizontal, 8)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.subjects) { subject in
                            poolRow(subject)
                        }
                    }
                }
                if overviewLoaded, !overviewEmpty.isEmpty {
                    overviewNote(symbol: "circle.dashed",
                                 text: "No readings in this range: \(overviewEmpty.map(\.name).joined(separator: ", ")).")
                }
                if !hiddenNames.isEmpty {
                    overviewNote(symbol: "eye.slash",
                                 text: "Hidden in Preferences: \(hiddenNames.joined(separator: ", ")).")
                }
            }
            .padding(10)
        }
        .frame(width: 230)
        .background(Theme.surfaceContainerLowest)
    }

    private var sidebarGroups: [(service: String, subjects: [HistoryOverviewPresentation.Subject])] {
        var order: [String] = []
        var map: [String: [HistoryOverviewPresentation.Subject]] = [:]
        for subject in subjects {
            let service = GlancePresentation.serviceName(for: subject.vendor)
            if map[service] == nil { order.append(service) }
            map[service, default: []].append(subject)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    private func poolRow(_ subject: HistoryOverviewPresentation.Subject) -> some View {
        let card = overviewCards.first { $0.subject.id == subject.id }
        let unread = overviewUnread.first { $0.subject.id == subject.id }
        let isSelected = subject.id == selectedSubject?.id
        let latest = card?.latestIsCurrent == true ? card?.latest : nil
        let spent = latest.map { $0.isBlocked || ($0.fraction ?? 0) >= QuotaSnapshot.exhaustionThreshold } ?? false
        let figure: String? = latest?.fraction.map { "\(GlancePresentation.percent(1 - $0))%" }
        return Button { select(subject.id) } label: {
            HStack(spacing: 8) {
                VendorAvatarView(vendorId: subject.vendor, status: .measured(.none), size: 18)
                Text(subject.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Theme.onSurface)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if spent {
                    Text(latest?.isBlocked == true ? "blocked" : "spent")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.errorBold)
                } else if let figure, let label = card?.barLabel {
                    Text("\(figure) \(label)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.onSurfaceVariant)
                } else if let detail = card?.noFigureText {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 10)).foregroundStyle(Theme.outline)
                        .help(detail)
                        .accessibilityLabel(detail)
                } else if unread != nil {
                    Image(systemName: unread!.symbol).font(.system(size: 10)).foregroundStyle(Theme.outline)
                        .help(unread!.explanation)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Theme.primary.opacity(0.16) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([subject.name,
                             spent ? (latest?.isBlocked == true ? "blocked" : "spent")
                                   : figure.map { "\($0) left in \(card?.barLabel ?? "")" },
                             card?.noFigureText ?? unread?.explanation].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var overviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { overviewCollapsed.toggle() }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.onSurfaceVariant)
                            .rotationEffect(.degrees(overviewCollapsed ? 0 : 90))
                        Text("At a glance")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.onSurface)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel("At a glance")
                .accessibilityValue(overviewCollapsed ? "Collapsed" : "Expanded")
                .accessibilityHint(overviewCollapsed ? "Show every provider's tile" : "Fold the tiles to this line")
                Text(overviewCollapsed
                     ? "· \(subjects.count) providers, folded"
                     : "· \(timeRange.title.lowercased()), each provider's longest window")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.onSurfaceVariant.opacity(0.8))
                Spacer()
            }

            if overviewCollapsed {
                EmptyView()
            } else if subjects.isEmpty {
                overviewNote(
                    symbol: "eye.slash",
                    text: "Every provider is hidden. Open Settings → Services to turn monitoring on.")
            } else if overviewFailed {
                overviewNote(
                    symbol: "exclamationmark.triangle",
                    text: "The overview could not be read. This is a failure to read, not an absence of data.")
            } else if !overviewLoaded {
                overviewNote(symbol: "hourglass", text: "Reading recorded history…")
            } else if overviewCards.isEmpty, overviewUnread.isEmpty {
                overviewNote(
                    symbol: "chart.line.uptrend.xyaxis",
                    text: HistoryOverviewPresentation.emptyExplanation(isSampleMode: isSampleMode, range: timeRange))
            } else if !overviewCards.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
                    ForEach(overviewCards) { card in
                        HistoryOverviewCardView(
                            card: card,
                            isSelected: card.subject.id == selectedSubject?.id,
                            onSelect: { select(card.subject.id) })
                    }
                }
            }

            // Polled but nothing to draw: explained, never called an absence.
            if !overviewCollapsed, overviewLoaded, !overviewFailed {
                ForEach(overviewUnread) { unread in
                    overviewNote(
                        symbol: unread.symbol,
                        text: "\(unread.subject.name): \(unread.explanation)")
                }
            }

            if !overviewCollapsed, !overviewEmpty.isEmpty, !(overviewCards.isEmpty && overviewUnread.isEmpty) {
                overviewNote(
                    symbol: "circle.dashed",
                    text: "No readings in this range: \(overviewEmpty.map(\.name).joined(separator: ", ")).")
            }
            if !overviewCollapsed, !hiddenNames.isEmpty {
                overviewNote(
                    symbol: "eye.slash",
                    text: "Hidden in Preferences, so not polled or shown: \(hiddenNames.joined(separator: ", ")).")
            }
        }
        .padding(14)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.outlineVariant.opacity(0.3), lineWidth: 0.5)
        )
    }

    private func overviewNote(symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func select(_ id: String) {
        guard subjects.contains(where: { $0.id == id }) else { return }
        userChoseSubject = true
        selectedSubjectID = id
    }

    // MARK: - Data Reload

    private func reloadStrataUsage() async {
        guard !isSampleMode, let strataUsageURL else { return }
        let now = clock()
        let result = await Task.detached(priority: .utility) {
            StrataUsageReport.read(from: strataUsageURL, now: now)
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .report(let report):
            strataReport = report
            strataReadFailed = false
        case .missing:
            strataReadFailed = strataReport != nil
        case .failed:
            strataReadFailed = true
        }
    }

    private func reloadData() async {
        let key = reloadKey
        // New readings reload in place; anything the user changed shows the
        // loading state, so a stale chart is never mistaken for the new pick.
        if !key.isDataRefresh(of: lastReloadKey) {
            isLoading = true
            // The previous pick's breakdown must not sit under the new chart
            // while this one's activity is still being read.
            attribution = nil
        }
        lastReloadKey = key
        defer {
            isLoading = false
            isAttributionLoading = false
        }

        // One instant for the whole pass. The range edge, every store query and
        // the pace/attribution presentation read this value, so a reload cannot
        // ask for `since` from one instant and `until` from another. Production
        // resolves the real clock; the evidence route resolves its fixture.
        let referenceDate = clock()

        loadError = nil
        hasOnlyElapsedReadings = false
        timelineEmpty = nil

        let source = subjectSource()
        subjects = source.subjects
        hiddenNames = source.hidden

        if isSampleMode {
            do {
                try await SampleDataGenerator.ensureSampleData(in: sampleStore)
            } catch {
                NSLog("frugalbar: sample history failed: %@", error.localizedDescription)
                loadError = "Could not prepare the sample data. Try again or reopen FrugalBar."
                segments = []
                pace = nil
                attribution = nil
                report(subject: nil, windowStart: nil, referenceDate: referenceDate, attribution: nil, failed: true)
                return
            }
        }

        await reloadOverview(now: referenceDate, range: key.range, configuredSubjects: source.subjects)
        guard !Task.isCancelled else { return }
        if !subjects.contains(where: { $0.id == selectedSubjectID }) {
            selectedSubjectID = subjects.first?.id
            userChoseSubject = false
        }
        // Until the user picks one, lead with the first provider that has
        // something to show rather than an empty chart.
        if !userChoseSubject, let first = overviewCards.first,
           !overviewCards.contains(where: { $0.subject.id == selectedSubjectID }) {
            selectedSubjectID = first.subject.id
        }
        guard let subject = selectedSubject else {
            segments = []
            pace = nil
            attribution = nil
            markers = []
            report(subject: nil, windowStart: nil, referenceDate: referenceDate,
                   attribution: nil, failed: loadError != nil)
            return
        }

        await reloadMarkers(for: subject, now: referenceDate)

        let since = timeRange.startDate(from: referenceDate)
        let now = referenceDate

        do {
            // Every key the subject owns, and no sibling's: the vendor-wide
            // read returns each OpenCode Go workspace, which must not be drawn
            // or paced as one.
            let allReadings = try await activeStore.fetchReadings(
                vendor: subject.vendor,
                since: since
            ).filter { subject.owns($0.vendor) }.map { $0.namingInstance(subject.id) }

            // Only consumption belongs on a "Used %" axis. A window that measures
            // elapsed time would otherwise be drawn — and paced — as quota spent.
            let readings = HistoryPresentation.consumptionReadings(allReadings)
            hasOnlyElapsedReadings = readings.isEmpty && !allReadings.isEmpty

            // Everything below is scoped to ONE bar label. `fetchReadings` returns
            // every label for the vendor, interleaved by time, so taking the
            // endpoints across the unfiltered list subtracted one window's
            // fraction from another's.
            let barLabel = AttributionEngine.preferredBarLabel(readings: readings)
            self.segments = HistoryPresentation.segments(from: readings)
            self.timelineEmpty = HistoryOverviewPresentation.timelineEmptyState(
                readings: allReadings, isSampleMode: isSampleMode, range: timeRange)

            // Only when the newest poll reported this window: an older
            // comparison under a "could not be read" overview reads as current.
            self.pace = HistoryPresentation.currentPaceReading(readings: allReadings, barLabel: barLabel)
                .flatMap { HistoryPresentation.computePace(reading: $0, now: now) }

            // The chart and pace are complete: draw them now. The activity
            // read below can take many seconds over a long range (it walks the
            // local transcript ledger), and holding the whole timeline on
            // "Loading readings…" for it made 30 Days and All Time look stuck.
            // The attribution card says it is still reading until it lands.
            isAttributionLoading = true
            isLoading = false

            // Activity is restricted to the sources that can actually speak for
            // the selected vendor. Showing Codex and OpenCode tokens beneath a
            // "Claude" heading asserted an attribution nothing measured.
            let sources = HistoryOverviewPresentation.localActivitySources(for: subject)
            // The status first: records read before it could be from a pass
            // that finished after it, and would then be vouched for wrongly.
            // The sample fixture is written whole before it is read.
            let status = isSampleMode ? nil : await activityStatus?()
            activityProgress = isSampleMode ? .complete : TokenUsagePresentation.IngestionProgress(status)
            activitySources = status?.sources ?? []
            // Ask the store for this vendor's sources only, rather than every
            // tool's rows filtered here afterwards: decoding the other tools'
            // rows was nearly all of a long range's load time. A vendor with no
            // local adapter reads nothing at all. One source per vendor today;
            // several are merged back into the store's own order.
            var activities: [ActivityRecord] = []
            for source in sources.sorted() {
                activities += try await activeStore.fetchActivities(source: source, since: since, until: now)
            }
            if sources.count > 1 {
                activities.sort { ($0.observedAt, $0.recordId) < ($1.observedAt, $1.recordId) }
            }

            let endpoints: (start: Double?, end: Double?)
            if let barLabel {
                endpoints = AttributionEngine.consumptionEndpoints(readings: readings, barLabel: barLabel)
            } else {
                endpoints = (nil, nil)
            }

            let summary = AttributionEngine.computeAttribution(
                windowStart: since ?? (readings.first?.measuredAt ?? now),
                windowEnd: now,
                barLabel: barLabel,
                startConsumptionFraction: endpoints.start,
                endConsumptionFraction: endpoints.end,
                activities: activities,
                configuredVendors: [subject.vendor],
                // The quota subject is a local workspace name and credential;
                // neither publishes the account/workspace id a message
                // records. With no correlation available, an empty target
                // leaves every OpenCode record explicitly unattributed rather
                // than assigning another workspace's usage to this one.
                billingScope: subject.vendor == .opencode
                    ? .matchingPublishedIdentity(AttributionBillingTarget())
                    : .any
            )
            self.attribution = summary
            report(subject: subject, windowStart: since, referenceDate: referenceDate,
                   attribution: summary, failed: false)
        } catch {
            // A failed read must never render as "you have no history".
            NSLog("frugalbar: history read failed: %@", error.localizedDescription)
            loadError = HistoryPresentation.failureMessage(for: error)
            segments = []
            pace = nil
            attribution = nil
            report(subject: subject, windowStart: since, referenceDate: referenceDate,
                   attribution: nil, failed: true)
        }
    }

    /// One report per reload, including the early exits: a caller waiting for a
    /// settled state must not be left waiting on a pass that drew nothing.
    private func report(
        subject: HistoryOverviewPresentation.Subject?,
        windowStart: Date?,
        referenceDate: Date,
        attribution: AttributionSummary?,
        failed: Bool
    ) {
        loadObserver?(ReloadedState(
            subjectID: subject?.id,
            windowStart: windowStart,
            referenceDate: referenceDate,
            attribution: attribution,
            failed: failed))
    }

    /// Re-reads the strip on every reload — a new range, source, subject or
    /// poll — through the thinned query, so a 30-day strip of every provider
    /// stays a few thousand rows. It is never served from a cache: a cached
    /// strip kept showing readings older than the chart beneath it, and kept
    /// a failed read failed.
    private func reloadOverview(
        now: Date, range: HistoryPresentation.TimeRange, configuredSubjects: [HistoryOverviewPresentation.Subject]
    ) async {
        guard !Task.isCancelled else { return }
        let store = activeStore
        let retention = await store.retentionInterval
        let bucket = HistoryOverviewPresentation.sampleBucketSeconds(range: range, retention: retention)
        do {
            let sampled = try await store.fetchSampledReadings(
                since: range.startDate(from: now),
                until: now,
                bucketSeconds: bucket)
            guard !Task.isCancelled else { return }
            let expanded = HistoryOverviewPresentation.includingOpenDesignHistory(configuredSubjects, readings: sampled)
            subjects = HistoryOverviewPresentation.includingHistoricalSubjects(expanded, readings: sampled)
            let overview = HistoryOverviewPresentation.overview(
                subjects: subjects, readings: sampled, bucketSeconds: bucket)
            overviewCards = overview.cards
            overviewUnread = overview.unread
            overviewEmpty = overview.empty
            overviewFailed = false
        } catch {
            guard !Task.isCancelled else { return }
            NSLog("frugalbar: history overview read failed: %@", error.localizedDescription)
            overviewCards = []
            overviewUnread = []
            overviewEmpty = []
            overviewFailed = true
        }
        overviewLoaded = true
    }

    /// Reset markers for the timeline, from the live store only.
    private func reloadMarkers(for subject: HistoryOverviewPresentation.Subject, now: Date) async {
        markerLoadFailed = false
        guard !isSampleMode else {
            markers = []
            return
        }
        do {
            let events = try await liveStore.fetchEvents(
                vendor: subject.vendor,
                instanceID: subject.id,
                kinds: EventsPresentation.markerKinds,
                since: timeRange.startDate(from: now)
            )
            markers = EventsPresentation.markerEvents(events, vendor: subject.vendor, range: timeRange, now: now)
        } catch {
            markers = []
            markerLoadFailed = true
        }
    }

    private func failureCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.error)
                Text("Could not read quota history")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.onSurface)
            }

            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(Theme.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)

            Text("This is a failure to read, not an absence of data.")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.onSurfaceVariant.opacity(0.75))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.error.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.error.opacity(0.35), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Could not read quota history. \(message)")
    }

    private func formatTokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.0fk", Double(count) / 1000.0)
        } else {
            return "\(count)"
        }
    }
}
