import Testing
import Foundation
@testable import QuotaBarCore

@Suite("CLIProxyClient tests", .serialized)
struct CLIProxyClientTests {
    @Test("a hidden alias follows the primary Antigravity account across all three pools")
    @MainActor func hiddenAccountAliases() throws {
        let suite = "AccountAliases.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = AntigravityAccount(id: "agy-account:new", badge: "1", sourceLabel: "Google",
            fallbackName: "This Mac", isPrimary: true, historyAliases: ["agy-account:old"])
        _ = AntigravityAccountStore.saveDiscovered([primary], in: defaults)
        AccountVisibility.setHidden(true, id: "agy-account:old", aliases: [], in: defaults)
        let excluded = AccountVisibility.excludedInstances(in: defaults)
        for pool in [GeminiQuotaProvider.Allowance.gemini, .claude, .argon] {
            #expect(excluded.contains(primary.poolInstanceID(for: pool)))
        }
        AccountVisibility.setHidden(false, id: primary.id, aliases: primary.historyAliases, in: defaults)
        #expect(AccountVisibility.excludedInstances(in: defaults).isEmpty)
    }

    @Test("Codex skips hidden and disabled routes and merges this Mac with its matching proxy")
    @MainActor func codexVisibility() throws {
        let suite = "CodexVisibility.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let files = [
            CLIProxyAuthFile(authIndex: "disabled", provider: "codex", disabled: true),
            CLIProxyAuthFile(authIndex: "other", provider: "claude"),
            CLIProxyAuthFile(authIndex: "a", provider: "codex", idToken: .init(chatgptAccountId: "one")),
            CLIProxyAuthFile(authIndex: "b", provider: "openai", idToken: .init(chatgptAccountId: "two"))
        ]
        CodexSource.saveProxy(files, in: defaults)
        CodexSource.saveLocal("one", available: true, in: defaults)
        let sources = CodexSource.all(in: defaults)
        try #require(sources.count == 2)
        #expect(sources[0].label.contains("This Mac"))
        #expect(sources[0].id == CodexSource.identity("one", fallback: "local"))
        AccountVisibility.setHidden(true, id: sources[0].id, aliases: [], in: defaults)
        #expect(try CodexSource.select(files, excluding: AccountVisibility.hidden(in: defaults)).authIndex == "b")
        #expect(throws: ProviderError(CodexSource.allHidden)) {
            try CodexSource.select(files, excluding: Set(sources.map(\.id)))
        }
        AccountVisibility.setHidden(false, id: sources[0].id, aliases: [], in: defaults)
        #expect(try CodexSource.select(files, excluding: AccountVisibility.hidden(in: defaults)).authIndex == "a")
    }


    @Test("base64url replaces + and / and strips =")
    func base64urlEncoding() {
        #expect(CLIProxyClient.base64url(string: "cliproxy-nas.example.internal-8317") == "Y2xpcHJveHktbmFzLmV4YW1wbGUuaW50ZXJuYWwtODMxNw")
        // Check padding stripping and URL-safe characters (_ for /, - for +)
        #expect(CLIProxyClient.base64url(string: "hello?world>>") == "aGVsbG8_d29ybGQ-Pg")
        #expect(!CLIProxyClient.base64url(string: "any test string ===").contains("="))
        #expect(!CLIProxyClient.base64url(string: "???///+++").contains("+"))
        #expect(!CLIProxyClient.base64url(string: "???///+++").contains("/"))
    }

    @Test("parseResetDate parses ISO 8601 with fractional seconds and standard format")
    func parseResetDate() {
        let withFractional = CLIProxyClient.parseResetDate("2026-09-15T06:59:59.000000+00:00")
        #expect(withFractional != nil)
        #expect(withFractional?.timeIntervalSince1970 == 1789455599)

        let standardZ = CLIProxyClient.parseResetDate("2026-09-15T06:59:59Z")
        #expect(standardZ != nil)
        #expect(standardZ?.timeIntervalSince1970 == 1789455599)

        #expect(CLIProxyClient.parseResetDate(nil) == nil)
        #expect(CLIProxyClient.parseResetDate("") == nil)
        #expect(CLIProxyClient.parseResetDate("not a date") == nil)
    }

    @Test("managementURL builds clean /v0/management paths from various base URLs")
    func managementURLBuilding() throws {
        let base1 = try #require(URL(string: "http://nas.example.internal:8317"))
        #expect(CLIProxyClient.managementURL(path: "auth-files", base: base1) == "http://nas.example.internal:8317/v0/management/auth-files")
        #expect(CLIProxyClient.managementURL(path: "/api-call", base: base1) == "http://nas.example.internal:8317/v0/management/api-call")

        let base2 = try #require(URL(string: "http://nas.example.internal:8317/"))
        #expect(CLIProxyClient.managementURL(path: "auth-files", base: base2) == "http://nas.example.internal:8317/v0/management/auth-files")

        let base3 = try #require(URL(string: "http://nas.example.internal:8317/v1"))
        #expect(CLIProxyClient.managementURL(path: "auth-files", base: base3) == "http://nas.example.internal:8317/v0/management/auth-files")
    }

    @Test("discoverConfig reads from environment variables when present")
    func discoverConfigFromEnvironment() {
        let env = [
            "CLIPROXY_URL": "http://env-proxy.local:8317",
            "CLIPROXY_API_KEY": "env-secret-key"
        ]
        let config = CLIProxyClient.discoverConfig(environment: env, isCLIDiscoveryEnabled: true, isTestHost: false)
        #expect(config != nil)
        #expect(config?.url.absoluteString == "http://env-proxy.local:8317")
        #expect(config?.managementKey == "env-secret-key")
        #expect(config?.label == "Environment")
    }

    @Test("discoverConfig respects isCLIDiscoveryEnabled flag")
    func discoverConfigRespectsCLIDiscoveryFlag() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let settingsContent = #"""
        {
          "usageLimitSources": {
            "cliproxy-test": {
              "kind": "cliproxy",
              "label": "Test Proxy",
              "url": "http://hub.test:8317",
              "managementKey": "unredacted-key",
              "enabled": true
            }
          }
        }
        """#
        try settingsContent.write(to: settingsURL, atomically: true, encoding: .utf8)

        // When discovery is disabled, returns nil
        let disabled = CLIProxyClient.discoverConfig(
            settingsURL: settingsURL,
            storeDir: tempDir,
            environment: [:],
            isCLIDiscoveryEnabled: false,
            isTestHost: false
        )
        #expect(disabled == nil)

        // When discovery is enabled, returns config
        let enabled = CLIProxyClient.discoverConfig(
            settingsURL: settingsURL,
            storeDir: tempDir,
            environment: [:],
            isCLIDiscoveryEnabled: true,
            isTestHost: false
        )
        #expect(enabled != nil)
        #expect(enabled?.url.absoluteString == "http://hub.test:8317")
        #expect(enabled?.managementKey == "unredacted-key")
        #expect(enabled?.label == "Test Proxy")
    }

    @Test("discoverConfig resolves redacted secret from storage directory")
    func discoverConfigResolvesRedactedSecret() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storeDir = tempDir.appendingPathComponent("store")
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceId = "cliproxy-hub"
        let recordFileName = "usage-limit-source-\(CLIProxyClient.base64url(string: sourceId)).bin"
        let recordFileURL = storeDir.appendingPathComponent(recordFileName)
        try "secret-from-bin-file\n".write(to: recordFileURL, atomically: true, encoding: .utf8)

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let settingsContent = """
        {
          "usageLimitSources": {
            "\(sourceId)": {
              "kind": "cliproxy",
              "label": "Hub",
              "url": "http://hub.test:8317",
              "managementKey": "\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}",
              "enabled": true
            }
          }
        }
        """
        try settingsContent.write(to: settingsURL, atomically: true, encoding: .utf8)

        let config = CLIProxyClient.discoverConfig(
            settingsURL: settingsURL,
            storeDir: storeDir,
            environment: [:],
            isCLIDiscoveryEnabled: true,
            isTestHost: false
        )
        #expect(config != nil)
        #expect(config?.managementKey == "secret-from-bin-file")
    }

    @Test("discoverConfig returns nil under isTestHost without explicit settingsURL")
    func discoverConfigSkipsAmbientInTestHost() {
        let config = CLIProxyClient.discoverConfig(
            settingsURL: nil,
            storeDir: nil,
            environment: [:],
            isCLIDiscoveryEnabled: true,
            isTestHost: true
        )
        #expect(config == nil)
    }

    @Test("decodeAuthFiles handles both wrapper object and direct array")
    func decodeAuthFilesShapes() throws {
        let directArray = #"""
        [{"id":"1","auth_index":"idx1","provider":"claude","email":"test@example.com","disabled":false}]
        """#
        let files1 = try CLIProxyClient.decodeAuthFiles(from: Data(directArray.utf8))
        #expect(files1.count == 1)
        #expect(files1[0].authIndex == "idx1")
        #expect(files1[0].provider == "claude")

        let wrapped = #"""
        {"files":[{"id":"2","auth_index":"idx2","provider":"codex","disabled":true}]}
        """#
        let files2 = try CLIProxyClient.decodeAuthFiles(from: Data(wrapped.utf8))
        #expect(files2.count == 1)
        #expect(files2[0].authIndex == "idx2")
        #expect(files2[0].disabled == true)
    }

    @Test("decodeClaudeUsage decodes API-call wrapper body string and raw JSON")
    func decodeClaudeUsageShapes() throws {
        let wrapped = #"""
        {
          "status_code": 200,
          "body": "{\"five_hour\":{\"utilization\":0.85,\"resets_at\":\"2026-09-15T06:59:59Z\"},\"seven_day\":{\"utilization\":0.40,\"resets_at\":\"2026-09-19T00:00:00Z\"}}"
        }
        """#
        let usage1 = try CLIProxyClient.decodeClaudeUsage(from: Data(wrapped.utf8))
        #expect(usage1.fiveHour?.utilization == 0.85)
        #expect(usage1.sevenDay?.utilization == 0.40)
        #expect(usage1.fiveHour?.resetsAt == "2026-09-15T06:59:59Z")

        let raw = #"""
        {
          "five_hour": {"utilization": 0.50, "resets_at": "2026-09-15T06:59:59Z"}
        }
        """#
        let usage2 = try CLIProxyClient.decodeClaudeUsage(from: Data(raw.utf8))
        #expect(usage2.fiveHour?.utilization == 0.50)
        #expect(usage2.sevenDay == nil)
    }

    @Test("decodeClaudeUsage rejects error status in wrapper")
    func decodeClaudeUsageErrorStatus() {
        let rejected = #"""
        {"status_code": 401, "body": "unauthorized"}
        """#
        #expect(throws: ProviderError.self) {
            try CLIProxyClient.decodeClaudeUsage(from: Data(rejected.utf8))
        }
    }

    /// A 429 relayed through the proxy carries the vendor's own `Retry-After`
    /// in the wrapper's header map. Dropping it left every throttled provider
    /// saying "will retry" with no idea when, and left the poll floor with
    /// nothing to back off against.
    @Test("a relayed 429 keeps the vendor's Retry-After in the reason")
    func decodeClaudeUsageRateLimitCarriesRetryAfter() throws {
        let wrapped = #"""
        {
          "status_code": 429,
          "header": {"Retry-After": ["2377"], "Content-Type": ["application/json"]},
          "body": "{\"error\":{\"type\":\"rate_limit_error\"}}"
        }
        """#
        let now = Date()
        do {
            _ = try CLIProxyClient.decodeClaudeUsage(from: Data(wrapped.utf8), now: now)
            Issue.record("expected a rateLimited ProviderError")
        } catch let error as ProviderError {
            #expect(error.reason == .rateLimited(retryAfter: now.addingTimeInterval(2377)))
        }
    }

    @Test("a single-string header value decodes too, and a missing header only costs the retry time")
    func decodeClaudeUsageTolerantHeaderShapes() throws {
        let flattened = #"""
        {"status_code": 429, "header": {"retry-after": "300"}, "body": "{}"}
        """#
        let now = Date()
        do {
            _ = try CLIProxyClient.decodeClaudeUsage(from: Data(flattened.utf8), now: now)
            Issue.record("expected a rateLimited ProviderError")
        } catch let error as ProviderError {
            // Header names are case-insensitive, and a plain string is the same
            // instruction as a one-element array.
            #expect(error.reason == .rateLimited(retryAfter: now.addingTimeInterval(300)))
        }

        // An unexpected header shape costs the retry time, never the status:
        // the 429 is still reported. It costs the *floor*, not nothing —
        // Anthropic answers this endpoint's throttle with `Retry-After: 0`, so
        // "no usable header" is the normal case and must still produce an
        // instant for the poll loop to back off against.
        let unreadable = #"""
        {"status_code": 429, "header": {"Retry-After": {"seconds": 60}}, "body": "{}"}
        """#
        do {
            _ = try CLIProxyClient.decodeClaudeUsage(from: Data(unreadable.utf8), now: now)
            Issue.record("expected a rateLimited ProviderError")
        } catch let error as ProviderError {
            #expect(error.reason == .rateLimited(retryAfter: now.addingTimeInterval(300)))
        }
    }

    /// Anthropic's usage endpoint uses 403 as a throttle, unlike an API-key
    /// surface where it means the key cannot call the endpoint. Read as
    /// `credentialRejected` it was exempt from the poll floor, so the row was
    /// re-asked every cycle and told the user to check a working key.
    @Test("a relayed 403 is a throttle under Claude's policy, and a 401 is the rejected credential")
    func decodeClaudeUsageThrottleStatuses() throws {
        let now = Date()
        for status in [403, 429] {
            let wrapped = #"""
            {"status_code": \#(status), "body": "{\"error\":{\"type\":\"permission_error\"}}"}
            """#
            do {
                _ = try CLIProxyClient.decodeClaudeUsage(from: Data(wrapped.utf8), now: now)
                Issue.record("expected a rateLimited ProviderError for \(status)")
            } catch let error as ProviderError {
                #expect(error.reason == .rateLimited(retryAfter: now.addingTimeInterval(300)))
            }
        }

        let rejected = #"""
        {"status_code": 401, "body": "unauthorized"}
        """#
        do {
            _ = try CLIProxyClient.decodeClaudeUsage(from: Data(rejected.utf8), now: now)
            Issue.record("expected a credentialRejected ProviderError")
        } catch let error as ProviderError {
            #expect(error.reason == .credentialRejected)
        }
    }

    /// The cooldown Claude Code applies to this endpoint, ported: the vendor's
    /// own figure when it asked for one, capped at an hour, and a five-minute
    /// floor when it did not — which is the case Anthropic actually serves.
    @Test("the Claude usage cooldown takes the vendor's figure, capped, or a five-minute floor")
    func claudeUsageCooldownPolicy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(CLIProxyClient.claudeUsageCooldown(retryAfter: nil, now: now)
                == now.addingTimeInterval(300))
        #expect(CLIProxyClient.claudeUsageCooldown(retryAfter: "0", now: now)
                == now.addingTimeInterval(300))
        #expect(CLIProxyClient.claudeUsageCooldown(retryAfter: "  ", now: now)
                == now.addingTimeInterval(300))
        #expect(CLIProxyClient.claudeUsageCooldown(retryAfter: "not-a-number", now: now)
                == now.addingTimeInterval(300))
        #expect(CLIProxyClient.claudeUsageCooldown(retryAfter: "2377", now: now)
                == now.addingTimeInterval(2377))
        #expect(CLIProxyClient.claudeUsageCooldown(retryAfter: "7200", now: now)
                == now.addingTimeInterval(3600))
        #expect(CLIProxyClient.claudeUsageCooldown(retryAfter: "-30", now: now)
                == now.addingTimeInterval(300))

        // 401 is the only status that means the credential itself. Anything
        // else non-2xx is the vendor's answer, not the user's misconfiguration.
        #expect(CLIProxyClient.claudeUsageFailureReason(for: 200, now: now) == nil)
        #expect(CLIProxyClient.claudeUsageFailureReason(for: 401, now: now) == .credentialRejected)
        #expect(CLIProxyClient.claudeUsageFailureReason(for: 403, now: now)
                == .rateLimited(retryAfter: now.addingTimeInterval(300)))
        #expect(CLIProxyClient.claudeUsageFailureReason(for: 429, now: now)
                == .rateLimited(retryAfter: now.addingTimeInterval(300)))
        #expect(CLIProxyClient.claudeUsageFailureReason(for: 500, now: now) == .badResponse)
    }

    @Test("decodeCodexUsage decodes API-call wrapper body string and raw JSON")
    func decodeCodexUsageShapes() throws {
        let wrapped = #"""
        {
          "status_code": 200,
          "body": "{\"plan_type\":\"pro\",\"rate_limit\":{\"primary_window\":{\"used_percent\":45.0,\"reset_at\":1789455599,\"limit_window_seconds\":18000},\"secondary_window\":{\"used_percent\":80.0,\"reset_at\":1789800000,\"limit_window_seconds\":604800}}}"
        }
        """#
        let usage1 = try CLIProxyClient.decodeCodexUsage(from: Data(wrapped.utf8))
        #expect(usage1.plan_type == "pro")
        #expect(usage1.rate_limit?.primary_window?.used_percent == 45.0)
        #expect(usage1.rate_limit?.primary_window?.limit_window_seconds == 18000)
        #expect(usage1.rate_limit?.secondary_window?.used_percent == 80.0)

        let raw = #"""
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {
              "used_percent": 12.5,
              "reset_at": 1789455599,
              "limit_window_seconds": 18000
            }
          }
        }
        """#
        let usage2 = try CLIProxyClient.decodeCodexUsage(from: Data(raw.utf8))
        #expect(usage2.plan_type == "plus")
        #expect(usage2.rate_limit?.primary_window?.used_percent == 12.5)
        #expect(usage2.rate_limit?.secondary_window == nil)
    }

    @Test("decodeCodexUsage carries banked reset credits through the proxy wrapper")
    func decodeCodexUsageResetCredits() throws {
        let wrapped = #"""
        {
          "status_code": 200,
          "body": "{\"rate_limit\":{\"primary_window\":{\"used_percent\":10}},\"rate_limit_reset_credits\":{\"available_count\":1}}"
        }
        """#
        let usage = try CLIProxyClient.decodeCodexUsage(from: Data(wrapped.utf8))
        #expect(usage.rate_limit_reset_credits?.available_count == 1)
    }

    @Test("decodeCodexUsage rejects error status in wrapper")
    func decodeCodexUsageErrorStatus() {
        let rejected = #"""
        {"status_code": 403, "body": "forbidden"}
        """#
        #expect(throws: ProviderError.self) {
            try CLIProxyClient.decodeCodexUsage(from: Data(rejected.utf8))
        }
    }
}
