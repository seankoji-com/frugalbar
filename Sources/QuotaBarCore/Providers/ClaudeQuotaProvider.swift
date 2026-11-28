import Foundation
import CryptoKit

/// Claude subscription quota from Anthropic's OAuth usage endpoint, read via
/// CLI Proxy or directly with the Claude Code OAuth token. Derived from
/// claude-rate-monitor (MIT).
public final class ClaudeQuotaProvider: QuotaProvider, Sendable {
    public let vendorId: VendorIdentifier = .claude
    public var displayName: String { account?.name ?? vendorId.displayName }
    public var instanceID: String { account?.id ?? vendorId.rawValue }
    private let account: ClaudeAccount?
    private let proxyAccount: CLIProxyAuthFile?
    public let category: MetricCategory = .aiSubscriptions
    private let apiKey: String?
    private let cliProxyConfig: CLIProxyConfig?
    private let proxyBackoff: ClaudeProxyBackoff
    private let grantSchedule: ClaudeGrantSchedule
    private let monthlyCredit: @Sendable (Date) async -> ClaudeMonthlyCredit?
    /// Resolves the *direct* Claude Code OAuth token — the one this Mac's own
    /// `claude` login holds, as opposed to whatever the proxy holds.
    private let directCredential: @Sendable () async -> String?
    /// Whether this Mac's Claude Code credential blob says its login ended.
    /// Told apart from a vendor payload verdict by `sessionFailureReason`.
    private let loginEnded: @Sendable () async -> Bool
    /// Whether the direct credential came from Claude Code's login rather than
    /// a key saved in FrugalBar's own vault. The login blob's state describes
    /// only the former; a saved token's failure is its own.
    private let directCredentialIsCLI: @Sendable () async -> Bool

    public init(
        apiKey: String? = nil,
        cliProxyConfig: CLIProxyConfig? = nil,
        // Injectable so a test can drive the proxy-failure fall-through below
        // without reading the developer's own Claude login out of the Keychain.
        // Nil means the production path: this Mac's Claude Code credential.
        directCredential: (@Sendable () async -> String?)? = nil,
        // Injectable for the same reason: a test states the session's state
        // rather than planting a credential in the tester's Keychain.
        loginEnded: (@Sendable () async -> Bool)? = nil,
        directCredentialIsCLI: (@Sendable () async -> Bool)? = nil,
        proxyBackoff: ClaudeProxyBackoff? = nil,
        grantSchedule: ClaudeGrantSchedule? = nil,
        monthlyCredit: (@Sendable (Date) async -> ClaudeMonthlyCredit?)? = nil,
        account: ClaudeAccount? = nil,
        proxyAccount: CLIProxyAuthFile? = nil
    ) {
        self.account = account
        self.proxyAccount = proxyAccount
        if account != nil { self.monthlyCredit = { _ in nil } }
        else {
            self.monthlyCredit = monthlyCredit ?? { now in
                guard !TestHost.isActive else { return nil }
                return await ClaudeMonthlyCreditSession.shared.read(now: now)
            }
        }
        self.apiKey = apiKey
        self.cliProxyConfig = cliProxyConfig
        self.proxyBackoff = proxyBackoff ?? (TestHost.isActive ? ClaudeProxyBackoff() : .shared)
        // Anthropic throttles the `cedar_ember` variant when it is polled, so
        // production reads grants hourly; tests get a fresh clock each
        // provider, as they do for the proxy backoff.
        self.grantSchedule = grantSchedule ?? (TestHost.isActive ? ClaudeGrantSchedule() : .shared)
        self.directCredential = directCredential
            ?? { await CredentialStore.apiKeyAsync(for: .claude) }
        self.loginEnded = loginEnded
            ?? { TestHost.isActive ? false : await CredentialStore.claudeLoginEndedAsync() }
        self.directCredentialIsCLI = directCredentialIsCLI
            ?? {
                if TestHost.isActive { return false }
                // An unreadable vault is not evidence of the CLI login:
                // without a definite "no saved key", keep the credential's
                // own reason rather than relabelling it.
                guard let saved = await CredentialStore.hasSavedCredentialAsync(for: .claude) else {
                    return false
                }
                return !saved
            }
    }

    public func fetchSnapshot() async throws -> QuotaSnapshot {
        try await fetchSnapshot(now: Date())
    }

    func fetchSnapshot(now: Date) async throws -> QuotaSnapshot {
        // Billing is independent of OAuth usage. Read it concurrently so a
        // slow web process cannot add its entire wait to the quota request,
        // and a quota transport failure does not erase a fresh entitlement.
        async let credit = monthlyCredit(now)
        var snapshot: QuotaSnapshot
        do {
            snapshot = try await fetchUsageSnapshot(now: now)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            snapshot = unavailable(unavailableReason(for: error))
        }
        // A refused usage read does not erase the plan the credential states.
        // Without this, a rate-limited Claude header said only "Claude" while
        // the account's "Max (20x)" was sitting in the same Keychain blob.
        if snapshot.planName == nil, account == nil {
            snapshot.planName = await CredentialStore.claudePlanNameAsync()
        }
        // A named row's credit is attached by `ClaudeAccountQuotaProvider`,
        // which binds the web session's account to exactly one row.
        let monthly = await credit
        snapshot.monthlyAPICredit = account == nil ? monthly : nil
        snapshot.claudeAccount = account
        if let account {
            snapshot.planName = account.planName
            snapshot.apiCredits = snapshot.apiCredits.map { entry in
                APICreditEntry(id: account.id + "|" + entry.poolID, vendorId: entry.vendorId,
                    label: entry.label, metric: entry.metric, currencyBasis: entry.currencyBasis,
                    detail: entry.detail, source: entry.source,
                    monthlyPeriodEnd: entry.monthlyPeriodEnd, monthlyPeriodStart: entry.monthlyPeriodStart,
                    creditGrant: entry.creditGrant, poolID: entry.poolID,
                    accountID: account.id, accountName: account.name)
            }
        }
        return snapshot
    }

    private func fetchUsageSnapshot(now: Date) async throws -> QuotaSnapshot {
        if account != nil {
            // A named row is a specific account, never the proxy's first file
            // or whatever the current CLI login happens to be.
            if let config = cliProxyConfig, proxyAccount != nil {
                if !QuotaFetchContext.isUserInitiated,
                   let until = await proxyBackoff.retryAfter(config: config,
                        account: proxyAccount?.authIndex, now: now) {
                    return unavailable(.rateLimited(retryAfter: until))
                }
                do {
                    let snapshot = try await fetchSnapshotViaProxy(config: config, now: now)
                    await proxyBackoff.record(nil, config: config, account: proxyAccount?.authIndex)
                    return snapshot
                } catch {
                    let reason = unavailableReason(for: error)
                    await proxyBackoff.record(reason, config: config, account: proxyAccount?.authIndex)
                    return unavailable(reason)
                }
            }
            guard let token = apiKey, !token.isEmpty else {
                return unavailable(await sessionFailureReason(.notConfigured))
            }
            let direct = try await fetchSnapshotDirect(token: token, now: now)
            guard let reason = direct.status.unavailableReason else { return direct }
            return unavailable(await sessionFailureReason(reason))
        }
        // If an explicit apiKey is injected, use direct token path.
        if let injectedKey = apiKey, !injectedKey.isEmpty {
            return try await fetchSnapshotDirect(token: injectedKey, now: now)
        }
        if apiKey != nil {
            return unavailable(await sessionFailureReason(.notConfigured))
        }

        // Check CLI Proxy: explicit config, or discovered from ~/.t3/userdata
        let proxyConfig = cliProxyConfig ?? (TestHost.isActive ? nil : CLIProxyClient.discoverConfig())
        // Why the proxy failed, when it did — reported below only if the direct
        // token cannot answer either, because a proxy-side failure says nothing
        // about a different credential.
        var proxyFailure: UnavailableReason?
        if let proxyConfig {
            // A healthy direct token must not erase the proxy token's throttle.
            // Providers are rebuilt each pass, so this state outlives this
            // instance. Manual refresh deliberately probes the proxy again.
            if !QuotaFetchContext.isUserInitiated,
               let until = await proxyBackoff.retryAfter(config: proxyConfig, now: now) {
                proxyFailure = .rateLimited(retryAfter: until)
            } else {
                do {
                    let snapshot = try await fetchSnapshotViaProxy(config: proxyConfig, now: now)
                    await proxyBackoff.record(nil, config: proxyConfig)
                    return snapshot
                } catch let error as ProviderError {
                    proxyFailure = error.reason
                    await proxyBackoff.record(error.reason, config: proxyConfig)
                } catch {
                    // Transport failure establishes nothing about either token.
                }
            }
        }

        // The direct Claude Code token is an independent credential, so the
        // proxy failing is not evidence about it. A proxy-side 429 is the case
        // that matters: Anthropic throttles the usage endpoint per account
        // token for ~40 minutes at a time (the proxy's own token spent a whole
        // day 429 while this Mac's token answered the same endpoint 200), and
        // treating that as this provider's final answer left the Claude row
        // reading "Rate limited" with no bars until the process restarted.
        guard let token = await directCredential().flatMap({ $0.isEmpty ? nil : $0 }) else {
            // Nothing else to try, and the proxy's own reason is the honest
            // one: "Not configured" would send the user looking for a
            // credential that is right there. Only when the direct credential
            // is the thing that ended does that fact replace the generic reason.
            if let proxyFailure { return unavailable(proxyFailure) }
            return unavailable(await sessionFailureReason(.notConfigured))
        }
        let direct: QuotaSnapshot
        do {
            direct = try await fetchSnapshotDirect(token: token, now: now)
        } catch let error as ProviderError {
            if let proxyFailure { return unavailable(proxyFailure) }
            return unavailable(await sessionFailureReason(error.reason))
        }
        // A transport failure from the direct call propagates to the engine,
        // which maps it to its own reason — inventing one here would lose that
        // mapping for no gain.
        guard direct.status.confidence == .measured else {
            if let proxyFailure { return unavailable(proxyFailure) }
            let reason = direct.status.unavailableReason ?? .badResponse
            return unavailable(await sessionFailureReason(reason))
        }
        return direct
    }

    /// A failed read of this Mac's Claude Code session is not a verdict on the
    /// vendor's payload when the credential blob itself says the login ended.
    /// Only the two reasons that describe a missing or unusable answer are
    /// replaced — an expired login that produced `badResponse`, or a blank
    /// token that would otherwise read `notConfigured`. A rejection, throttle
    /// or transport failure the vendor actually produced stands, and a healthy
    /// login leaves every reason untouched. A row reading through the proxy
    /// never reaches this: its own credential's failure is not this blob's
    /// verdict, and the proxy publishes no login state to read.
    private func sessionFailureReason(_ reason: UnavailableReason) async -> UnavailableReason {
        switch reason {
        case .badResponse, .notConfigured:
            // The blob describes Claude Code's own login. A token saved in
            // FrugalBar's vault is a different credential, so its failure
            // keeps its own reason even when the CLI login has ended.
            guard await directCredentialIsCLI() else { return reason }
            return await loginEnded() ? .credentialRejected : reason
        case .credentialRejected, .unsupported, .offline, .timedOut, .rateLimited:
            return reason
        }
    }

    private func fetchSnapshotViaProxy(config: CLIProxyConfig, now: Date) async throws -> QuotaSnapshot {
        // The grant block is read hourly rather than on every poll; the plain
        // usage read in between still carries every quota window.
        let grantsKey = proxyAccount.map { "proxy|\(config.url.absoluteString)|\(instanceID)|\($0.authIndex)" }
            ?? "proxy|\(config.url.absoluteString)"
        let includeGrants = await grantSchedule.shouldRequest(key: grantsKey, now: now)
        let usage: ClaudeOAuthUsageResponse
        let account: CLIProxyAuthFile
        do {
            if let selected = proxyAccount {
                account = selected
                usage = try await CLIProxyClient.fetchClaudeUsage(config: config, account: selected,
                    includeGrants: includeGrants, now: now)
            } else {
                (usage, account) = try await CLIProxyClient.fetchClaudeUsage(
                    config: config, includeGrants: includeGrants, now: now)
            }
        } catch let error as ProviderError {
            if includeGrants {
                await grantSchedule.record(key: grantsKey, now: now, served: false)
            }
            throw error
        }
        // The hub can switch which Claude account it serves first. The cached
        // ticket figure belongs to the account that published it, so the
        // reading is keyed by that account, not just by the hub URL.
        let readingKey = "\(grantsKey)|\(account.authIndex)"
        if includeGrants {
            await grantSchedule.record(key: grantsKey, now: now, served: true)
            await grantSchedule.recordReading(
                key: readingKey, reading: Self.grantReading(from: usage))
        }
        let host = config.url.host ?? "proxy"
        var snapshot = try makeSnapshot(
            usage: usage,
            planName: self.account?.planName,
            cliSource: "CLI Proxy (\(host))",
            now: now
        )
        if !includeGrants, let reading = await grantSchedule.cachedReading(key: readingKey) {
            snapshot = Self.applying(reading, to: snapshot)
        }
        return snapshot
    }

    private func fetchSnapshotDirect(token: String, now: Date) async throws -> QuotaSnapshot {
        // The same usage endpoint the proxy path calls, read directly. It used
        // to send a one-token Haiku request and read the rate-limit headers,
        // which spent the quota being reported on every poll.
        if !QuotaFetchContext.isUserInitiated,
           let until = await proxyBackoff.directRetryAfter(token: token, now: now) {
            return unavailable(.rateLimited(retryAfter: until))
        }
        // Anthropic serves the banked-reset block (and throttles that variant
        // when it is polled), so it is asked for hourly; every other poll uses
        // the plain read, which carries the same windows.
        let grantsKey = account.map { "direct|\($0.id)|\(Self.grantKey(for: token))" } ?? Self.grantKey(for: token)
        let includeGrants = await grantSchedule.shouldRequest(key: grantsKey, now: now)
        return try await readUsageDirect(
            token: token, grantsKey: grantsKey, includeGrants: includeGrants, now: now)
    }

    /// One read of the usage endpoint. `includeGrants` names the variant that
    /// was due; a failure on that variant falls back to the plain read, because
    /// a throttle on the grant surface says nothing about the quota windows the
    /// account can still be read for.
    private func readUsageDirect(
        token: String, grantsKey: String, includeGrants: Bool, now: Date
    ) async throws -> QuotaSnapshot {
        let (data, response) = try await QuotaHTTP.get(
            url: includeGrants
                ? CLIProxyClient.claudeOAuthUsageWithGrantsURL
                : CLIProxyClient.claudeOAuthUsageURL,
            headers: [
                "Accept": "application/json",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": CLIProxyClient.claudeCLIUserAgent,
            ],
            auth: .bearer(token)
        )
        // Claude's own policy, not the API-key one: against this endpoint a 403
        // is a throttle rather than a bad token, and a 429 with no usable
        // `Retry-After` still buys a five-minute cooldown. See
        // `CLIProxyClient.claudeUsageFailureReason`.
        let retryAfterHeader = response.value(forHTTPHeaderField: "Retry-After")
        if let reason = CLIProxyClient.claudeUsageFailureReason(
            for: response.statusCode, retryAfter: retryAfterHeader, now: now) {
            if includeGrants {
                // Hold the variant back for an hour, then read the plain
                // endpoint once. A rejected credential would fail there too,
                // and a throttle that named a wait is the vendor's instruction
                // for the account, so neither is retried.
                await grantSchedule.record(key: grantsKey, now: now, served: false)
                let vendorAskedToWait = QuotaHTTP.retryAfterDate(
                    secondsHeader: retryAfterHeader, now: now).map { $0 > now } ?? false
                // Only a throttle on this variant is worth re-asking without
                // it: a 5xx is the endpoint failing for both reads, and a 401
                // is the token.
                var throttle = false
                if case .rateLimited = reason { throttle = true }
                if throttle, !vendorAskedToWait {
                    return try await readUsageDirect(
                        token: token, grantsKey: grantsKey, includeGrants: false, now: now)
                }
            }
            await proxyBackoff.recordDirect(reason, token: token)
            NSLog("frugalbar: Claude OAuth usage request returned %ld (%@)",
                  response.statusCode, String(describing: reason))
            return unavailable(reason)
        }
        if includeGrants {
            await grantSchedule.record(key: grantsKey, now: now, served: true)
        }
        guard let usage = try? JSONDecoder().decode(ClaudeOAuthUsageResponse.self, from: data) else {
            NSLog("frugalbar: Claude OAuth usage body failed to decode (%ld bytes)", data.count)
            return unavailable(.badResponse)
        }
        if includeGrants {
            await grantSchedule.recordReading(
                key: grantsKey, reading: Self.grantReading(from: usage))
        }
        await proxyBackoff.recordDirect(nil, token: token)
        // The plan is published in the credential blob, not in this payload.
        // Absent, the row shows no subtitle at all — "Claude" under "Claude"
        // was a placeholder that said nothing.
        let publishedPlan: String?
        if let account { publishedPlan = account.planName }
        else { publishedPlan = await CredentialStore.claudePlanNameAsync() }
        var snapshot = try makeSnapshot(
            usage: usage,
            planName: publishedPlan,
            cliSource: "Claude OAuth usage endpoint",
            now: now
        )
        if !includeGrants, let reading = await grantSchedule.cachedReading(key: grantsKey) {
            snapshot = Self.applying(reading, to: snapshot)
        }
        return snapshot
    }

    func makeSnapshot(
        usage: ClaudeOAuthUsageResponse,
        planName: String?,
        cliSource: String,
        now: Date
    ) throws -> QuotaSnapshot {
        let fiveHourReading = usage.fiveHour.flatMap(Self.reading)
        let weeklyReading = usage.sevenDay.flatMap(Self.reading)

        guard fiveHourReading != nil || weeklyReading != nil else {
            return unavailable(.badResponse)
        }

        let readings = [fiveHourReading, weeklyReading].compactMap { $0 }
        let worst = readings.map(\.used).max() ?? 0
        let urgency: Urgency = worst > 0.90 ? .critical : worst > 0.70 ? .warning : .none

        let row1 = fiveHourReading.map { row($0, label: "5H", window: QuotaWindow.fiveHours, now: now) }
        let row2 = weeklyReading.map { row($0, label: "WK", window: QuotaWindow.week, now: now) }
        // Model-scoped weekly windows (today the Fable cap) are drawn on their
        // own line under the row and carried outside `bars`. A scoped cap only
        // blocks that model, yet every bar in `bars` is read as plan-wide:
        // exhaustion sorting, advice's worst bar, the menu bar and
        // `displayBars`' collapse would all treat a spent Fable window as the
        // whole plan being spent.
        let scoped = Self.scopedBars(from: usage, now: now)
        // The legacy Opus/Sonnet keys are decoded but are no longer served —
        // the scoped windows moved to `limits[]`. They stay out of the
        // plan-wide bars for the same reason.

        let remainingPercent = max(0, Int(((1 - worst) * 100).rounded()))
        let badgeText = "\(remainingPercent)% left"
        let primaryReset = row1?.resetsAt ?? row2?.resetsAt

        var snapshot = QuotaSnapshot(
            id: instanceID, vendorId: vendorId, displayName: displayName,
            category: category, metric: .subscription(tierName: planName, renewalDate: nil),
            status: .measured(urgency), resetsAt: primaryReset, lastUpdated: now,
            auxiliaryInfo: Self.auxiliaryInfo(grants: usage.resetGrants),
            row1: row1,
            row2: row2,
            badgeText: badgeText,
            planName: planName, cliSource: cliSource
        )
        // nil whenever the surface served no grants, so a CLI login (which
        // Anthropic currently answers with `ineligible_reason: "surface"`)
        // shows no reset-credit row rather than "0 banked".
        snapshot.resetCreditsAvailable = usage.resetGrants?.resetsAvailable
        snapshot.resetCreditsApplicable = usage.resetGrants?.resetsUsableNow
        // `cedar_ember` grants carry an end for each banked reset. Expand the
        // count so the ticket glyphs line up with their own expiries; a grant
        // that published no end contributes nil, not the reset window's date.
        snapshot.resetCreditExpiries = usage.resetGrants.map { grants in
            Self.resetCreditExpiries(from: grants.grants)
        } ?? []
        snapshot.resetCreditGroups = usage.resetGrants.map { grants in
            Self.resetCreditGroups(from: grants.grants)
        } ?? []
        snapshot.apiCredits = Self.apiCredits(from: usage)
        snapshot.scopedBars = scoped
        snapshot.claudeFiveHourInactive = usage.fiveHourInactive
        return snapshot
    }

    /// The model-scoped weekly windows, from `limits[]` and (when an older
    /// payload still carries it) `seven_day_fable`.
    ///
    /// `percent` is the vendor's own 0…100 figure, so it is divided by 100
    /// directly rather than put through `reading`'s fraction-or-percentage
    /// heuristic: a 1% scoped window must not read as 100%. A row without a
    /// model name cannot be labelled and a row without a percentage has no
    /// reading to draw, so both are skipped — never defaulted to 0 or "Model".
    /// Duplicate rows for one model collapse to one bar, preferring the row the
    /// vendor marked active.
    static func scopedBars(from usage: ClaudeOAuthUsageResponse, now: Date) -> [DualBarMetrics] {
        struct Candidate {
            let name: String
            let fraction: Double
            let reset: Date?
            let isActive: Bool
            let order: Int
        }

        var candidates: [Candidate] = []
        for (index, limit) in usage.limits.enumerated() {
            guard limit.kind == "weekly_scoped",
                  let name = limit.modelName,
                  let percent = limit.percent,
                  percent.isFinite, (0...100).contains(percent)
            else { continue }
            candidates.append(Candidate(
                name: name,
                fraction: percent / 100,
                reset: CLIProxyClient.parseResetDate(limit.resetsAt),
                isActive: limit.isActive == true,
                order: index))
        }
        if let fable = usage.sevenDayFable,
           !candidates.contains(where: { $0.name.caseInsensitiveCompare("Fable") == .orderedSame }),
           let reading = reading(fable) {
            candidates.append(Candidate(
                name: "Fable", fraction: reading.used, reset: reading.reset,
                isActive: false, order: usage.limits.count))
        }

        var chosen: [String: Candidate] = [:]
        for candidate in candidates {
            let key = candidate.name.lowercased()
            if let existing = chosen[key] {
                // Prefer the active row; within that, the first one the
                // vendor published, so the order is stable between polls.
                if candidate.isActive && !existing.isActive { chosen[key] = candidate }
            } else {
                chosen[key] = candidate
            }
        }

        return chosen.values.sorted { $0.order < $1.order }.map { candidate in
            let pace = DualBarMetrics.proRataPace(
                resetsAt: candidate.reset, windowLength: QuotaWindow.week, now: now)
            let resetText = candidate.reset.map {
                "Resets \(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: now))"
            }
            return DualBarMetrics(
                primaryFraction: candidate.fraction,
                expectedPaceFraction: pace,
                label: candidate.name,
                usedText: "\(Int((candidate.fraction * 100).rounded()))% used",
                resetText: resetText,
                resetsAt: candidate.reset,
                windowLength: QuotaWindow.week
            )
        }
    }

    /// The grant figure this response published, in the form the hourly cache
    /// carries between plain reads.
    static func grantReading(from usage: ClaudeOAuthUsageResponse) -> ClaudeGrantReading {
        ClaudeGrantReading(
            available: usage.resetGrants?.resetsAvailable,
            applicable: usage.resetGrants?.resetsUsableNow,
            expiries: usage.resetGrants.map { resetCreditExpiries(from: $0.grants) } ?? [],
            groups: usage.resetGrants.map { resetCreditGroups(from: $0.grants) } ?? [])
    }

    /// Re-applies the last published grant figure to a plain read, which
    /// carries every quota window but no `cedar_ember` block. It only changes
    /// the reset-credit fields; no quota figure is touched.
    static func applying(_ reading: ClaudeGrantReading, to snapshot: QuotaSnapshot) -> QuotaSnapshot {
        var updated = snapshot
        updated.resetCreditsAvailable = reading.available
        // `usable_now` is the vendor's present-tense verdict, and this plain
        // poll did not measure it. The banked count and the published expiries
        // are facts from the last grant read; "redeemable now" is not.
        updated.resetCreditsApplicable = nil
        updated.resetCreditExpiries = reading.expiries
        updated.resetCreditGroups = reading.groups
        updated.auxiliaryInfo = auxiliaryInfo(banked: reading.available, applicable: nil)
        return updated
    }

    /// Selects up to the display cap, with earliest expiry first and vendor
    /// order preserved for grants with the same expiry. Missing dates sort last.
    private static func resetCreditExpiries(from grants: [ClaudeOAuthUsageResponse.ResetGrant]) -> [Date?] {
        let ordered = grants.enumerated().map {
            (index: $0.offset, grant: $0.element, expiry: CLIProxyClient.parseResetDate($0.element.endsAt))
        }.sorted { lhs, rhs in
            switch (lhs.expiry, rhs.expiry) {
            case let (left?, right?) where left != right:
                left < right
            case (_?, nil):
                true
            case (nil, _?):
                false
            default:
                lhs.index < rhs.index
            }
        }

        var expiries: [Date?] = []
        for item in ordered {
            guard let left = item.grant.resetsLeft, left > 0,
                  expiries.count < ResetCreditTicketLimit.maxCount
            else { continue }
            let count = min(left, ResetCreditTicketLimit.maxCount - expiries.count)
            expiries.append(contentsOf: Array(repeating: item.expiry, count: count))
        }
        return expiries
    }

    /// Splits the same grants by the allowance they reset. The plan group is
    /// first because it belongs to the Claude Code row; a model group follows
    /// and is drawn under that model's scoped window.
    ///
    /// Every grant must publish its count, exactly as the flat total requires:
    /// one missing `resets_left` makes the split unknowable, and a made-up
    /// group would put tickets under the wrong allowance.
    static func resetCreditGroups(
        from grants: [ClaudeOAuthUsageResponse.ResetGrant]
    ) -> [ResetCreditGroup] {
        guard !grants.isEmpty, grants.allSatisfy({ $0.resetsLeft != nil }) else { return [] }

        return Dictionary(grouping: grants, by: \.creditScope)
            .map { scope, scopeGrants in
                let total = scopeGrants.reduce(0) { $0 + ($1.resetsLeft ?? 0) }
                return ResetCreditGroup(scope: scope, count: total,
                                        expiries: resetCreditExpiries(from: scopeGrants))
            }
            .filter { $0.count > 0 }
            .sorted { lhs, rhs in
                if lhs.scope.isPlan != rhs.scope.isPlan { return lhs.scope.isPlan }
                return lhs.scope.displayName.localizedCaseInsensitiveCompare(rhs.scope.displayName)
                    == .orderedAscending
            }
    }

    /// The prepaid API credits this endpoint published alongside the quota, as
    /// their own entries — never folded into the quota above.
    ///
    /// Two pools can arrive at once, and they are different money: the monthly
    /// extra-usage allowance (`spend` or the older `extra_usage`) and the promo
    /// / cloud-session credit (`iguana_necktie`). Each is drawn separately
    /// because each has its own limit and its own expiry rule, and each entry
    /// names the block it was actually read from rather than assuming the newer
    /// one won.
    ///
    /// An entry needs a published **limit**: it is the only figure that makes a
    /// balance a balance rather than a spend figure wearing a balance label,
    /// which is the wrong-label defect this codebase already shipped once. So a
    /// pool with no limit yields no entry — nothing is inferred from `used`
    /// alone. A pool that published a limit and has spent past it is a
    /// different case, and a measured one: its limit and used figures are both
    /// present, so its remaining headroom is a real zero and the entry says so.
    /// The account with none of its allowance left is the one most worth
    /// showing, and absence of the figure is kept for the payload that withheld
    /// it.
    static func apiCredits(from usage: ClaudeOAuthUsageResponse) -> [APICreditEntry] {
        var entries: [APICreditEntry] = []

        if let credit = usage.monthlyCredit, let limit = credit.limit {
            // `remaining` is nil only when the pool is over its limit: the
            // payload's own limit and used figures are both present and their
            // difference is a real zero rather than a missing reading.
            let remaining = credit.remaining ?? 0
            entries.append(APICreditEntry(
                id: "claude.extra-usage",
                vendorId: .claude,
                label: "Extra usage",
                metric: .currency(balance: remaining, limit: limit, spent: nil,
                                  currencyCode: credit.currencyCode),
                currencyBasis: .prepaidCredit,
                detail: "\(money(limit, credit.currencyCode)) monthly limit",
                source: "OAuth usage payload · \(credit.source.rawValue)"
            ))
        }

        // The promo credit states its own remaining figure; falling back to
        // `limit - used` covers a payload that withheld only the total, and
        // yields nothing when it withheld enough that neither can be known.
        // A figure the payload did publish is taken only when it cannot be
        // negative: `-3` of a promo credit is not money that is left, and
        // printing it under a balance label is the mislabelled figure this
        // function already refuses the derived way below zero. The two agree.
        if let promo = usage.promoCredit {
            let derived = promo.limitDollars.flatMap { limit in
                promo.usedDollars.flatMap { used in limit >= used ? limit - used : nil }
            }
            let published = promo.remainingDollars.flatMap { $0 >= 0 ? $0 : nil }
            if let remaining = published ?? derived {
                entries.append(APICreditEntry(
                    id: "claude.promo-credit",
                    vendorId: .claude,
                    label: "Promo credit",
                    metric: .currency(balance: remaining, limit: promo.limitDollars, spent: nil,
                                      currencyCode: "USD"),
                    currencyBasis: .prepaidCredit,
                    detail: promo.resetsAt
                        .flatMap(CLIProxyClient.parseResetDate)
                        .map { "Subscription month ends \(Self.shortDate($0))" } ?? "Cloud-session credit",
                    source: "OAuth usage payload · iguana_necktie",
                    monthlyPeriodEnd: promo.resetsAt.flatMap(CLIProxyClient.parseResetDate)
                ))
            }
        }

        return entries
    }

    /// A money figure for a caption, in the vendor's own currency. Routed
    /// through `MoneyText` so the vendor's own note ("$200.00 monthly limit")
    /// and the figure drawn beside it ("$179.50") are chosen by one rule —
    /// `NumberFormatter` consulted the process locale, which made a card say
    /// "USD 179.50" above a note that said "$200.00".
    static func money(_ amount: Decimal, _ currencyCode: String) -> String {
        MoneyText.format(amount, code: currencyCode)
    }

    /// An absolute date, so an expiry never reads as a countdown to a refill.
    static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    /// The row caption, with the banked-reset count appended when Anthropic
    /// published one. Mirrors the OpenAI row so the two read the same way.
    static func auxiliaryInfo(grants: ClaudeOAuthUsageResponse.ResetGrants?) -> String {
        auxiliaryInfo(banked: grants?.resetsAvailable, applicable: grants?.resetsUsableNow)
    }

    static func auxiliaryInfo(banked: Int?, applicable: Int?) -> String {
        var info = "Live Claude subscription quota"
        guard let banked, banked > 0 else { return info }
        info += " · \(banked) reset credit\(banked == 1 ? "" : "s") banked"
        if let usable = applicable, usable > 0 {
            info += " · \(usable) redeemable now"
        }
        return info
    }

    /// A stable, non-secret key for one credential's hourly grant clock. The
    /// token itself is never stored or logged.
    static func grantKey(for token: String) -> String {
        Data(SHA256.hash(data: Data(token.utf8))).base64EncodedString()
    }

    struct Reading { let used: Double; let reset: Date? }

    /// The API has reported utilization both as a 0…1 fraction and as a
    /// percentage. Accept either rather than discarding a real reading.
    private static func reading(_ window: ClaudeOAuthUsageResponse.Window) -> Reading? {
        let used = window.utilization > 1 ? window.utilization / 100 : window.utilization
        guard (0...1).contains(used) else { return nil }
        return Reading(used: used, reset: CLIProxyClient.parseResetDate(window.resetsAt))
    }

    /// `window` is the length Anthropic meters this reading over. It turns the
    /// reset time into the pro-rata pace marker — the share of the allowance
    /// that should be spent by now. Without it the bar drew a fixed marker that
    /// described no window at all.
    private func row(_ reading: Reading, label: String, window: TimeInterval, now: Date = Date()) -> DualBarMetrics {
        let expectedPace: Double?
        let resetText: String?
        if let reset = reading.reset {
            expectedPace = DualBarMetrics.proRataPace(resetsAt: reset, windowLength: window, now: now)
            resetText = "Resets \(RelativeDateTimeFormatter().localizedString(for: reset, relativeTo: now))"
        } else {
            expectedPace = nil
            resetText = nil
        }
        return DualBarMetrics(primaryFraction: reading.used,
                       expectedPaceFraction: expectedPace,
                       label: label,
                       usedText: "\(Int((reading.used * 100).rounded()))% used",
                       resetText: resetText,
                       resetsAt: reading.reset, windowLength: window)
    }
}

/// How often each credential may ask the usage endpoint for its banked-reset
/// block.
///
/// Anthropic throttles the `?cedar_ember=1` variant when it is polled, and a
/// 429 on it would otherwise mark the whole quota row rate-limited. The plain
/// usage read carries every window and is safe on the normal poll cadence, so
/// grants are asked for at most once an hour and a failed attempt waits an hour
/// before trying again. In-memory only, keyed by a hash of the credential (or
/// by the proxy URL); neither the token nor the key is ever persisted or
/// logged.
public actor ClaudeGrantSchedule {
    static let shared = ClaudeGrantSchedule()
    static let interval: TimeInterval = 3600
    private var lastRequested: [String: Date] = [:]
    private var retryNotBefore: [String: Date] = [:]
    private var readings: [String: ClaudeGrantReading] = [:]

    public init() {}

    func shouldRequest(key: String, now: Date) -> Bool {
        if let until = retryNotBefore[key], now < until { return false }
        guard let last = lastRequested[key] else { return true }
        return now.timeIntervalSince(last) >= Self.interval
    }

    func record(key: String, now: Date, served: Bool) {
        lastRequested[key] = now
        retryNotBefore[key] = served ? nil : now.addingTimeInterval(Self.interval)
    }

    /// The figure the last successful grant read published, if any. Plain
    /// reads carry no `cedar_ember` block, so without this the tickets would
    /// vanish on every poll between the hourly grant reads.
    func cachedReading(key: String) -> ClaudeGrantReading? {
        readings[key]
    }

    func recordReading(key: String, reading: ClaudeGrantReading) {
        readings[key] = reading
    }
}

/// One grant block as the vendor published it: the counts and the expiries
/// aligned with them. Nil counts mean the response published no figure — never
/// zero — and are carried as such.
public struct ClaudeGrantReading: Sendable, Equatable {
    public let available: Int?
    public let applicable: Int?
    public let expiries: [Date?]
    /// The per-scope split the same read published. Empty for an older cached
    /// reading or a payload with no banked grants, in which case the row draws
    /// the flat strip rather than inventing a scope.
    public let groups: [ResetCreditGroup]

    public init(available: Int?, applicable: Int?, expiries: [Date?],
                groups: [ResetCreditGroup] = []) {
        self.available = available
        self.applicable = applicable
        self.expiries = expiries
        self.groups = groups
    }
}

/// A relayed throttle belongs to the proxy credential even when the direct
/// credential succeeds. In-memory only, with one configured proxy retained;
/// neither configuration nor credentials are written to logs or preferences.
public actor ClaudeProxyBackoff {
    static let shared = ClaudeProxyBackoff()
    private var waits: [String: Date] = [:]
    private var directWaits: [String: Date] = [:]

    public init() {}

    private func key(config: CLIProxyConfig, account: String?) -> String {
        ClaudeAccount.digest(config.url.absoluteString + "|" + config.managementKey + "|" + (account ?? "legacy"))
    }

    func retryAfter(config: CLIProxyConfig, account: String? = nil, now: Date) -> Date? {
        guard let until = waits[key(config: config, account: account)], now < until else { return nil }
        return until
    }

    func directRetryAfter(token: String, now: Date) -> Date? {
        guard let directUntil = directWaits[ClaudeAccount.digest(token)], now < directUntil else { return nil }
        return directUntil
    }

    func recordDirect(_ reason: UnavailableReason?, token: String) {
        let digest = ClaudeAccount.digest(token)
        if case .rateLimited(let retryAfter)? = reason {
            if let retryAfter { directWaits[digest] = max(directWaits[digest] ?? retryAfter, retryAfter) }
        } else if reason == nil {
            directWaits[digest] = nil
        }
    }

    func record(_ reason: UnavailableReason?, config: CLIProxyConfig, account: String? = nil) {
        let key = key(config: config, account: account)
        if case .rateLimited(let retryAfter)? = reason {
            if let retryAfter { waits[key] = max(waits[key] ?? retryAfter, retryAfter) }
        } else if reason == nil {
            // Only a success retracts a throttle. A failed manual probe does
            // not give the automatic poll permission to ignore Retry-After.
            waits[key] = nil
        }
    }
}
