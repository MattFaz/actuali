import SwiftUI
import WidgetKit

// Preview-only states for the Signature widgets, one preview per variant and
// family. Each timeline steps through the same states, so a timeline index
// names one state everywhere:
// 0 Overview, 1 Budget, 2 Bills, 3 Overview without a payday, 4 Bills
// without a payday, 5 Overview hidden, 6 Budget hidden, 7 Bills hidden,
// 8 Overview with no bills, 9 Bills with no bills, 10 Budget with no
// categories, 11 Budget with a negative To Budget, 12 the sync state.

private extension WidgetSnapshot {
    /// balancesHidden is a let, so flip it through the encoded form.
    var hidingBalances: WidgetSnapshot {
        guard let data = try? JSONEncoder().encode(self),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return self }
        object["balancesHidden"] = true
        guard let flipped = try? JSONSerialization.data(withJSONObject: object),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: flipped) else { return self }
        return snapshot
    }
}

private enum SignaturePreviewStates {
    static var all: [SignatureEntry] {
        [
            .sample(tab: .overview),
            .sample(tab: .budget),
            .sample(tab: .bills),
            .sample(tab: .overview) { $0.payday = nil },
            .sample(tab: .bills) { $0.payday = nil },
            .sample(tab: .overview) { $0 = $0.hidingBalances },
            .sample(tab: .budget) { $0 = $0.hidingBalances },
            .sample(tab: .bills) { $0 = $0.hidingBalances },
            .sample(tab: .overview) { $0.upcomingBills = [] },
            .sample(tab: .bills) { $0.upcomingBills = [] },
            .sample(tab: .budget) { $0 = WidgetSnapshot(month: $0.month, generatedAt: $0.generatedAt, balancesHidden: false, categories: []).copyingFigures(from: $0) },
            .sample(tab: .budget) { $0.toBudget = -4550 },
            SignatureEntry(date: SignatureSample.now, tab: .overview, figures: nil),
        ]
    }
}

private extension WidgetSnapshot {
    /// Everything but the categories, for the no-categories state.
    func copyingFigures(from other: WidgetSnapshot) -> WidgetSnapshot {
        var copy = self
        copy.accounts = other.accounts
        copy.netWorth = other.netWorth
        copy.netWorthChangeThisMonth = other.netWorthChangeThisMonth
        copy.toBudget = other.toBudget
        copy.totalBudgeted = other.totalBudgeted
        copy.totalSpent = other.totalSpent
        copy.upcomingBills = other.upcomingBills
        copy.payday = other.payday
        copy.snapshotID = other.snapshotID
        copy.amountFormat = other.amountFormat
        return copy
    }
}

#Preview("Dark Small", as: .systemSmall) {
    SignatureDarkWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Dark Medium", as: .systemMedium) {
    SignatureDarkWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Dark Large", as: .systemLarge) {
    SignatureDarkWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Dark Extra Large", as: .systemExtraLarge) {
    SignatureDarkWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Light Small", as: .systemSmall) {
    SignatureLightWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Light Medium", as: .systemMedium) {
    SignatureLightWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Light Large", as: .systemLarge) {
    SignatureLightWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Light Extra Large", as: .systemExtraLarge) {
    SignatureLightWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Old Money Small", as: .systemSmall) {
    SignatureOldMoneyWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Old Money Medium", as: .systemMedium) {
    SignatureOldMoneyWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Old Money Large", as: .systemLarge) {
    SignatureOldMoneyWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

#Preview("Old Money Extra Large", as: .systemExtraLarge) {
    SignatureOldMoneyWidget()
} timeline: {
    SignaturePreviewStates.all[0]
    SignaturePreviewStates.all[1]
    SignaturePreviewStates.all[2]
    SignaturePreviewStates.all[3]
    SignaturePreviewStates.all[4]
    SignaturePreviewStates.all[5]
    SignaturePreviewStates.all[6]
    SignaturePreviewStates.all[7]
    SignaturePreviewStates.all[8]
    SignaturePreviewStates.all[9]
    SignaturePreviewStates.all[10]
    SignaturePreviewStates.all[11]
    SignaturePreviewStates.all[12]
}

// MARK: - Audit sheets

// Every size at the Signature standard's nominal design frames (2.1), so the
// budgets in sections 2.4, 5 and 9 can be checked in one image: Small
// 170 x 170, Medium 364 x 170, Large 364 x 382, and XL 364 x 470, the iPad
// Extra Large design master. Margins are zero here, so the page padding is
// the 15 / 18 token exactly. Accented sheets apply the accented colour
// values (6.4, 6.8) over a sample wallpaper; the system's own tint is not
// simulated, so the accent group renders white, as with no tint chosen.

private struct SignatureAuditCell: View {
    @Environment(\.locale) private var locale

    let entry: SignatureEntry
    let variant: SignatureVariant
    let family: WidgetFamily
    let accented: Bool
    let dynamicType: DynamicTypeSize

    private var size: CGSize {
        switch family {
        case .systemSmall: CGSize(width: 170, height: 170)
        case .systemMedium: CGSize(width: 364, height: 170)
        case .systemLarge: CGSize(width: 364, height: 382)
        default: CGSize(width: 364, height: 470)
        }
    }

    var body: some View {
        let theme = SignatureTheme.make(variant, accented: accented)
        let insets = EdgeInsets(top: 15, leading: 18, bottom: 15, trailing: 18)
        SignatureLayout(
            entry: entry, variant: variant, family: family, theme: theme, locale: locale,
            rowScale: SignatureWidgetView.rowScale(dynamicType), axDrop: SignatureWidgetView.axDrop(dynamicType),
            insets: insets
        )
        .padding(insets)
        .frame(width: size.width, height: size.height)
        .background {
            ZStack {
                if accented {
                    LinearGradient(colors: [Color(red: 0.2, green: 0.4, blue: 0.6), Color(red: 0.45, green: 0.3, blue: 0.55), Color(red: 0.8, green: 0.45, blue: 0.3)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Color.white.opacity(0.08)
                } else {
                    LinearGradient(colors: theme.ground, startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                RoundedRectangle(cornerRadius: 22).strokeBorder(accented ? .white.opacity(0.3) : theme.frame, lineWidth: variant == .oldMoney ? 1.5 : 1)
                if let hairline = theme.hairline {
                    RoundedRectangle(cornerRadius: 18).inset(by: 4).strokeBorder(hairline, lineWidth: 0.75)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .environment(\.dynamicTypeSize, dynamicType)
    }
}

private struct SignatureAuditSheet: View {
    let variant: SignatureVariant
    var accented = false
    var dynamicType: DynamicTypeSize = .large
    var families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
    var entries: [SignatureEntry] = SignatureTab.allCases.map { .sample(tab: $0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(entries.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(families, id: \.self) { family in
                        SignatureAuditCell(entry: entries[index], variant: variant, family: family,
                                           accented: accented, dynamicType: dynamicType)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(white: 0.45))
    }
}

#Preview("Audit Dark", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .dark)
}

#Preview("Audit Dark AX 5", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .dark, dynamicType: .accessibility5)
}

#Preview("Audit Light", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .light)
}

#Preview("Audit Light AX 5", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .light, dynamicType: .accessibility5)
}

#Preview("Audit Old Money", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .oldMoney)
}

#Preview("Audit Old Money AX 5", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .oldMoney, dynamicType: .accessibility5)
}

#Preview("Audit accented Dark", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .dark, accented: true)
}

#Preview("Audit accented Light", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .light, accented: true)
}

#Preview("Audit accented Old Money", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .oldMoney, accented: true)
}

// No payday (Overview, Bills), no bills (Overview, Bills), no categories,
// negative To Budget, and the sync state.
#Preview("Audit states", traits: .sizeThatFitsLayout) {
    SignatureAuditSheet(variant: .dark, entries: [3, 4, 8, 9, 10, 11, 12].map { SignaturePreviewStates.all[$0] })
}

// Hidden balances (the app's mask) and system privacy redaction.
#Preview("Audit hidden and redacted", traits: .sizeThatFitsLayout) {
    VStack(spacing: 0) {
        SignatureAuditSheet(variant: .dark, entries: [5, 6, 7].map { SignaturePreviewStates.all[$0] })
        SignatureAuditSheet(variant: .dark, entries: [0, 1, 2].map { SignaturePreviewStates.all[$0] })
            .redacted(reason: .privacy)
    }
}

/// The sample's first bill, moved to `day`.
private func firstBill(day: Int, status: WidgetBillItem.Status) -> WidgetBillItem {
    WidgetBillItem(id: "loan", title: "Home loan", amount: -31200, formattedAmount: "", dueDay: day, dueMonth: 12,
                   dueYear: 2026, status: status, accountId: "everyday")
}

// The words that run widest in other locales: a bill due today, an
// overdue bill, no bills, the source line, and the sync state, in every
// variant. Render with a localisation override to check one locale.
#Preview("Audit fallbacks", traits: .sizeThatFitsLayout) {
    let edges: [SignatureEntry] = [
        .sample(tab: .bills),
        .sample(tab: .bills) { $0.upcomingBills?[0] = firstBill(day: 7, status: .upcoming) },
        .sample(tab: .bills) { $0.upcomingBills?[0] = firstBill(day: 5, status: .overdue) },
        .sample(tab: .bills) { $0.upcomingBills = [] },
        SignatureEntry(date: SignatureSample.now, tab: .overview, figures: nil),
    ]
    VStack(spacing: 0) {
        ForEach(SignatureVariant.allCases, id: \.self) { variant in
            SignatureAuditSheet(variant: variant, families: [.systemSmall, .systemMedium], entries: edges)
        }
    }
}
