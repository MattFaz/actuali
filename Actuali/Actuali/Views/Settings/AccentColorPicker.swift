import SwiftUI

/// The Catppuccin accents as a grid of swatches, plus the app's own purple.
struct AccentColorPicker: View {
    @Binding var selection: CatppuccinAccent?

    private let columns = [GridItem(.adaptive(minimum: 40), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Accent Color")
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                swatch(nil, color: Color("AccentColor"), label: Text("Default"))
                ForEach(CatppuccinAccent.allCases) { accent in
                    swatch(accent, color: accent.color, label: Text(verbatim: accent.name))
                }
            }
            Text("Catppuccin accents: Latte in light mode, Mocha in dark mode.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func swatch(_ accent: CatppuccinAccent?, color: Color, label: Text) -> some View {
        let selected = selection == accent
        return Button {
            selection = accent
        } label: {
            Circle()
                .fill(color)
                .frame(width: 32, height: 32)
                .padding(3)
                .overlay {
                    if selected {
                        Circle().strokeBorder(color, lineWidth: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("displaySettings.accent.\(accent?.rawValue ?? "default")")
    }
}
