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
