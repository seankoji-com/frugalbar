import Foundation
import Observation
import WebKit

/// A Wallet-only reading, with its own refresh and identity. This monitor is
/// never registered as a QuotaProvider or passed to the history recorder.
@MainActor
@Observable
public final class ClaudeConsoleCreditMonitor {
    public private(set) var organization: ClaudeConsoleOrganization?
    public private(set) var reading: ClaudeConsoleCredit?
    public private(set) var failure: ClaudeConsoleFailure?
    public private(set) var managementFailure: ClaudeConsoleFailure?
    public private(set) var choices: [ClaudeConsoleOrganization] = []
    public private(set) var isEnabled = true

    public var isStale: Bool { reading != nil && failure != nil }
    public var isBusy: Bool { isRequesting || isDisconnecting }
    public var signInView: WKWebView? { session?.webView }
    public var retryNotBefore: Date? { backoff?.until }

    private var isRequesting = false
    private var isDisconnecting = false

    @ObservationIgnored private let session: ClaudeConsoleWebSession?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let enabled: () -> Bool
    @ObservationIgnored private let request: (ClaudeConsoleAPI.Resource, UUID?) async -> ClaudeConsoleAPI.Response
    @ObservationIgnored private var managing = false
    @ObservationIgnored private var generation = UUID()
    private var backoff: (until: Date, failure: ClaudeConsoleFailure)?
    @ObservationIgnored private var nextAutomaticRead: Date?
    @ObservationIgnored private var poll: Task<Void, Never>?

    private static let key = "QuotaBarClaudeConsoleOrganization"

    public convenience init() {
        let session = ClaudeConsoleWebSession()
        self.init(defaults: CredentialStore.preferences, enabled: { !CredentialStore.hiddenProviders.contains(.claude) },
                  session: session, request: session.request)
    }

    init(defaults: UserDefaults, now: @escaping () -> Date = Date.init, enabled: @escaping () -> Bool = { true },
         session: ClaudeConsoleWebSession? = nil,
         request: @escaping (ClaudeConsoleAPI.Resource, UUID?) async -> ClaudeConsoleAPI.Response) {
        self.defaults = defaults
        self.now = now
        self.enabled = enabled
        self.session = session
        self.request = request
        isEnabled = enabled()
        organization = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ClaudeConsoleOrganization.self, from: $0) }
    }

    /// Start independently of the quota pass. Concurrent refreshes join the
    /// outstanding read through shared observable state.
    public func refreshIfNeeded(force: Bool = false) {
        updateVisibility()
        guard isEnabled, !managing, !isBusy, let organization else { return }
        if !force && (failure?.requiresUserAction == true || nextAutomaticRead.map({ $0 > now() }) == true) { return }
        guard canRequest() else { return }
        let started = generation
        isRequesting = true
        poll = Task {
            defer {
                isRequesting = false
                poll = nil
                if started != generation { refreshIfNeeded() }
            }
            await refresh(id: organization.id, generation: started)
        }
    }

    public func beginManaging() -> Bool {
        updateVisibility()
        guard isEnabled, !managing, !isBusy else { return false }
        managing = true
        // This page can sign in to a different account before the next read.
        reading = nil
        managementFailure = nil
        session?.openSignIn()
        return true
    }

    public func reloadSignIn() {
        guard managing, !isBusy else { return }
        choices = []
        managementFailure = nil
        session?.reloadSignIn()
    }

    public func endManaging() {
        guard managing else { return }
        managing = false
        choices = []
        managementFailure = nil
        generation = UUID()
        session?.invalidatePendingReads()
        session?.closeSignIn()
        if reading == nil { refreshIfNeeded(force: true) }
    }

    public func verifyOrganizations() async {
        updateVisibility()
        guard isEnabled, managing, !isBusy, canRequest() else { return }
        isRequesting = true
        defer { finishManagementRequest() }
        choices = []
        managementFailure = nil
        let started = generation
        do {
            let directory = try await directory()
            guard isCurrent(started) else { return }
            choices = directory.organizations
        } catch {
            record(error, generation: started)
        }
    }

    /// A directory lookup never writes the pin, even if it found only one
    /// organization. Only an explicit choice with working billing access does.
    public func connect(_ id: UUID) async -> Bool {
        updateVisibility()
        guard isEnabled, managing, !isBusy, choices.contains(where: { $0.id == id }), canRequest() else { return false }
        isRequesting = true
        defer { finishManagementRequest() }
        managementFailure = nil
        let started = generation
        await refresh(id: id, generation: started)
        return isCurrent(started) && reading?.organization.id == id
    }

    public func disconnect() async {
        guard !isDisconnecting, !managing, organization != nil else { return }
        let pending = poll
        isDisconnecting = true
        generation = UUID()
        session?.invalidatePendingReads()
        organization = nil
        defaults.removeObject(forKey: Self.key)
        reading = nil
        failure = nil
        choices = []
        nextAutomaticRead = nil
        await pending?.value
        await session?.clearSignIn()
        isDisconnecting = false
    }

    func waitForPoll() async { await poll?.value }

    private func refresh(id: UUID, generation started: UUID) async {
        guard isCurrent(started) else { return }
        nextAutomaticRead = now().addingTimeInterval(120)
        do {
            let directory = try await directory()
            guard isCurrent(started) else { return }
            guard let selected = directory.organizations.first(where: { $0.id == id }) else {
                throw ClaudeConsoleFailure.organizationMissing
            }
            let resource = ClaudeConsoleAPI.Resource.credits(id)
            let response = await request(resource, directory.page)
            let stamp = now()
            let data = try resource.data(from: response.wire, now: stamp)
            guard isCurrent(started) else { return }
            let reading = try ClaudeConsoleAPI.credit(from: data, organization: selected, now: stamp)
            if organization != selected {
                organization = selected
                defaults.set(try? JSONEncoder().encode(selected), forKey: Self.key)
            }
            self.reading = reading
            failure = nil
        } catch let failure as ClaudeConsoleFailure {
            record(failure, generation: started)
        } catch {
            record(.unexpectedResponse, generation: started)
        }
    }

    private func directory() async throws(ClaudeConsoleFailure) -> (organizations: [ClaudeConsoleOrganization], page: UUID?) {
        let resource = ClaudeConsoleAPI.Resource.organizations
        let response = await request(resource, nil)
        return (try ClaudeConsoleAPI.organizations(from: resource.data(from: response.wire, now: now())), response.page)
    }

    private func record(_ failure: ClaudeConsoleFailure, generation started: UUID) {
        // A concurrent unlink or hide discards the read, but the Console still
        // asked this client to hold off on its next request.
        if let until = failure.retryAfter { backoff = (until, failure) }
        guard isCurrent(started) else { return }
        if managing {
            managementFailure = failure
            if failure.requiresUserAction && failure != .billingDenied { choices = [] }
        } else {
            self.failure = failure
            if !failure.preservesReading { reading = nil }
        }
    }

    private func canRequest() -> Bool {
        guard let backoff, backoff.until > now() else { return true }
        if managing { managementFailure = backoff.failure }
        else { failure = backoff.failure }
        return false
    }

    private func isCurrent(_ started: UUID) -> Bool {
        updateVisibility()
        return isEnabled && generation == started && !Task.isCancelled
    }

    private func finishManagementRequest() {
        isRequesting = false
        if !managing && reading == nil { refreshIfNeeded(force: true) }
    }

    private func updateVisibility() {
        let visible = enabled()
        guard isEnabled != visible else { return }
        isEnabled = visible
        if !visible {
            generation = UUID()
            session?.invalidatePendingReads()
            reading = nil
            choices = []
            nextAutomaticRead = nil
            session?.closeSignIn()
        }
    }
}
