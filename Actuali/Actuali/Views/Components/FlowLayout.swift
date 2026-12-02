import SwiftUI

/// Lays its children out left to right and wraps to a new line when the row
/// is full, centering each line's children vertically. Oversized text wraps within
/// the available width; single-line chips truncate.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    private struct InlineSeparatorKey: LayoutValueKey {
        static let defaultValue = false
    }

    /// A separator is only visible when the adjacent items share a line.
    struct InlineSeparator: View {
        var body: some View {
            Text(verbatim: "•")
                .font(.caption)
                .foregroundStyle(Color.secondary.opacity(0.8))
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
                .accessibilityHidden(true)
                .layoutValue(key: InlineSeparatorKey.self, value: true)
        }
    }

    struct Line {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// The line breaks for the last width measured, so placement reuses the
    /// ones the reported height was computed from instead of breaking again.
    struct Cache {
        var width: CGFloat?
        var lines: [Line] = []
    }

    func makeCache(subviews _: Subviews) -> Cache {
        Cache()
    }

    private func size(of subview: LayoutSubviews.Element, in width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        guard ideal.width > width else { return ideal }
        let constrained = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: constrained.height)
    }

    private func lines(for width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) -> [Line] {
        if cache.width == width {
            return cache.lines
        }
        var lines = [Line()]
        for (index, subview) in subviews.enumerated() {
            let size = size(of: subview, in: width)
            if subview[InlineSeparatorKey.self] {
                guard let last = lines.last, !last.indices.isEmpty, index + 1 < subviews.count else { continue }
                let next = self.size(of: subviews[index + 1], in: width)
                if last.width + spacing * 2 + size.width + next.width > width {
                    // Wrap at the field boundary instead of leaving a bullet
                    // dangling at either edge of a line.
                    lines.append(Line())
                    continue
                }
            }
            if let last = lines.last, !last.indices.isEmpty, last.width + spacing + size.width > width {
                lines.append(Line())
            }
            let gap = lines[lines.count - 1].indices.isEmpty ? 0 : spacing
            lines[lines.count - 1].indices.append(index)
            lines[lines.count - 1].sizes.append(size)
            lines[lines.count - 1].width += gap + size.width
            lines[lines.count - 1].height = max(lines[lines.count - 1].height, size.height)
        }
        cache = Cache(width: width, lines: lines)
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let lines = lines(for: proposal.width ?? .infinity, subviews, &cache)
        let height = lines.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(lines.count - 1, 0))
        return CGSize(width: min(lines.map(\.width).max() ?? 0, proposal.width ?? .infinity), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        // The width `sizeThatFits` measured with, not `bounds`: that is only
        // as wide as the widest line, so breaking again there can wrap one
        // more line than the height allowed for.
        let lines = lines(for: proposal.width ?? .infinity, subviews, &cache)
        let placed = Set(lines.flatMap(\.indices))
        // SwiftUI may otherwise place omitted subviews at its default position.
        for index in subviews.indices where !placed.contains(index) {
            subviews[index].place(at: bounds.origin, proposal: .zero)
        }

        var y = bounds.minY
        for line in lines {
            var x = bounds.minX
            for (index, size) in zip(line.indices, line.sizes) {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (line.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }
}
