import SwiftUI
import QuotaBarCore

struct AccountVisibilityButton: View {
    let id: String
    var aliases: [String] = []
    let name: String
    var defaults = CredentialStore.preferences
    @State private var hiddenIDs: Set<String>?

    var body: some View {
        let hidden = hiddenIDs ?? AccountVisibility.hidden(in: defaults)
        let isHidden = hidden.contains(id) || !hidden.isDisjoint(with: aliases)
        Button(isHidden ? "Restore" : "Hide") {
            AccountVisibility.setHidden(!isHidden, id: id, aliases: aliases, in: defaults)
            hiddenIDs = AccountVisibility.hidden(in: defaults)
        }
        .accessibilityLabel((isHidden ? "Restore " : "Hide ") + name)
        .help("Hiding stops quota checks and removes the row. Your login and history stay intact.")
        .onReceive(NotificationCenter.default.publisher(for: .frugalbarProviderPreferencesDidChange)
            .receive(on: RunLoop.main)) { _ in hiddenIDs = AccountVisibility.hidden(in: defaults) }
    }
}

struct CodexSourcesView: View {
    let current: String?
    var defaults = CredentialStore.preferences
    @State private var inventory: [CodexSource]?
    var body: some View {
        Section("Codex accounts") {
            ForEach(inventory ?? CodexSource.all(in: defaults)) { source in
                HStack {
                    Text(source.label)
                    if source.id == current { Text("In use").font(.caption).foregroundStyle(Theme.systemSecondaryText) }
                    Spacer()
                    AccountVisibilityButton(id: source.id, name: source.label, defaults: defaults)
                }
            }
            Text("Sign in to Codex on this Mac with CLI discovery enabled, or add an account to CLI Proxy. Refresh to find accounts. ChatGPT shows the first visible proxy account and falls back to this Mac. Hiding keeps your login and history.")
                .font(.caption).foregroundStyle(Theme.systemSecondaryText)
            Button("Refresh accounts") {
                NotificationCenter.default.post(name: .frugalbarProviderPreferencesDidChange, object: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .frugalbarAccountInventoryChanged)
            .receive(on: RunLoop.main)) { _ in inventory = CodexSource.all(in: defaults) }
    }
}
