import SwiftUI
import WidgetKit

/// Shared layout for single-metric widgets supporting Home Screen and Lock Screen
/// accessory families (Net Worth, To Be Budgeted).
struct AccessoryAmountView: View {
    @Environment(\.widgetFamily) private var family
    let icon: String
    let label: String
    let value: String?
    let placeholder: String
    let inlineFormat: String
    let color: Color
    let updateDate: Date

    var body: some View {
        switch family {
        case .accessoryCircular:
            circularLayout
        case .accessoryRectangular:
            rectangularLayout
        case .accessoryInline:
            inlineLayout
        default:
            smallLayout
                .containerBackground(.fill.tertiary, for: .widget)
        }
    }

    /// The figure sits under the header label, with the footer at the
    /// bottom.
    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 2) {
            WidgetHeader(title: label, icon: icon, figure: value, figureColor: color, placeholder: placeholder)
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: updateDate)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var circularLayout: some View {
        VStack(spacing: 1) {
            Image(systemName: icon)
                .font(.caption)
            if let value {
                Text(value)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
            } else {
                Text("—")
                    .font(.caption)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var rectangularLayout: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let value {
                Text(value)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            } else {
                Text(placeholder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var inlineLayout: some View {
        Group {
            if let value {
                Text(String(format: inlineFormat, value))
            } else {
                Text(String(format: inlineFormat, "—"))
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}
