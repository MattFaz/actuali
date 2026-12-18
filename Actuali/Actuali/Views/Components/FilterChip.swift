import SwiftUI

/// Capsule chip styling shared by the Budget tab's check-in strip, the
/// transaction lists' status strip and the Bills calendar's filters, so the
/// strips can't drift apart.
extension View {
    func filterChip(isSelected: Bool, unselectedFill: Color = Color(.secondarySystemGroupedBackground)) -> some View {
        self
            .font(.footnote.weight(.semibold))
            // Mocha's pastel accents don't carry white text in dark mode.
            .foregroundStyle(isSelected
                ? Color(uiColor: CatppuccinAccent.persisted?.onAccentUIColor ?? .white)
                : Color.primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .modifier(FilterChipBackground(isSelected: isSelected, unselectedFill: unselectedFill))
            // Keep the compact capsule inside a full-size touch target.
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Liquid Glass on iOS 26, the selected chip tinted with the accent; a
/// stroked fill before that.
private struct FilterChipBackground: ViewModifier {
    let isSelected: Bool
    let unselectedFill: Color

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(
                isSelected ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                in: Capsule()
            )
        } else {
            content
                .background {
                    Capsule().fill(isSelected ? Color.accentColor : unselectedFill)
                }
                .overlay {
                    if !isSelected {
                        Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    }
                }
        }
    }
}
