import SwiftUI
import WidgetKit

extension WidgetFamily {
    /// The home screen families, plus `extra`, then Extra Large Portrait
    /// where the OS has it.
    static func systemFamilies(adding extra: [WidgetFamily] = []) -> [WidgetFamily] {
        let base: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge] + extra
        if #available(iOS 27.0, *) {
            return base + [.systemExtraLargePortrait]
        }
        return base
    }

    /// `systemExtraLargePortrait` is iOS 27-only, so it's matched behind
    /// `#available` rather than a `switch` case.
    var isExtraLargePortrait: Bool {
        if #available(iOS 27.0, *) {
            return self == .systemExtraLargePortrait
        }
        return false
    }

    /// Large or Extra Large Portrait, the families that show full lists.
    var isLarge: Bool {
        self == .systemLarge || isExtraLargePortrait
    }
}

extension WidgetRowLimits {
    /// The row count for `family`; accessory families list nothing.
    func rows(for family: WidgetFamily) -> Int {
        if family.isExtraLargePortrait {
            return extraLargePortrait
        }
        return switch family {
        case .systemSmall: small
        case .systemMedium: medium
        case .systemLarge: large
        default: 0
        }
    }
}

extension WidgetCategoryBalance {
    /// The app's color for this category's status, custom or default, as the
    /// Budget tab shows it. Neutral when balances are hidden so the mask
    /// doesn't leak the status. Placeholders and snapshots from before
    /// statuses were carried fall back to red when overspent, green otherwise.
    func availableColor(
        hidden: Bool,
        statusColors: [CategoryProgressState: WidgetColor],
        colorScheme: ColorScheme
    ) -> Color {
        if hidden {
            return .primary
        }
        guard let color = status.flatMap({ statusColors[$0] }) else {
            return isOverspent ? .red : .green
        }
        let components = colorScheme == .dark ? color.dark : color.light
        return Color(
            .sRGB,
            red: components.red,
            green: components.green,
            blue: components.blue,
            opacity: components.alpha
        )
    }
}

extension WidgetTransaction {
    /// Income green, outflow red, as the widget design standard sets.
    /// Hidden balances stay neutral so the sign does not leak.
    func amountColor(hidden: Bool) -> Color {
        hidden || amount == 0 ? .primary : amount > 0 ? .green : .red
    }
}

extension WidgetBillItem {
    /// The status dot: overdue red, due orange, upcoming secondary.
    var statusColor: Color {
        switch status {
        case .overdue: .red
        case .due: .orange
        case .upcoming: .secondary
        }
    }

    /// Income schedules read green, as in the Schedules list, so a paycheck
    /// is not mistaken for a bill. Hidden balances stay neutral so the sign does not leak.
    func amountColor(hidden: Bool) -> Color {
        hidden ? .primary : amount > 0 ? .green : statusColor
    }
}

/// The "Updated 5 minutes ago" line at the foot of every widget.
struct WidgetUpdatedFooter: View {
    @Environment(\.locale) private var locale

    let date: Date

    var body: some View {
        Text(String(
            format: String(localized: "Updated %@", locale: locale),
            WidgetDateFormatting.relative(date, locale: locale)
        ))
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
}
