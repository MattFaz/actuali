import SwiftUI

/// Off by default, which keeps the app's own purple; on, a grid of the
/// Catppuccin accents. Turning it on starts at Mauve, the closest to that purple.
struct AccentColorPicker: View {
    @Binding var selection: CatppuccinAccent?

    private let columns = [GridItem(.adaptive(minimum: 40), spacing: 14)]

    private var isOn: Binding<Bool> {
        Binding(
            get: { selection != nil },
            set: { selection = Self.toggled(selection, on: $0) }
        )
    }

    /// Off clears the choice back to the app's purple; on keeps a choice
    /// already made, or starts at Mauve.
    nonisolated static func toggled(_ selection: CatppuccinAccent?, on: Bool) -> CatppuccinAccent? {
        on ? selection ?? .mauve : nil
    }

    var body: some View {
        Toggle("Catppuccin Accent", isOn: isOn.animation())
            .accessibilityIdentifier("displaySettings.accent.toggle")

        if let selection {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(CatppuccinAccent.allCases) { accent in
                        swatch(accent, selected: accent == selection)
                    }
                }
                Text("Catppuccin accents: Latte in light mode, Mocha in dark mode.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func swatch(_ accent: CatppuccinAccent, selected: Bool) -> some View {
        Button {
            selection = accent
        } label: {
            Circle()
                .fill(accent.color)
                .frame(width: 32, height: 32)
                .padding(3)
                .overlay {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.caption.bold())
                            .foregroundStyle(Color(uiColor: accent.onAccentUIColor))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: accent.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("displaySettings.accent.\(accent.rawValue)")
    }
}
