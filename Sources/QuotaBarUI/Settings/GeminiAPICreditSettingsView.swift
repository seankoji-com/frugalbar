import SwiftUI
import QuotaBarCore

/// Editor for the prepaid Gemini API credit on a Google AI Studio key.
///
/// Every figure is typed by the account holder because Google publishes no
/// documented API for it: AI Studio shows the Prepay balance only in its
/// Billing tab, and a Gemini API key cannot read billing. This view therefore
/// says *configured* on the field, the row and the spoken label — it never
/// presents these amounts as a vendor reading, and it saves no quota, bar or
/// history point from them.
struct GeminiAPICreditSettingsView: View {

    /// The Google account whose AI Studio key this credit belongs to. Each
    /// account bills to its own Cloud Billing account, so each has its own
    /// credit (owner, 24 Nov 2026). Nil edits the older single credit.
    var account: AntigravityAccount? = nil

    /// Called after a save so the popover redraws the configured line.
    var onSaved: () -> Void = {}

    @State private var currencyCode = Locale.current.currency?.identifier ?? "USD"
    @State private var balanceText = ""
    @State private var monthlyText = ""
    @State private var capText = ""
    @State private var spendText = ""
    @State private var loaded = false
    @State private var saved = false
    @State private var configured = false

    var body: some View {
        DisclosureGroup {
            TextField("Currency (ISO code)", text: $currencyCode)
                .textFieldStyle(.roundedBorder)
            TextField("Prepaid balance", text: $balanceText)
                .textFieldStyle(.roundedBorder)
            TextField("Monthly Developer Program credit", text: $monthlyText)
                .textFieldStyle(.roundedBorder)
            TextField("Monthly spend cap", text: $capText)
                .textFieldStyle(.roundedBorder)
            TextField("Spent this month (optional)", text: $spendText)
                .textFieldStyle(.roundedBorder)

            switch draft.problem {
            case .invalid:
                Text("Use a three-letter currency code and whole amounts (12 or 1,234.50). The monthly credit cannot be negative, and the spend cap must be above zero.")
                    .font(.caption)
                    .foregroundStyle(Theme.systemSecondaryText)
            case .empty:
                Text("Enter a monthly spend cap, a prepaid balance, or a monthly credit.")
                    .font(.caption)
                    .foregroundStyle(Theme.systemSecondaryText)
            case .none:
                EmptyView()
            }

            HStack(spacing: 10) {
                Button("Save configured credit") { save() }
                    .disabled(draft.credit == nil)
                if configured {
                    Button("Remove") { remove() }
                }
                if saved {
                    Text("Saved")
                        .foregroundStyle(Theme.systemSecondaryText)
                }
            }

            Text("Enter what AI Studio shows spent this month: once it reaches the cap the line draws red. It is ignored after the month turns, so update it when you save.")
                .font(.caption)
                .foregroundStyle(Theme.systemSecondaryText)
            Text("""
                 Google publishes the AI Studio Prepay balance only in its \
                 Billing tab, and no documented Gemini API endpoint returns an \
                 API key's credit or spend. The balance belongs to the key's \
                 Cloud Billing account, shared by every project on it. \
                 FrugalBar therefore records the figures you enter here and \
                 dates them. They are not a measured vendor balance. The \
                 popover draws only the monthly spend cap, as an API credit \
                 line with a calendar-month progress bar. The prepaid balance \
                 and monthly credit stay in Settings and take no part in quota \
                 urgency, sorting, advice or balance history. The bar measures \
                 time through the month, never spend, because no Gemini API \
                 endpoint reports it. A negative prepay balance is accepted; \
                 Google documents a billing lag that can overdraw it.
                 """)
                .font(.caption)
                .foregroundStyle(Theme.systemSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            HStack(spacing: 6) {
                Text(account.map { "Gemini API credit · \($0.name)" } ?? "Gemini API prepaid credit")
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: configured ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(configured ? Color.green : Theme.systemSecondaryText)
                    Text(configured ? "Configured" : "Not configured")
                        .foregroundStyle(Theme.systemSecondaryText)
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
        .task(id: account?.id) {
            guard !loaded else { return }
            load()
            loaded = true
        }
        .onChange(of: currencyCode) { saved = false }
        .onChange(of: balanceText) { saved = false }
        .onChange(of: monthlyText) { saved = false }
        .onChange(of: capText) { saved = false }
        .onChange(of: spendText) { saved = false }
    }

    enum DraftProblem: Equatable {
        case none
        case invalid
        case empty
    }

    /// Which prompt an unresolved draft deserves. Empty input is not an invalid
    /// amount: a fresh form asks for any one of the three figures, while a typo
    /// or a bad currency code gets the invalid-input note.
    static func problem(
        credit: GeminiAPICredit?,
        balance: GeminiAPICredit.AmountInput,
        monthly: GeminiAPICredit.AmountInput,
        cap: GeminiAPICredit.AmountInput,
        currencyCode: String
    ) -> DraftProblem {
        if credit != nil { return .none }
        guard balance != .invalid, monthly != .invalid, cap != .invalid
        else { return .invalid }
        let code = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hasValidCurrency = code.count == 3
            && code.allSatisfy { $0.isASCII && $0.isLetter }
        let hasAmount = balance != .empty || monthly != .empty || cap != .empty
        return hasValidCurrency && !hasAmount ? .empty : .invalid
    }

    /// The fields as a validated credit, and which prompt the form should show.
    /// Parsing is whole-field: a prefix is never accepted as a number.
    private var draft: (credit: GeminiAPICredit?, problem: DraftProblem) {
        let balance = GeminiAPICredit.amount(from: balanceText)
        let monthly = GeminiAPICredit.amount(from: monthlyText)
        let cap = GeminiAPICredit.amount(from: capText)
        let spend = GeminiAPICredit.amount(from: spendText)
        guard balance != .invalid, monthly != .invalid, cap != .invalid, spend != .invalid
        else { return (nil, .invalid) }
        let credit = GeminiAPICredit(
            currencyCode: currencyCode,
            prepaidBalance: balance.decimal,
            monthlyCredit: monthly.decimal,
            monthlySpendCap: cap.decimal,
            monthlySpend: spend.decimal,
            configuredAt: Date())
        return (credit, Self.problem(credit: credit, balance: balance,
                                     monthly: monthly, cap: cap,
                                     currencyCode: currencyCode))
    }

    private func load() {
        let stored = account.map { GeminiAPICreditStore.load(accountID: $0.id, aliases: $0.historyAliases, isPrimary: $0.isPrimary) }
            ?? GeminiAPICreditStore.load()
        guard let stored else {
            configured = false
            saved = false
            return
        }
        currencyCode = stored.currencyCode
        balanceText = text(stored.prepaidBalance)
        monthlyText = text(stored.monthlyCredit)
        capText = text(stored.monthlySpendCap)
        spendText = text(stored.monthlySpend)
        configured = true
        saved = false
    }

    private func store(_ credit: GeminiAPICredit?) {
        if let account {
            GeminiAPICreditStore.save(credit, accountID: account.id, aliases: account.historyAliases, isPrimary: account.isPrimary)
        } else {
            GeminiAPICreditStore.save(credit)
        }
    }

    private func text(_ amount: Decimal?) -> String {
        amount.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
    }

    private func save() {
        guard let credit = draft.credit else { return }
        store(credit)
        configured = true
        saved = true
        onSaved()
    }

    private func remove() {
        store(nil)
        balanceText = ""
        monthlyText = ""
        capText = ""
        spendText = ""
        configured = false
        saved = true
        onSaved()
    }
}
