import SwiftUI

extension View {
    /// Liquid Glass for a surface that floats over content (toast, action bar,
    /// overlay card) on iOS 26, and the material plus shadow it replaces
    /// before that. Glass draws its own depth, so the shadow is fallback-only.
    func floatingGlass(in shape: some Shape, fallback: Material = .regularMaterial) -> some View {
        modifier(FloatingGlass(shape: shape, fallback: fallback))
    }
}

private struct FloatingGlass<S: Shape>: ViewModifier {
    let shape: S
    let fallback: Material

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(fallback, in: shape)
                .shadow(radius: 4)
        }
    }
}

extension View {
    /// A bar pinned over scrolling content. On iOS 26 a `safeAreaBar`, so the
    /// system's scroll edge effect softens what passes under it and its
    /// controls float on their own glass; the opaque `fallback` before that.
    @ViewBuilder
    func pinnedBar(
        edge: VerticalEdge,
        fallback: AnyShapeStyle = AnyShapeStyle(.bar),
        @ViewBuilder _ content: () -> some View
    ) -> some View {
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0) {
                content().background(fallback)
            }
        }
    }

    /// Without what iOS 26 draws where a scroll view meets the bar above it.
    @ViewBuilder
    func topScrollEdgeEffectHidden() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }

    /// An interactive glass `shape` for a control in a pinned bar on iOS 26,
    /// where content passes under it; `otherwise` gives its look before that.
    @ViewBuilder
    func glassOnIOS26(in shape: some Shape, @ViewBuilder otherwise: (Self) -> some View) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            otherwise(self)
        }
    }

    /// Glass buttons for a floating action bar on iOS 26, bordered before. A
    /// prominent one's label takes the accent's own text colour, since white
    /// doesn't read on Mocha's pastel accents in dark mode.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                buttonStyle(.glassProminent).foregroundStyle(CatppuccinAccent.onPersistedAccent)
            } else {
                buttonStyle(.glass)
            }
        } else {
            if prominent {
                buttonStyle(.borderedProminent).foregroundStyle(CatppuccinAccent.onPersistedAccent)
            } else {
                buttonStyle(.bordered)
            }
        }
    }
}

extension View {
    /// A hero card: accent-tinted Liquid Glass on iOS 26, standing in for
    /// Actua's tinted container, and the same tint as a fill before that.
    func heroGlass() -> some View {
        modifier(HeroGlass())
    }
}

private struct HeroGlass: ViewModifier {
    private let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(Color.accentColor.opacity(0.18)), in: shape)
        } else {
            content.background(Color.accentColor.opacity(0.12), in: shape)
        }
    }
}

extension View {
    /// A pinned section header: an opaque bar before iOS 26. On iOS 26 just the
    /// title, as the pinned bar around it softens or hides the rows under it.
    @ViewBuilder
    func glassSectionBar(fill: Color) -> some View {
        let padded = padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
        if #available(iOS 26.0, *) {
            padded
        } else {
            padded.background(fill)
        }
    }
}

extension View {
    /// A non-interactive glass card on iOS 26 for a summary that sits over
    /// scrolling content, and the flat `fill` it replaces before that.
    @ViewBuilder
    func glassSurface(in shape: some Shape, fill: Color) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(fill, in: shape)
        }
    }
}

enum LiquidGlass {
    /// iOS 26 and later, where the top panels are glass and the system softens
    /// whatever scrolls beneath them.
    nonisolated static var isAvailable: Bool {
        if #available(iOS 26.0, *) {
            true
        } else {
            false
        }
    }
}
