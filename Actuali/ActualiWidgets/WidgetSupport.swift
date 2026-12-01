import SwiftUI
import WidgetKit

extension WidgetFamily {
    /// The home screen families, plus `extra`, then Extra Large Portrait
    /// when both the SDK declares it and the runtime supports it.
    static func systemFamilies(adding extra: [WidgetFamily] = []) -> [WidgetFamily] {
        let base: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge] + extra
        // `canImport(..., _version:)` reads `-user-module-version`, not the Clang
        // `-underlying-version`. WidgetKit reports 749 in the iOS 27 SDK (Xcode 27.2):
        // System/Library/Frameworks/WidgetKit.framework/Modules/WidgetKit.swiftmodule/*.swiftinterface
        #if canImport(WidgetKit, _version: 749)
            if #available(iOS 27.0, *) {
                return base + [.systemExtraLargePortrait]
            }
        #elseif DEBUG
            #warning("No iOS 27 SDK: the Overview widget and Extra Large Portrait are excluded.")
        #else
            #error("Release builds need the iOS 27 SDK (Xcode 27). See AGENTS.md.")
        #endif
        return base
    }

    /// Older WidgetKit SDKs mark this family unavailable on iOS, so the
    /// comparison needs both the SDK gate and the runtime availability check.
    var isExtraLargePortrait: Bool {
        #if canImport(WidgetKit, _version: 749)
            if #available(iOS 27.0, *) {
                return self == .systemExtraLargePortrait
            }
        #endif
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
    /// Matches the Budget tab's row semantics: red when overspent, green
    /// otherwise, neutral when balances are hidden so the mask doesn't leak
    /// the sign.
    func availableColor(hidden: Bool) -> Color {
        hidden ? .primary : isOverspent ? .red : .green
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
