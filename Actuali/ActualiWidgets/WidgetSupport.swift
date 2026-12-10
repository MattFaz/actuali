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
        if family.isLarge {
            return Self.fitted
        }
        return switch family {
        case .systemSmall: small
        case .systemMedium: medium
        default: 0
        }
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

/// A category's Budget tab progress bar (CategoryProgressBar): the same
/// fill, colors and track, a point slimmer.
struct WidgetCategoryBar: View {
    let progress: WidgetCategoryProgress
    let style: WidgetProgressBarStyle

    var body: some View {
        let color = style.color(for: progress.state)
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(progress.state.trackColor(status: color, inverted: style.inverted))
                Capsule()
                    .fill(color)
                    .frame(width: geometry.size.width * progress.fill)
            }
        }
        // A point under the Budget tab's 5pt, so barred rows packed into a
        // widget keep some air between them.
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: progress.accessibilityLabel ?? String()))
        .accessibilityHidden(progress.accessibilityLabel == nil)
    }
}

extension View {
    /// Puts a category's bar under this row, as part of the row, so the
    /// widget fits fewer rows rather than crowd them. Draws nothing without
    /// a bar or with bars switched off (`style` nil).
    func categoryBar(_ progress: WidgetCategoryProgress?, style: WidgetProgressBarStyle?) -> some View {
        // Close under the row's text, so the bar reads as part of the row.
        VStack(alignment: .leading, spacing: 3) {
            self
            if let progress, let style {
                WidgetCategoryBar(progress: progress, style: style)
            }
        }
    }
}

/// The small grey icon and label at the top left of every widget. A widget
/// with a single headline figure (Net Worth, Monthly Spending, To Be
/// Budgeted) carries it right aligned on the same line, or under the label
/// in Small so the label never truncates to make room; `placeholder` takes
/// its place when there's no figure to show.
struct WidgetHeader: View {
    @Environment(\.widgetFamily) private var family

    let title: String
    let icon: String
    var figure: String?
    var figureColor: Color = .primary
    var placeholder: String?

    var body: some View {
        if family == .systemSmall, figure != nil || placeholder != nil {
            VStack(alignment: .leading, spacing: 2) {
                label(lineLimit: nil)
                if let figure {
                    figureText(figure)
                        .minimumScaleFactor(0.5)
                } else if let placeholder {
                    placeholderText(placeholder)
                }
            }
        } else if let figure {
            HeaderLine {
                label(lineLimit: 1)
                figureText(figure)
                    .minimumScaleFactor(HeaderLine.minimumScale)
            }
        } else if let placeholder {
            HeaderLine {
                label(lineLimit: 1)
                placeholderText(placeholder)
            }
        } else {
            label(lineLimit: 1)
        }
    }

    private func label(lineLimit: Int?) -> some View {
        Label {
            Text(title)
                .font(.caption.weight(.medium))
        } icon: {
            Image(systemName: icon)
                .font(.caption)
        }
        .foregroundStyle(.secondary)
        .lineLimit(lineLimit)
    }

    private func figureText(_ figure: String) -> some View {
        Text(figure)
            .font(.title2.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(figureColor)
    }

    private func placeholderText(_ placeholder: String) -> some View {
        Text(placeholder)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// The header's label on the leading edge and its figure on the trailing
/// edge, sharing a baseline. When both don't fit, each gives up width in
/// proportion to its size, but the figure never below what it needs at its
/// minimum scale, so the label truncates (down to its icon and an ellipsis)
/// before the figure would. An HStack can't express that floor: with the
/// figure prioritised Small's label vanishes, and without it the figure
/// truncates at large text sizes.
private struct HeaderLine: Layout {
    /// Low enough that the figure still fits beside the icon at the
    /// widget's largest text size; shipped Small used 0.4 for it.
    static let minimumScale: CGFloat = 0.35
    private static let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (label, figure) = dimensions(for: proposal.width, subviews)
        let ascent = max(label[.firstTextBaseline], figure[.firstTextBaseline])
        let descent = max(label.height - label[.firstTextBaseline], figure.height - figure[.firstTextBaseline])
        return CGSize(width: proposal.width ?? label.width + Self.spacing + figure.width, height: ascent + descent)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (label, figure) = dimensions(for: bounds.width, subviews)
        let ascent = max(label[.firstTextBaseline], figure[.firstTextBaseline])
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + ascent - label[.firstTextBaseline]),
            proposal: ProposedViewSize(width: label.width, height: nil)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - figure.width, y: bounds.minY + ascent - figure[.firstTextBaseline]),
            proposal: ProposedViewSize(width: figure.width, height: nil)
        )
    }

    private func dimensions(for width: CGFloat?, _ subviews: Subviews) -> (label: ViewDimensions, figure: ViewDimensions) {
        let label = subviews[0].sizeThatFits(.unspecified).width
        let figure = subviews[1].sizeThatFits(.unspecified).width
        var widths = (label: label, figure: figure)
        if let width, label + Self.spacing + figure > width {
            let available = max(width - Self.spacing, 0)
            let labelMinimum = subviews[0].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
            let share = max(available * figure / max(label + figure, 1), figure * Self.minimumScale)
            let figureWidth = min(share, max(available - labelMinimum, 0))
            widths = (available - figureWidth, figureWidth)
        }
        return (
            subviews[0].dimensions(in: ProposedViewSize(width: widths.label, height: nil)),
            subviews[1].dimensions(in: ProposedViewSize(width: widths.figure, height: nil))
        )
    }
}

/// The grey SF Symbol leading an account or summary row. A fixed 14pt
/// column lines the names up at the default text size, but above it the
/// symbols outgrow 14pt and run into the name, so there the column takes
/// the width of the widest one, banknote.
struct WidgetRowSymbol: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let systemName: String

    var body: some View {
        ZStack {
            if dynamicTypeSize > .large {
                Image(systemName: "banknote").hidden()
            }
            Image(systemName: systemName)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(width: dynamicTypeSize > .large ? nil : 14)
    }
}

/// As many of `items` as the height fits, in order, at standard spacing:
/// the longest prefix that fits wins, so trailing rows drop rather than clip
/// at any text size or device. Large and Extra Large Portrait lists use it
/// with WidgetRowLimits.fitted rows, so the height alone sets the count.
struct WidgetFittedRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    var spacing: CGFloat = 6
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach((1...max(items.count, 1)).reversed(), id: \.self) { count in
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(items.prefix(count), content: row)
                }
            }
        }
        // Claim the height before the Spacer under the list, or the parent
        // VStack splits it between them and drops a row that fits.
        .layoutPriority(1)
    }
}

/// A list row on one line: the name, then the date in grey on the right,
/// just before the amount. A transaction's category follows its name in
/// grey; a bill's status dot leads the name.
struct WidgetDatedRow: View {
    let title: String
    /// The category's labels, longest first; the row shows the first that
    /// fits beside the name, or none, rather than cut one mid-glyph.
    var categoryLabels: [String] = []
    let date: String
    let amount: String
    let amountColor: Color
    var dot: Color?

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 6, height: 6)
                    // The shipped 8pt gap between dot and name.
                    .padding(.trailing, 2)
            }
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
            if !categoryLabels.isEmpty {
                ViewThatFits(in: .horizontal) {
                    ForEach(categoryLabels, id: \.self) { label in
                        Text(label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Color.clear.frame(width: 0, height: 0)
                }
                // The name keeps its width before the category gets any.
                .layoutPriority(-1)
            }
            Spacer(minLength: 4)
            // Truncate the name, never the date or amount.
            Text(date)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Text(amount)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
                .foregroundStyle(amountColor)
        }
    }
}

extension WidgetTransaction {
    /// Income green, outflow red, as the widget design standard sets.
    /// Hidden balances stay neutral so the sign does not leak.
    func amountColor(hidden: Bool) -> Color {
        hidden || amount == 0 ? .primary : amount > 0 ? .green : .red
    }

    func formattedDate(locale: Locale) -> String {
        WidgetDateFormatting.shortDate(date, locale: locale) ?? ""
    }

    /// Largest Transactions Small's caption under the payee: category and
    /// date, or just the date for a hidden category.
    func detail(locale: Locale) -> String {
        [categoryName, formattedDate(locale: locale)]
            .compactMap(\.self)
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

extension WidgetBillItem {
    /// "Nov 5", falling back to month/day if the parts don't make a date.
    func formattedDueDate(locale: Locale) -> String {
        WidgetDateFormatting.shortDate(dueYear * 10000 + dueMonth * 100 + dueDay, locale: locale)
            ?? "\(dueMonth)/\(dueDay)"
    }

    /// The status dot: red when due today or overdue, orange when upcoming.
    /// Kept apart from the amount, which stays grey until due.
    var statusColor: Color {
        status.isDueOrOverdue ? .red : .orange
    }

    /// Income schedules read green, as in the Schedules list, so a paycheck
    /// is not mistaken for a bill; bills by status, grey until due. Hidden
    /// balances stay neutral so the sign does not leak.
    func amountColor(hidden: Bool) -> Color {
        if hidden {
            return .primary
        }
        if amount > 0 {
            return .green
        }
        return switch status {
        case .overdue: .red
        case .due: .orange
        case .upcoming: .secondary
        }
    }
}
