import Foundation
import Testing
@testable import QuotaBarCore

/// Standalone OpenCode Go accounts, each with its own API key, read beside the
/// OpenCode Console sign-in rather than instead of it.
@Suite("OpenCode Go accounts with their own key")
struct OpenCodeGoAccountsTests {
    private let alpha = OpenCodeGoWorkspace(id: "accounts-test-alpha", name: "Alpha")
    private let beta = OpenCodeGoWorkspace(id: "accounts-test-beta", name: "Beta")

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "opencode-go-accounts-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func signedIn() throws -> GoWorkspaceAccountSettings {
        var settings = GoWorkspaceAccountSettings()
        let connected = settings.connect(
            .openCode,
            verification: .workspaces([.init(
                workspace: .init(id: "org_a", name: "Alpha"),
                usage: .measured([.init(label: "5H", fraction: 0.3, resetsAt: nil, isBlocked: false)]))]),
            requirements: .init(openCodeCount: 0, openDesignCount: 0, openDesignIDs: []))
        try #require(connected)
        return settings
    }

    // MARK: - Polling

    @Test("keyed accounts are polled beside the sign-in's workspaces and survive its disconnect")
    func keyedAccountsStayBesideSignIn() async {
        let source = SignInSource(ids: ["opencode-go:signed-in"])
        let accounts = [alpha, beta]
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120, minPollInterval: 0),
            providerFactory: { accounts.map { OpenCodeGoProvider(workspace: $0) } },
            goAccountDiscovery: { _, _, _ in await source.providers() })

        let both = await manager.forceRefresh()
        #expect(Set(both.keys) == ["opencode-go:signed-in", alpha.instanceID, beta.instanceID])

        await source.set([])
        let disconnected = await manager.forceRefresh()
        #expect(Set(disconnected.keys) == [alpha.instanceID, beta.instanceID])
    }

    @Test("forgetting the sign-in's rows leaves every keyed account's reading alone")
    func forgettingSignInKeepsKeyedAccounts() async throws {
        let settings = try signedIn()
        let row = GoWorkspaceAccount.openCode.seriesID(for: .init(id: "org_a", name: "Alpha"))
        #expect(settings.seriesIDs(for: .openCode) == [row])
        #expect(settings.seriesIDs(for: .openDesign).isEmpty)
        // A disconnected sign-in still names the rows it used to own.
        var disconnected = settings
        disconnected.disconnect(.openCode)
        #expect(disconnected.seriesIDs(for: .openCode) == [row])

        let source = SignInSource(ids: [row])
        let account = alpha
        let manager = QuotaManager(
            cachePolicy: CachePolicy(cacheTTL: 0, backgroundRefreshInterval: 120, minPollInterval: 0),
            providerFactory: { [OpenCodeGoProvider(workspace: account)] },
            goAccountDiscovery: { _, _, _ in await source.providers() })
        _ = await manager.forceRefresh()
        #expect(Set(await manager.cachedSnapshots().keys) == [row, alpha.instanceID])

        await manager.forgetReadings(for: settings.seriesIDs(for: .openCode))
        #expect(Set(await manager.cachedSnapshots().keys) == [alpha.instanceID])
    }

    // MARK: - Hand-over

    @Test("entries the sign-in replaced are switched off once, and one switched back on stays on")
    func supersededEntriesRetireOnce() throws {
        let settings = try signedIn()
        try withDefaults { defaults in
            OpenCodeGoWorkspaceStore.set([alpha, beta], in: defaults)

            #expect(OpenCodeGoWorkspaceStore.retireSuperseded(by: settings, in: defaults))
            let retired = OpenCodeGoWorkspaceStore.all(in: defaults)
            // Nothing is dropped: the id is what the key and history hang off.
            #expect(retired.map(\.id) == [alpha.id, beta.id])
            #expect(retired.map(\.name) == ["Alpha", "Beta"])
            #expect(retired.allSatisfy { !$0.isEnabled })

            OpenCodeGoWorkspaceStore.update(in: defaults) { $0[0].isEnabled = true }
            #expect(!OpenCodeGoWorkspaceStore.retireSuperseded(by: settings, in: defaults))
            #expect(OpenCodeGoWorkspaceStore.all(in: defaults).map(\.isEnabled) == [true, false])
        }
    }

    @Test("connecting the sign-in after the first launch never switches a keyed account off")
    func laterSignInLeavesAccountsOn() throws {
        let settings = try signedIn()
        try withDefaults { defaults in
            OpenCodeGoWorkspaceStore.set([alpha], in: defaults)
            #expect(!OpenCodeGoWorkspaceStore.retireSuperseded(by: GoWorkspaceAccountSettings(), in: defaults))
            #expect(!OpenCodeGoWorkspaceStore.retireSuperseded(by: settings, in: defaults))
            #expect(OpenCodeGoWorkspaceStore.all(in: defaults).map(\.isEnabled) == [true])
        }
    }

    // MARK: - Editing

    @Test("adding an account edits the stored list and keeps every existing account")
    func addKeepsExistingAccounts() throws {
        try withDefaults { defaults in
            OpenCodeGoWorkspaceStore.set([alpha], in: defaults)
            OpenCodeGoWorkspaceStore.update(in: defaults) { $0.append(beta) }
            #expect(OpenCodeGoWorkspaceStore.all(in: defaults) == [alpha, beta])
        }
    }

    @Test("a key already saved for another account is found, and an account may keep its own")
    func duplicateKeyIsFound() {
        let keys = [alpha.credentialLabel: "key-a", beta.credentialLabel: "key-b"]
        let list = [alpha, beta]
        #expect(OpenCodeGoWorkspaceStore.owner(ofKey: "key-b", among: list, keys: keys) == beta)
        #expect(OpenCodeGoWorkspaceStore.owner(ofKey: "key-b", among: list, keys: keys, excluding: beta.id) == nil)
        #expect(OpenCodeGoWorkspaceStore.owner(ofKey: "key-c", among: list, keys: keys) == nil)
        #expect(OpenCodeGoWorkspaceStore.owner(ofKey: "", among: list, keys: [alpha.credentialLabel: ""]) == nil)
    }

    private actor SignInSource {
        private var ids: [String]
        init(ids: [String]) { self.ids = ids }
        func set(_ ids: [String]) { self.ids = ids }
        func providers() -> [VendorIdentifier: [any QuotaProvider]] {
            [.opencode: ids.map { SignedInWorkspace(instanceID: $0) }]
        }
    }

    private struct SignedInWorkspace: QuotaProvider {
        let instanceID: String
        let vendorId: VendorIdentifier = .opencode
        let displayName = "Signed in"
        let category: MetricCategory = .aiSubscriptions
        func fetchSnapshot() async throws -> QuotaSnapshot { unavailable(.badResponse) }
    }
}
