import SwiftUI
import QuotaBarCore

/// Edits safe display names for accounts the core already discovered.
struct ClaudeAccountSettingsView: View {
    @State private var accounts: [ClaudeAccount]

    private let load: (() -> [ClaudeAccount])?
    private let saveNickname: (String, String) -> Void

    init(
        accounts: [ClaudeAccount] = ClaudeAccountStore.all(),
        load: (() -> [ClaudeAccount])? = { ClaudeAccountStore.all() },
        saveNickname: @escaping (String, String) -> Void = { name, id in
            ClaudeAccountStore.setNickname(name, for: id)
        }
    ) {
        _accounts = State(initialValue: accounts)
        self.load = load
        self.saveNickname = saveNickname
    }

    var body: some View {
        Section {
            if accounts.isEmpty {
                Text("No Claude accounts discovered yet. Enable CLI discovery for this Mac's Claude Code login, or configure your existing CLI Proxy hub. Refresh Claude to discover its enabled accounts.")
                    .font(.caption)
                    .foregroundStyle(Theme.systemSecondaryText)
            }
            ForEach(accounts) { account in
                ClaudeAccountNicknameView(account: account) { name in
                    saveNickname(name, account.id)
                }
            }
            Button("Refresh accounts") {
                NotificationCenter.default.post(name: .frugalbarProviderPreferencesDidChange, object: nil)
            }
        } header: {
            Text("Claude accounts")
        } footer: {
            Text("Sign in to Claude Code with CLI discovery enabled on this Mac or add an account to CLI Proxy, then refresh. Hiding stops quota checks and keeps your login and history.")
                .font(.caption).foregroundStyle(Theme.systemSecondaryText)
        }
        .onReceive(NotificationCenter.default.publisher(for: .frugalbarAccountInventoryChanged)
            .receive(on: RunLoop.main)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .frugalbarProviderPreferencesDidChange)) { _ in reload() }
    }

    private func reload() {
        guard let load else { return }
        accounts = load()
    }
}

private struct ClaudeAccountNicknameView: View {
    let account: ClaudeAccount
    let save: (String) -> Void
    @State private var nickname = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(account.fallbackName == "Account \(account.badge)"
                ? account.fallbackName : "Account \(account.badge) · \(account.fallbackName)")
            HStack {
                Text(account.sourceLabel).font(.caption).foregroundStyle(Theme.systemSecondaryText)
                Spacer()
                AccountVisibilityButton(id: account.id, aliases: account.historyAliases, name: account.name)
            }
            HStack {
                TextField("Nickname for account \(account.badge)", text: $nickname,
                          prompt: Text(account.fallbackName))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { save(nickname) }
                Button("Save nickname") { save(nickname) }
                    .accessibilityLabel("Save nickname for account \(account.badge)")
            }
        }
        .onAppear { nickname = account.nickname ?? "" }
        .onChange(of: account.nickname) { _, value in nickname = value ?? "" }
    }
}
