import Foundation

public enum AccountVisibility {
    private static let key = "FrugalBarHiddenAccounts"

    public static func hidden(in defaults: UserDefaults = CredentialStore.preferences) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    @MainActor public static func setHidden(_ hide: Bool, id: String, aliases: [String],
                                            in defaults: UserDefaults = CredentialStore.preferences) {
        var ids = hidden(in: defaults)
        ids.subtract(aliases)
        if hide { ids.insert(id) } else { ids.remove(id) }
        defaults.set(ids.sorted(), forKey: key)
        NotificationCenter.default.post(name: .frugalbarProviderPreferencesDidChange, object: nil)
    }

    static func excludedInstances(in defaults: UserDefaults = CredentialStore.preferences) -> Set<String> {
        var ids = hidden(in: defaults)
        guard !ids.isEmpty else { return [] }
        for account in ClaudeAccountStore.all(in: defaults) where !ids.isDisjoint(with: account.historyAliases) {
            ids.insert(account.id)
        }
        for account in AntigravityAccountStore.all(in: defaults)
            where ids.contains(account.id) || !ids.isDisjoint(with: account.historyAliases) {
            for pool in [GeminiQuotaProvider.Allowance.gemini, .claude, .argon] {
                ids.insert(account.poolInstanceID(for: pool))
            }
        }
        return ids
    }
}

/// Codex has one usage row. Preserve proxy order and exclude hidden accounts
/// from both proxy selection and the direct fallback.
public struct CodexSource: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    static let allHidden = UnavailableReason.unsupported("All Codex accounts are hidden")
    private static let proxyKey = "FrugalBarCodexProxySources"
    private static let localKey = "FrugalBarCodexLocalSource"

    static func identity(_ account: String?, fallback: String) -> String {
        "codex:" + (OpenAIAccountPreferences.accountKey(for: account) ?? ClaudeAccount.digest(fallback))
    }

    static func proxy(_ file: CLIProxyAuthFile) -> CodexSource? {
        guard file.disabled != true, ["codex", "openai"].contains(file.provider.lowercased()) else { return nil }
        let id = identity(file.idToken?.chatgptAccountId, fallback: "proxy|" + (file.id ?? file.authIndex))
        let parts = file.email?.split(separator: "@") ?? []
        let name = parts.count == 2 ? "\(parts[0].prefix(3))…@\(parts[1])" : "CLI Proxy"
        let plan = file.idToken?.chatgptPlanType ?? file.idToken?.planType
        return CodexSource(id: id, label: [name, plan, String(id.suffix(6))].compactMap { $0 }.joined(separator: " · "))
    }

    static func select(_ files: [CLIProxyAuthFile], excluding hidden: Set<String>) throws -> CLIProxyAuthFile {
        for file in files {
            if let source = proxy(file), !hidden.contains(source.id) { return file }
        }
        throw ProviderError(files.contains { proxy($0) != nil } ? allHidden : .notConfigured)
    }

    static func saveProxy(_ files: [CLIProxyAuthFile], in defaults: UserDefaults = CredentialStore.preferences) {
        save(files.compactMap(proxy), key: proxyKey, in: defaults)
    }

    static func saveLocal(_ account: String?, available: Bool, in defaults: UserDefaults = CredentialStore.preferences) {
        let id = identity(account, fallback: "local")
        save(available ? [CodexSource(id: id, label: "This Mac")] : [],
             key: localKey, in: defaults)
    }

    private static func save(_ sources: [CodexSource], key: String, in defaults: UserDefaults) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(sources), defaults.data(forKey: key) != data else { return }
        defaults.set(data, forKey: key)
        NotificationCenter.default.post(name: .frugalbarAccountInventoryChanged, object: nil)
    }

    public static func all(in defaults: UserDefaults = CredentialStore.preferences) -> [CodexSource] {
        var result: [CodexSource] = []
        for key in [proxyKey, localKey] {
            guard let data = defaults.data(forKey: key),
                  let sources = try? JSONDecoder().decode([CodexSource].self, from: data) else { continue }
            for source in sources {
                if let index = result.firstIndex(where: { $0.id == source.id }) {
                    if key == localKey {
                        result[index] = CodexSource(id: source.id, label: result[index].label + " + This Mac")
                    }
                } else { result.append(source) }
            }
        }
        return result
    }
}

extension Notification.Name {
    public static let frugalbarAccountInventoryChanged = Notification.Name("FrugalBarAccountInventoryChanged")
}
