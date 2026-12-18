import SwiftUI

/// Balance impact pills: one per budget category the last change
/// moved, showing the old balance, then the amount, then the new balance.
/// Driven by `BudgetStore.transactionImpactCues`; tapping dismisses them early.
struct TransactionImpactPopup: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    var body: some View {
        ViewThatFits(in: .vertical) {
            cards
            ScrollView {
                cards
            }
            // Lays out its own edges, so it opts out of the root side margin.
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: 300, alignment: .bottom)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var cards: some View {
        VStack(spacing: 8) {
            ForEach(budgetStore.transactionImpactCues) { cue in
                TransactionImpactCard(cue: cue)
            }
        }
    }
}

private struct TransactionImpactCard: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let cue: TransactionImpactCue

    private enum Stage {
        case before, change, after
    }

    @State private var stage = Stage.before

    /// The change's direction, colored like a balance: red or green, or
    /// Catppuccin's Red and Green while an accent is on, so a red or peach
    /// accent can't make money in read as money out.
    private var accent: Color {
        balanceColor(for: cue.deltaCents)
    }

    /// The month is named only when it isn't the current one, so a change to
    /// an older transaction doesn't look like it hit this month's balance.
    private var monthTitle: String? {
        cue.month == TransactionImpact.month(forDate: Transaction.yyyymmdd(from: Date())) ? nil : MonthPicker.title(for: cue.month, locale: locale)
    }

    private var value: String {
        switch stage {
        case .before: budgetStore.displayBalance(cue.balanceBeforeCents)
        case .change: (cue.deltaCents > 0 ? "+" : "") + budgetStore.displayBalance(cue.deltaCents)
        case .after: budgetStore.displayBalance(cue.balanceAfterCents)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(cue.categoryName)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
            if let monthTitle {
                Text(monthTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // One slot; each new value slides up into it.
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(stage == .before ? Color.primary : accent)
                .lineLimit(1)
                .id(stage)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .modifier(TransactionImpactGlass(tint: budgetStore.accent?.color ?? .accentColor))
        .contentShape(Capsule())
        .onTapGesture {
            budgetStore.dismissTransactionImpactCues()
        }
        // Staged holds; a newer change to the same category starts over.
        .task(id: cue) {
            stage = .before
            for (next, hold) in [(Stage.change, 900), (.after, 1300)] {
                try? await Task.sleep(for: .milliseconds(hold))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.32)) { stage = next }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(budgetStore.spokenImpactText(cue))
        .accessibilityHint(Text("Double-tap to dismiss"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("transactionImpactCue.\(cue.id)")
    }
}

/// A Liquid Glass capsule on iOS 26 and a material before that, with enough
/// backing to stay readable over list rows.
private struct TransactionImpactGlass: ViewModifier {
    /// Passed in, not read from `Color.accentColor`: glass resolves that to
    /// the asset's purple rather than the Catppuccin accent set with `.tint`.
    let tint: Color

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.tint(tint.opacity(0.18)).interactive(), in: .capsule)
            } else {
                content
                    .background(.regularMaterial, in: Capsule())
                    .background(tint.opacity(0.18), in: Capsule())
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
    }
}
