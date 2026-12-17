import SwiftUI

struct SpendingDismissals {
    let budgetId: String
    let month: Int
    var defaults: UserDefaults = .standard

    private var key: String {
        "unusualSpending.dismissed.\(budgetId)"
    }

    var ids: Set<String> {
        let saved = defaults.dictionary(forKey: key)
        guard saved?["month"] as? Int == month else { return [] }
        return Set(saved?["ids"] as? [String] ?? [])
    }

    func dismiss(_ id: String) {
        defaults.set(["month": month, "ids": Array(ids.union([id]))], forKey: key)
    }

    func visible(_ alerts: [UnusualSpending]) -> [UnusualSpending] {
        let dismissed = ids
        return alerts.filter { !dismissed.contains($0.id) }
    }

    /// Saves the alert on the card as dismissed and shows the next one.
    func dismissFirst(of alerts: inout [UnusualSpending]) {
        guard let alert = alerts.first else { return }
        dismiss(alert.id)
        alerts.removeFirst()
    }
}

struct UnusualSpendingView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @Binding var alerts: [UnusualSpending]
    let dismissals: SpendingDismissals
    @State private var reasons: [String: UnusualSpendingAI.Reason] = [:]

    var body: some View {
        if let alert = alerts.first {
            VStack(alignment: .leading, spacing: 6) {
                Label("Unusual spending", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.headline)
                Text(verbatim: alert.name).font(.subheadline.bold())
                let amount = budgetStore.displayBalance(alert.amount, locale: locale)
                let median = budgetStore.displayBalance(alert.median, locale: locale)
                if let date = alert.transactionDate {
                    Text("\(amount) on \(Transaction.formattedDate(from: date)). Median purchase here over the previous 3 months: \(median).")
                } else {
                    Text("\(amount) this month. Median monthly spending over the previous 3 months: \(median).")
                }
                AIReviewSection(
                    feature: .unusualSpending, header: "Possible reason", action: "Explain with AI",
                    setup: "Set up AI in More → AI Assistant to explain alerts.",
                    actionID: "unusualSpending.explain", provided: .init(spendingAlert: .init(alert)),
                    prompt: UnusualSpendingAI.prompt, parse: UnusualSpendingAI.reason, result: Binding { reasons[alert.id] } set: { reasons[alert.id] = $0 }
                ) { reason in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: reason.title).bold()
                        Text(verbatim: reason.tip)
                    }
                }
                .id(alert.id)
                .padding(.vertical, 4)
                Button("Dismiss") {
                    dismissals.dismissFirst(of: &alerts)
                }
                .accessibilityIdentifier("unusualSpending.dismiss")
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
