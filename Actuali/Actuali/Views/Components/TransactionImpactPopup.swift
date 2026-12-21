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

struct TransactionImpactCard: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let cue: TransactionImpactCue

    enum Stage {
        case before, change, after

        static let transitions: [(stage: Stage, hold: Double)] = [(.change, 0.9), (.after, 1.3)]
        static let animationSeconds = 0.32

        func value(for cue: TransactionImpactCue, accent: CatppuccinAccent? = nil, format: (Int) -> String) -> (text: String, color: Color) {
            switch self {
            case .before: (format(cue.balanceBeforeCents), .primary)
            case .change: ((cue.deltaCents > 0 ? "+" : "") + format(cue.deltaCents), balanceColor(for: cue.deltaCents, accent: accent))
            case .after: (format(cue.balanceAfterCents), accent != nil || cue.balanceAfterCents < 0 ? balanceColor(for: cue.balanceAfterCents, accent: accent) : .primary)
            }
        }
    }

    @State private var stage = Stage.before

    /// The month is named only when it isn't the current one, so a change to
    /// an older transaction doesn't look like it hit this month's balance.
    private var monthTitle: String? {
        cue.month == TransactionImpact.month(forDate: Transaction.yyyymmdd(from: Date())) ? nil : MonthPicker.title(for: cue.month, locale: locale)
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
            let value = stage.value(for: cue, accent: budgetStore.accent, format: budgetStore.displayBalance)
            Text(value.text)
                .font(.headline.monospacedDigit())
                .foregroundStyle(value.color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
                .id(stage)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .modifier(TransactionImpactGlass(tint: budgetStore.accent?.color))
        .contentShape(Capsule())
        .onTapGesture {
            budgetStore.dismissTransactionImpactCues()
        }
        // Staged holds; a newer change to the same category starts over.
        .task(id: cue) {
            stage = .before
            for (next, hold) in Stage.transitions {
                try? await Task.sleep(for: .seconds(hold))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: Stage.animationSeconds)) { stage = next }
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
    let tint: Color?

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                content
                    .background(Color(.systemBackground).opacity(0.8), in: .capsule)
                    .glassEffect(.regular.tint((tint ?? .accentColor).opacity(0.18)).interactive(), in: .capsule)
            } else {
                content
                    .background(.regularMaterial, in: .capsule)
                    .background((tint ?? .clear).opacity(0.18), in: .capsule)
                    .background(Color(.systemBackground).opacity(0.6), in: .capsule)
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
    }
}
