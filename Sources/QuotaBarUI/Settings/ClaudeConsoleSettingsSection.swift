import SwiftUI
import WebKit
import QuotaBarCore

struct ClaudeConsoleSettingsSection: View {
    let monitor: ClaudeConsoleCreditMonitor
    @State private var showConnection = false

    var body: some View {
        Section("Claude Console API credits") {
            if let organization = monitor.organization {
                LabeledContent("Organization", value: organization.displayName)
                LabeledContent("Organization ID", value: organization.id.uuidString.lowercased())
                    .textSelection(.enabled)
            } else {
                Text("Connect a Console API organization to see its remaining balance in Wallet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !monitor.isEnabled {
                Text("Turn on Claude monitoring to read the Console balance.").font(.caption)
            } else if let failure = monitor.failure {
                ClaudeConsoleStatus(failure: failure, isStale: monitor.isStale)
            } else if let reading = monitor.reading {
                LabeledContent("Total balance", value: reading.money(reading.balance))
            }

            HStack {
                Button(monitor.organization == nil ? "Connect Console" : "Manage sign-in") {
                    showConnection = monitor.beginManaging()
                }
                .disabled(!monitor.isEnabled || monitor.isBusy)
                if monitor.organization != nil {
                    if let retry = monitor.retryNotBefore, retry > Date() {
                        TimelineView(.explicit([Date(), retry])) { context in
                            refreshButton(coolingDown: context.date < retry)
                        }
                    } else {
                        refreshButton(coolingDown: false)
                    }
                    Button("Disconnect") { Task { await monitor.disconnect() } }
                }
                if monitor.isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel("Working with Claude Console")
                }
            }
        }
        .sheet(isPresented: $showConnection, onDismiss: monitor.endManaging) {
            ClaudeConsoleConnectionView(monitor: monitor)
        }
    }

    private func refreshButton(coolingDown: Bool) -> some View {
        Button("Refresh balance") { monitor.refreshIfNeeded(force: true) }
            .disabled(!monitor.isEnabled || monitor.isBusy || coolingDown)
    }
}

private struct ClaudeConsoleStatus: View {
    let failure: ClaudeConsoleFailure
    var isStale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(isStale ? "\(failure.headline) · Wallet shows the last reading" : failure.headline)
                .font(.callout.weight(.medium))
            Text(failure.remedy).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ClaudeConsoleConnectionView: View {
    let monitor: ClaudeConsoleCreditMonitor
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect Claude Console").font(.headline)
            Text("Sign in to Claude Console, verify the sign-in, then choose the API organization whose balance you want to see.")
                .font(.callout)
            if let webView = monitor.signInView {
                ConsoleWebView(webView: webView)
                    .allowsHitTesting(!monitor.isBusy && monitor.choices.isEmpty)
            }

            if !monitor.choices.isEmpty {
                Picker("API organization", selection: $selectedID) {
                    Text("Choose an organization").tag(nil as UUID?)
                    ForEach(monitor.choices) { organization in
                        Text("\(organization.displayName) · \(organization.id.uuidString.lowercased())")
                            .tag(Optional(organization.id))
                    }
                }
            }
            if let failure = monitor.managementFailure { ClaudeConsoleStatus(failure: failure) }

            HStack {
                if monitor.isBusy {
                    ProgressView().controlSize(.small)
                    Text("Checking Claude Console…").font(.caption)
                }
                Spacer()
                Button("Reload sign-in page") { monitor.reloadSignIn() }.disabled(monitor.isBusy)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if monitor.choices.isEmpty {
                    Button("Verify sign-in") { Task { await monitor.verifyOrganizations() } }
                        .disabled(monitor.isBusy)
                } else {
                    Button("Connect organization") {
                        guard let selectedID else { return }
                        Task { if await monitor.connect(selectedID) { dismiss() } }
                    }
                    .disabled(selectedID == nil || monitor.isBusy)
                }
            }
        }
        .padding(16)
        .frame(width: 760, height: 620)
        .onChange(of: monitor.choices) { selectedID = nil }
        .onChange(of: monitor.isEnabled) { if !monitor.isEnabled { dismiss() } }
    }
}

private struct ConsoleWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
