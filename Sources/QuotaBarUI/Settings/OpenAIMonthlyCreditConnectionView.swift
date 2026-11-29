import SwiftUI
import WebKit
import QuotaBarCore

/// A normal OpenAI Platform sign-in inside the app's WebKit session. The page
/// chooses the active organization; FrugalBar only reads its credit grants.
struct OpenAIMonthlyCreditConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OpenAI monthly API credit").font(.headline)
            Text("Sign in to the OpenAI Platform, select the organisation that receives the monthly API grant, and open Billing → Credit grants. Keep that page open until FrugalBar shows a balance or billing status.")
                .font(.caption)
            OpenAICreditWebView()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    OpenAIMonthlyCreditStatusView()
                    Text("Your sign-in stays in this app's WebKit session.").font(.caption)
                }
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(16)
        .frame(width: 800, height: 660)
    }
}

struct OpenAIMonthlyCreditStatusView: View {
    private let session = OpenAIMonthlyCreditSession.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let credit = session.credit {
                let amount = MoneyText.format(credit.remainingUSD, code: "USD")
                Text("\(amount) left in the monthly API grant").font(.callout.weight(.semibold))
                if credit.refreshFailed {
                    Text("Last reading · the latest refresh failed").font(.caption)
                }
            } else if let status = session.status {
                Text(status.label).font(.callout.weight(.semibold))
                Text(status.detail).font(.caption)
            }
        }
    }
}

private struct OpenAICreditWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { OpenAIMonthlyCreditSession.shared.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
