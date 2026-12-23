import SwiftUI
import QuotaBarCore

/// OpenCode Go accounts, each read with its own API key.
///
/// Every edit is applied to the stored list (`OpenCodeGoWorkspaceStore.update`)
/// rather than to this view's copy, and the store's own post is what makes the
/// app poll again. A key is written to the Keychain and never read back into a
/// field.
struct OpenCodeGoAccountsSection: View {
    let store: QuotaStore?
    /// False in the render harness, which must not read a Keychain item.
    let readsCredentials: Bool
    /// Exercises a key against OpenCode and says what happened.
    let verify: @MainActor (String) async -> String

    /// One width for the controls after a field, so every field ends together.
    private static let controlsWidth: CGFloat = 112

    @State private var accounts = OpenCodeGoWorkspaceStore.resolved()
    /// Whether each account has a saved key, by credential label. Absent when
    /// the vault cannot say, which is not the same as "no key".
    @State private var hasKey: [String: Bool] = [:]
    @State private var draftNames: [String: String] = [:]
    @State private var draftKeys: [String: String] = [:]
    @State private var status: [String: String] = [:]
    /// One key change at a time across the section, so two saves of the same key
    /// cannot both pass the duplicate check.
    @State private var isSaving = false
    @State private var newName = ""
    @State private var newKey = ""
    @State private var addStatus: String?
    @State private var removing: OpenCodeGoWorkspace?

    var body: some View {
        Section {
            ForEach(accounts) { account in row(account) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("Account name", text: $newName, prompt: Text("Account name"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    SecureField("API key for the new account", text: $newKey, prompt: Text("API key"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    Button("Add account") { Task { await add() } }
                        .disabled(isSaving || newName.trimmed.isEmpty || newKey.trimmed.isEmpty)
                        .frame(width: Self.controlsWidth, alignment: .trailing)
                }
                if let addStatus { caption(addStatus) }
            }
        } header: {
            Text("Accounts")
        } footer: {
            Text("Each account is its own OpenCode Go subscription with its own API key and its own row. Add a new account for a new subscription; replacing a key continues that account's history. Keys are saved in your Keychain and never shown again.")
                .font(.caption)
                .foregroundStyle(Theme.systemSecondaryText)
        }
        .onAppear(perform: reload)
        .onDisappear(perform: commitNames)
        .onReceive(NotificationCenter.default.publisher(
            for: .frugalbarProviderPreferencesDidChange, object: OpenCodeGoWorkspaceStore.changeSender
        ).receive(on: RunLoop.main)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: KeychainVault.statusDidChangeNotification)
            .receive(on: RunLoop.main)) { _ in reload() }
        .alert("Remove \(removing?.name ?? "account")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { account in
            Button("Cancel", role: .cancel) {}
            Button("Remove account", role: .destructive) { Task { await remove(account) } }
        } message: { _ in
            Text("This deletes its API key from your Keychain. Recorded history stays on this Mac.")
        }
    }

    private func row(_ account: OpenCodeGoWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Name", text: Binding(
                    get: { draftNames[account.id] ?? account.name },
                    set: { draftNames[account.id] = $0 }
                ))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Name of \(account.name)")
                .onSubmit(commitNames)
                HStack(spacing: 8) {
                    ServiceOrderButtons(
                        title: account.name, canMoveUp: accounts.first?.id != account.id,
                        canMoveDown: accounts.last?.id != account.id
                    ) { offset in
                        OpenCodeGoWorkspaceStore.update {
                            $0 = OpenCodeGoWorkspaceStore.moved($0, id: account.id, by: offset)
                        }
                    }
                    Button(role: .destructive) { removing = account } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .disabled(isSaving)
                        .help("Remove account")
                        .accessibilityLabel("Remove \(account.name)")
                    Toggle("Monitor \(account.name)", isOn: Binding(
                        get: { account.isEnabled }, set: { setEnabled($0, account) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .frame(width: Self.controlsWidth, alignment: .trailing)
            }
            HStack(spacing: 8) {
                SecureField("API key for \(account.name)", text: Binding(
                    get: { draftKeys[account.id] ?? "" }, set: { draftKeys[account.id] = $0 }
                ), prompt: Text(hasKey[account.credentialLabel] == true
                    ? "•••••••• saved. Type to replace" : "API key"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                Button("Save key") { Task { await saveKey(for: account) } }
                    .disabled(isSaving || (draftKeys[account.id] ?? "").trimmed.isEmpty)
                    .frame(width: Self.controlsWidth, alignment: .trailing)
            }
            if account.id == OpenCodeGoWorkspaceStore.legacyID {
                caption("Also uses this Mac's OpenCode CLI login when CLI discovery is on.")
            }
            if let message = status[account.id] {
                caption(message)
            } else if !account.isEnabled {
                caption("Not monitored")
            } else if let snapshot = store?.snapshots.first(where: { $0.id == account.instanceID }) {
                ConnectionStatusLine(status: ProviderConnectionPresentation.status(for: snapshot, now: Date()))
            } else if hasKey[account.credentialLabel] == false {
                caption("No API key saved")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.systemSecondaryText)
    }

    // MARK: - Edits

    private func reload() {
        accounts = OpenCodeGoWorkspaceStore.resolved()
        guard readsCredentials else { return }
        let vault = KeychainVault.shared.cachedSnapshot(namespace: .keys, accounts: accounts.map(\.credentialLabel))
        hasKey = accounts.reduce(into: [:]) { found, account in
            let label = account.credentialLabel
            if let value = SettingsVaultReload.freshValue(label: label, cached: vault.values[label], in: vault.status) {
                found[label] = !value.isEmpty
            }
        }
    }

    /// Writes names typed but not submitted, and nothing when none changed, so
    /// leaving the pane does not start a refresh.
    private func commitNames() {
        let drafts = draftNames.mapValues(\.trimmed).filter { !$0.value.isEmpty }
        draftNames = [:]
        let stored = OpenCodeGoWorkspaceStore.resolved()
        guard stored.contains(where: { account in drafts[account.id].map { $0 != account.name } ?? false })
        else { return }
        OpenCodeGoWorkspaceStore.update { list in
            for index in list.indices {
                if let name = drafts[list[index].id] { list[index].name = name }
            }
        }
    }

    private func setEnabled(_ isEnabled: Bool, _ account: OpenCodeGoWorkspace) {
        status[account.id] = nil
        OpenCodeGoWorkspaceStore.update { list in
            if let index = list.firstIndex(where: { $0.id == account.id }) { list[index].isEnabled = isEnabled }
        }
        guard !isEnabled else { return }
        Task {
            // Switched straight back on: its new reading is wanted.
            let isOn = OpenCodeGoWorkspaceStore.resolved().contains { $0.id == account.id && $0.isEnabled }
            if !isOn { await forget(account) }
        }
    }

    /// Drops the account's reading, and the result of any poll already running,
    /// so neither is drawn or recorded after the change that prompted this.
    private func forget(_ account: OpenCodeGoWorkspace) async {
        await store?.forgetReadings(for: [account.instanceID])
    }

    /// Saves `key` for `account`, or says why not. The caller holds `isSaving`.
    ///
    /// The account's reading is forgotten only once the key is known to be
    /// wanted, and before the write, so a poll already running with the old key
    /// cannot record its answer while the new one is being saved.
    private func write(_ key: String, for account: OpenCodeGoWorkspace) async -> String? {
        // A vault that has not been read, or has items still to migrate, looks
        // like one without those keys, and the duplicate check would pass them.
        let vault = KeychainVault.shared.statusSnapshot()
        if vault.needsUnlock || (vault.state != .loaded && vault.state != .empty) {
            _ = await KeychainVault.shared.unlock()
        }
        let list = OpenCodeGoWorkspaceStore.resolved()
        let saved = KeychainVault.shared.cachedSnapshot(namespace: .keys, accounts: list.map(\.credentialLabel))
        if let owner = OpenCodeGoWorkspaceStore.owner(ofKey: key, among: list, keys: saved.values,
                                                     excluding: account.id) {
            return "That key is already saved for \(owner.name)."
        }
        await forget(account)
        do {
            try await SettingsView.runKeychainOffMainActor {
                try OpenCodeGoWorkspaceStore.setCredential(key, for: account)
            }
            return nil
        } catch {
            return SettingsView.keychainAdvice(for: error)
        }
    }

    private func add() async {
        let name = newName.trimmed, key = newKey.trimmed
        guard !isSaving, !name.isEmpty, !key.isEmpty else { return }
        let account = OpenCodeGoWorkspace(name: name)
        isSaving = true
        // The key first: an account listed before its key is saved would be
        // polled once and draw "Not configured".
        addStatus = await write(key, for: account)
        if addStatus == nil {
            OpenCodeGoWorkspaceStore.update { $0.append(account) }
            newName = ""
            newKey = ""
        }
        isSaving = false
        if addStatus == nil { await check(key, for: account.id) }
    }

    /// Saves a key and monitors its account. The old key's reading may belong
    /// to another subscription, so it is forgotten after the write as well as
    /// before it, for a poll that started in between.
    private func saveKey(for account: OpenCodeGoWorkspace) async {
        let key = (draftKeys[account.id] ?? "").trimmed
        guard !isSaving, !key.isEmpty else { return }
        isSaving = true
        let failure = await write(key, for: account)
        if failure == nil {
            draftKeys[account.id] = nil
            await forget(account)
            setEnabled(true, account)
        }
        isSaving = false
        if let failure {
            status[account.id] = failure
            // The old key still stands. If the Keychain refused the new one,
            // its reading is already gone: read it again rather than leave a gap.
            await store?.applyProviderPreferences()
        } else {
            await check(key, for: account.id)
        }
    }

    private func check(_ key: String, for id: String) async {
        status[id] = "Checking key…"
        status[id] = await verify(key)
    }

    /// Deletes the key before the row. A row dropped while its key could not
    /// be deleted would leave a secret behind with nothing on screen to retry.
    private func remove(_ account: OpenCodeGoWorkspace) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await SettingsView.runKeychainOffMainActor {
                try OpenCodeGoWorkspaceStore.deleteCredential(for: account)
            }
        } catch {
            status[account.id] = "Not removed. Its key could not be deleted: \(SettingsView.keychainAdvice(for: error))"
            return
        }
        draftNames[account.id] = nil
        draftKeys[account.id] = nil
        status[account.id] = nil
        OpenCodeGoWorkspaceStore.update { $0.removeAll { $0.id == account.id } }
        await forget(account)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
