import SwiftUI
import UIKit

/// How a Bills Calendar item looks as a tile and as the bill card's circle: its glyph (the
/// schedule's chosen emoji, else a monogram of its name) on a soft tint of a Catppuccin accent.
struct BillTileStyle: Equatable {
    /// The accents an item can hash to. Red, maroon and flamingo are held out because the red
    /// family reads as overdue; green because it already means paid or money in.
    static let palette: [CatppuccinAccent] = CatppuccinAccent.allCases.filter {
        ![.red, .maroon, .flamingo, .green].contains($0)
    }

    static let lightFillOpacity = 0.16
    static let darkFillOpacity = 0.20
    /// How much of the Latte accent is kept for a light-mode monogram; the rest is black, which
    /// is what lifts every accent in `palette` (and red) over 3:1 against its own fill.
    private static let lightMonogramKeep: CGFloat = 0.6

    let monogram: String
    let emoji: String?
    /// The item's own tint: the one the user chose, else blue for income, else its hash.
    let accent: CatppuccinAccent
    /// Set on a day tile when any item on that day is missed.
    var isOverdue = false

    var glyph: String {
        emoji ?? monogram
    }

    /// What the tile is drawn in: red on an overdue day, whatever the items' own tints.
    var tint: CatppuccinAccent {
        isOverdue ? .red : accent
    }

    private init(monogram: String, emoji: String?, accent: CatppuccinAccent) {
        self.monogram = monogram
        self.emoji = emoji.flatMap { IconChoice.isEmoji($0) ? $0 : nil }
        self.accent = accent
    }

    /// A schedule's tile from what identifies it; the editor previews with this before it has an
    /// item. A chosen `tint` wins; otherwise income (Alex, 30 Dec 2026) takes the blue accent
    /// instead of its hash. Any accent can be chosen: the holdouts only govern the hash.
    init(scheduleId: String, title: String, isIncome: Bool, emoji: String?, tint: CatppuccinAccent? = nil) {
        self.init(
            monogram: Self.monogram(for: title), emoji: emoji,
            accent: tint ?? (isIncome ? .blue : Self.hashedAccent(key: scheduleId))
        )
    }

    /// `emojis` and `tints` are the synced tile choices by schedule id; card items never have one.
    init(item: BillCalendarItem, emojis: [String: String] = [:], tints: [String: CatppuccinAccent] = [:]) {
        if let schedule = item.scheduleSummary {
            self.init(
                scheduleId: schedule.id, title: item.title, isIncome: item.amount > 0,
                emoji: emojis[schedule.id], tint: tints[schedule.id]
            )
        } else {
            self.init(
                monogram: Self.monogram(for: item.accountName ?? item.title), emoji: nil,
                accent: Self.hashedAccent(key: item.accountId ?? item.id)
            )
        }
    }

    /// The tile for a day: its FIRST item in `BillsCalendarEngine`'s day order, in red when ANY
    /// item on the day is missed. Nil for an empty day.
    static func day(
        _ items: [BillCalendarItem], emojis: [String: String] = [:], tints: [String: CatppuccinAccent] = [:]
    ) -> BillTileStyle? {
        guard let first = items.first else { return nil }
        var style = BillTileStyle(item: first, emojis: emojis, tints: tints)
        style.isOverdue = items.contains { $0.status == .missed }
        return style
    }

    /// The first letter or digit of `name`, uppercased to a single character ("ß" gives "S"),
    /// or "?" when it has none.
    static func monogram(for name: String) -> String {
        guard let first = name.first(where: { $0.isLetter || $0.isWholeNumber }),
              let upper = first.uppercased().first else { return "?" }
        return String(upper)
    }

    /// FNV-1a, since Swift's `Hasher` is seeded differently on every launch and a tile's color
    /// must not change between them.
    static func stableHash(_ key: String) -> UInt32 {
        key.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }

    static func hashedAccent(key: String) -> CatppuccinAccent {
        palette[Int(stableHash(key) % UInt32(palette.count))]
    }

    // MARK: - Colors

    static func fillUIColor(_ accent: CatppuccinAccent, in style: UIUserInterfaceStyle) -> UIColor {
        let dark = style == .dark
        return resolved(accent, in: style).withAlphaComponent(dark ? darkFillOpacity : lightFillOpacity)
    }

    /// Mocha at full strength in dark mode; a darkened Latte in light mode, where the plain
    /// accent is too pale for a letter on its own tint.
    static func monogramUIColor(_ accent: CatppuccinAccent, in style: UIUserInterfaceStyle) -> UIColor {
        let base = resolved(accent, in: style)
        guard style != .dark else { return base }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        base.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return UIColor(
            red: red * lightMonogramKeep, green: green * lightMonogramKeep, blue: blue * lightMonogramKeep, alpha: 1
        )
    }

    private static func resolved(_ accent: CatppuccinAccent, in style: UIUserInterfaceStyle) -> UIColor {
        accent.uiColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }

    private static func dynamic(_ color: @escaping (UIUserInterfaceStyle) -> UIColor) -> Color {
        Color(uiColor: UIColor { color($0.userInterfaceStyle == .dark ? .dark : .light) })
    }

    var fill: Color {
        Self.dynamic { Self.fillUIColor(tint, in: $0) }
    }

    var glyphColor: Color {
        Self.dynamic { Self.monogramUIColor(tint, in: $0) }
    }

    /// The glyph as drawn in the tile, the bill card's circle and the editor preview. A `size`
    /// pins the card's fixed point size (an emoji draws 2 pt larger); without one it follows Dynamic Type.
    func glyphText(size: CGFloat? = nil) -> some View {
        let font: Font = if let size {
            .system(size: emoji == nil ? size : size + 2, weight: .bold)
        } else {
            emoji == nil ? .body.weight(.bold) : .title3
        }
        return Text(verbatim: glyph)
            .font(font)
            .foregroundStyle(glyphColor)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    /// The tile's day number: red and bold on an overdue day, otherwise left to the caller.
    var overdueDayColor: Color? {
        isOverdue ? CatppuccinAccent.red.color : nil
    }
}
