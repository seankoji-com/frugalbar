import QuotaBarCore
import SwiftUI
import WebKit

struct GoogleDeveloperGrantSettings: View {
    let session: GoogleDeveloperGrantSession
    var isMonitoringEnabled = true
    @State private var showSignIn = false

    var body: some View {
        Section("Google Developer Program") {
            if let account = session.account {
                LabeledContent("Google account", value: account.email)
                LabeledContent("Cloud Billing account", value: account.billingID)
                if !isMonitoringEnabled {
                    Text("Monitoring is off")
                } else if session.isReading {
                    Text("Reading grant…")
                } else if let failure = session.failure {
                    Text(failure.message)
                } else if let grant = session.reading {
                    Text(grant.expiresAt > Date() ? "Current monthly grant verified" : "Grant expired")
                } else {
                    Text("Awaiting a current grant reading")
                }
                HStack {
                    refreshButton
                    Button("Manage sign-in") { showSignIn = true }
                        .disabled(session.isDisconnecting)
                    Button("Disconnect") { Task { await session.disconnect() } }
                        .disabled(session.isDisconnecting)
                }
            } else {
                Text("Read the current monthly Gen AI & Cloud grant applied to a Google Cloud billing account.")
                Button("Connect Google Benefits") { showSignIn = true }
                    .disabled(session.isDisconnecting)
            }
        }
        .sheet(isPresented: $showSignIn, onDismiss: {
            session.endManaging()
            Task { await session.refresh() }
        }) {
            GoogleDeveloperGrantSignIn(session: session)
        }
    }

    private var refreshButton: some View {
        let now = Date()
        let retry = session.nextAllowedRead.flatMap { $0 > now ? $0 : nil }
        return TimelineView(.explicit([now] + (retry.map { [$0] } ?? []))) { context in
            Button("Refresh grant") { Task { await session.refresh(force: true) } }
                .disabled(!isMonitoringEnabled || session.isReading || session.isDisconnecting
                          || retry.map { context.date < $0 } == true)
                .help(retry.map { "Refresh available at \($0.formatted())." } ?? "Read the current grant")
        }
    }
}

private struct GoogleDeveloperGrantSignIn: View {
    @Environment(\.dismiss) private var dismiss
    let session: GoogleDeveloperGrantSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Google Developer Program").font(.headline)
            Text("On the Benefits page, select the Google account with your applied monthly grant and verify it.")
            BenefitsWebView(webView: session.webView)
            if let grant = session.candidate {
                LabeledContent("Google account", value: grant.account.email)
                LabeledContent("Cloud Billing account", value: grant.account.billingID)
            } else if let failure = session.verificationFailure {
                Text(failure.message).foregroundStyle(.secondary)
            }
            HStack {
                Button("Open Benefits") { session.openBenefits() }
                    .disabled(session.isVerifying)
                Button(session.isVerifying ? "Verifying…" : "Verify grant") {
                    Task { await session.verify() }
                }.disabled(session.isVerifying)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Connect this account") {
                    if session.connect() { dismiss() }
                }.disabled(session.candidate == nil || session.isVerifying)
            }
        }
        .padding(16)
        .frame(width: 780, height: 640)
        .onAppear { session.beginManaging() }
    }
}

private struct BenefitsWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
