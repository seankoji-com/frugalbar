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
    @State private var busy: Set<String> = []
    @State private var newName = ""
    @State private var newKey = ""
    @State private var addStatus: String?
    @State private var isAdding = false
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
                        .disabled(isAdding || newName.trimmed.isEmpty || newKey.trimmed.isEmpty)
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
                        .disabled(busy.contains(account.id))
                        .help("Remove account")
                        .accessibilityLabel("Remove \(account.name)")
                    Toggle("Monitor \(account.name)", isOn: Binding(
                        get: { account.isEnabled }, set: { setEnabled($0, account.id) }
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
                    .disabled(busy.contains(account.id) || (draftKeys[account.id] ?? "").trimmed.isEmpty)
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

    private func setEnabled(_ isEnabled: Bool, _ id: String) {
        status[id] = nil
        OpenCodeGoWorkspaceStore.update { list in
            if let index = list.firstIndex(where: { $0.id == id }) { list[index].isEnabled = isEnabled }
        }
    }

    /// The saved account already using this key, read from the vault's cache.
    private func owner(ofKey key: String, excluding id: String? = nil) -> OpenCodeGoWorkspace? {
        let list = OpenCodeGoWorkspaceStore.resolved()
        let saved = KeychainVault.shared.cachedSnapshot(namespace: .keys, accounts: list.map(\.credentialLabel))
        return OpenCodeGoWorkspaceStore.owner(ofKey: key, among: list, keys: saved.values, excluding: id)
    }

    private func add() async {
        let name = newName.trimmed, key = newKey.trimmed
        guard !isAdding, !name.isEmpty, !key.isEmpty else { return }
        if let owner = owner(ofKey: key) {
            addStatus = "That key is already saved for \(owner.name)."
            return
        }
        isAdding = true
        defer { isAdding = false }
        let account = OpenCodeGoWorkspace(name: name)
        do {
            // The key first: an account listed before its key is saved would
            // be polled once and draw "Not configured".
            try await SettingsView.runKeychainOffMainActor {
                try OpenCodeGoWorkspaceStore.setCredential(key, for: account)
            }
        } catch {
            addStatus = SettingsView.keychainAdvice(for: error)
            return
        }
        OpenCodeGoWorkspaceStore.update { $0.append(account) }
        newName = ""
        newKey = ""
        addStatus = nil
        await check(key, for: account.id)
    }

    /// Saves a key and monitors its account. The cached reading belongs to the
    /// old key's subscription, so it is dropped before the next poll.
    private func saveKey(for account: OpenCodeGoWorkspace) async {
        let key = (draftKeys[account.id] ?? "").trimmed
        guard !busy.contains(account.id), !key.isEmpty else { return }
        if let owner = owner(ofKey: key, excluding: account.id) {
            status[account.id] = "That key is already saved for \(owner.name)."
            return
        }
        busy.insert(account.id)
        defer { busy.remove(account.id) }
        do {
            try await SettingsView.runKeychainOffMainActor {
                try OpenCodeGoWorkspaceStore.setCredential(key, for: account)
            }
        } catch {
            status[account.id] = SettingsView.keychainAdvice(for: error)
            return
        }
        draftKeys[account.id] = nil
        await store?.forgetReadings(for: [account.instanceID])
        setEnabled(true, account.id)
        await check(key, for: account.id)
    }

    private func check(_ key: String, for id: String) async {
        status[id] = "Checking key…"
        status[id] = await verify(key)
    }

    /// Deletes the key before the row. A row dropped while its key could not
    /// be deleted would leave a secret behind with nothing on screen to retry.
    private func remove(_ account: OpenCodeGoWorkspace) async {
        guard !busy.contains(account.id) else { return }
        busy.insert(account.id)
        defer { busy.remove(account.id) }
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
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
