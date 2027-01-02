import AppIntents
import SwiftUI
import WidgetKit

// The Signature compositions, built to the Signature Widget Design Standard
// v2. Every size reads the one token set below; a value changes here once
// and flows to every tab and size (the standard's section 3).

// MARK: - Tokens

enum SignatureToken {
    static let padVertical: CGFloat = 15
    static let padHorizontal: CGFloat = 18
    static let headerHeight: CGFloat = 18
    static let gapAfterHeader: CGFloat = 10
    /// Medium and Large density, and Small, where the gap is a section gap.
    static let gapAfterHeaderDense: CGFloat = 8
    static let sectionGap: CGFloat = 10
    static let denseSectionGap: CGFloat = 8
    static let minClearance: CGFloat = 14
    static let boxPadVertical: CGFloat = 11
    static let boxPadHorizontal: CGFloat = 13
    static let rowHeight: CGFloat = 30
    static let rowPadVertical: CGFloat = 6
    static let tabBarHeight: CGFloat = 31
    static let tabRadius: CGFloat = 12
    static let tabSpacing: CGFloat = 7
    static let boxRadius: CGFloat = 16
    static let sideTile = CGSize(width: 132, height: 76)
    static let tileHeight: CGFloat = 76
    static let tileSpacing: CGFloat = 7
    static let heroRowSpacing: CGFloat = 10
    static let barHeight: CGFloat = 7
    static let spendingPanelHeight: CGFloat = 62
    static let compactPanelHeight: CGFloat = 35
    static let paydayPanelHeight: CGFloat = 62
    static let dotSize: CGFloat = 7

    // Type scale (5): the only sizes used.
    static let hero: CGFloat = 32
    static let tileAmount: CGFloat = 19
    static let rowAmount: CGFloat = 14
    static let rowName: CGFloat = 13.5
    static let header: CGFloat = 13
    static let heroSub: CGFloat = 12
    static let tabLabel: CGFloat = 12
    static let rowDetail: CGFloat = 12
    static let secondary: CGFloat = 11
    static let label: CGFloat = 10.5
    static let smallTileLabel: CGFloat = 10
}

// MARK: - Theme

private extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255,
            opacity: opacity
        )
    }
}

/// A variant's colour values (the standard's 6.1 and 6.6), or the accented
/// values (6.4, 6.8) when the system tints the widget. Dark is dark in both
/// appearances; Dynamic takes Dark's values in Dark Mode, and Old Money takes
/// an emerald after-dark form of its own palette.
struct SignatureTheme {
    let ground: [Color]
    let frame: Color
    /// Old Money's fine brass line inside the frame edge.
    let hairline: Color?
    let ink: Color
    let muted: Color
    let accent: Color
    let glassFill: Color
    let glassBorder: Color
    let activeTabFill: Color
    let activeTabText: Color
    let bar: [Color]
    let barTrack: Color
    let divider: Color
    let serifAmounts: Bool
    let accented: Bool

    /// State colours (6.2), the same in every variant.
    let red: Color
    /// Red for text (an over-budget figure, a negative To Budget): #E05260
    /// misses the 4.5:1 body floor on every ground (6.3, 6.8), so text takes
    /// the nearest red that holds it there and on glass; bars and dots keep
    /// the 6.2 red.
    let redText: Color
    let orange: Color
    let grey: Color
    /// The bar fill on glass (the spending panel), whose track sits lighter
    /// than the ground's; nil keeps `bar` there too.
    var glassBar: [Color]?

    static func make(_ variant: SignatureVariant, accented: Bool, colorScheme: ColorScheme) -> SignatureTheme {
        if accented {
            // Content renders white, the system supplies the backdrop; the
            // accent group (active pill, bar fills, To Budget) takes the tint.
            return SignatureTheme(
                ground: [.clear], frame: .clear, hairline: nil,
                ink: .white, muted: .white.opacity(0.88), accent: .white,
                glassFill: .white.opacity(0.22), glassBorder: .white.opacity(0.42),
                activeTabFill: .white.opacity(0.38), activeTabText: .white,
                bar: [.white], barTrack: .white.opacity(0.22), divider: .white.opacity(0.3),
                serifAmounts: variant == .oldMoney, accented: true,
                red: .white, redText: .white, orange: .white, grey: .white.opacity(0.88)
            )
        }
        let red = Color(hex: 0xe05260), orange = Color(hex: 0xf5a623), grey = Color(hex: 0x8e8e93)
        // Light grounds: 4.6:1 at Light's and Old Money's darkest stop, on glass too.
        let redOnLight = Color(hex: 0xa91e2c)
        switch (variant, colorScheme) {
        case (.dark, _), (.dynamic, .dark):
            // The track over glass is lighter than the ground's, and the bar's
            // leading purple measures 1.55:1 on it at the lightest ground stop
            // (1.67 at the midpoint, 1.80 at the darkest). On glass that stop
            // is lifted in its own hue to #9a81d5: 3.07, 3.30 and 3.57:1. The
            // trailing violet already holds 4.07:1 at worst and stays.
            let violet = Color(hex: 0xb794f6)
            return SignatureTheme(
                ground: [Color(hex: 0x1d1433), Color(hex: 0x241743), Color(hex: 0x2e1a56)],
                frame: violet.opacity(0.28), hairline: nil,
                ink: Color(hex: 0xf5f2fa), muted: Color(hex: 0xb9aed6), accent: violet,
                glassFill: violet.opacity(0.10), glassBorder: violet.opacity(0.20),
                activeTabFill: Color(hex: 0x6b46c1), activeTabText: .white,
                bar: [Color(hex: 0x6b46c1), violet], barTrack: violet.opacity(0.14), divider: violet.opacity(0.16),
                serifAmounts: false, accented: false, red: red, redText: Color(hex: 0xe77b86), orange: orange, grey: grey,
                glassBar: [Color(hex: 0x9a81d5), violet]
            )
        case (.dynamic, _):
            let purple = Color(hex: 0x6b46c1)
            return SignatureTheme(
                ground: [Color(hex: 0xfaf8fd), Color(hex: 0xf1ecfa), Color(hex: 0xe6dbf7)],
                frame: purple.opacity(0.25), hairline: nil,
                // Muted is #655A87 in the standard; that's 3.97:1 on glass at
                // the darkest stop, so it takes the nearest value that holds 4.5.
                ink: Color(hex: 0x1d1433), muted: Color(hex: 0x5b5179), accent: purple,
                glassFill: purple.opacity(0.13), glassBorder: purple.opacity(0.30),
                activeTabFill: purple, activeTabText: .white,
                bar: [purple], barTrack: purple.opacity(0.12), divider: purple.opacity(0.16),
                serifAmounts: false, accented: false, red: red, redText: redOnLight, orange: orange, grey: grey
            )
        case (.oldMoney, .dark):
            // The palette after dark: its emerald becomes the ground, its
            // ivory the text; the frame's brass and the serif stay. Muted and
            // red text take the nearest values that hold 4.5:1 on the ground
            // and on glass. The accent (To Budget's hero and tile, its only
            // uses) is the light form's gold lifted in the same hue: 4.03:1 on
            // the ground, 3.30:1 on glass, over the 3:1 large-text floor. The
            // bar fill and the red and grey state colours are lifted in their
            // hues to hold 3:1 on the bar track and on the ground (bar 3.05,
            // red 3.07 on the track; grey dots 4.41 on the ground). The track
            // over glass is lighter, so the spending bar there takes its own
            // gold, lifted again in the same hue: #e0c06d, 3.05:1 on that
            // track (the ground's gold measured 2.54). Red never fills a bar
            // on glass, so it keeps one value.
            let emerald = Color(hex: 0x14532d), brass = Color(hex: 0xa37f22), ivory = Color(hex: 0xf7f3e8)
            return SignatureTheme(
                ground: [emerald],
                frame: brass.opacity(0.7), hairline: brass.opacity(0.45),
                ink: ivory, muted: Color(hex: 0xc5d0bf), accent: Color(hex: 0xd4a630),
                glassFill: ivory.opacity(0.08), glassBorder: ivory.opacity(0.18),
                activeTabFill: ivory, activeTabText: emerald,
                bar: [Color(hex: 0xd7ad3f)], barTrack: ivory.opacity(0.14), divider: ivory.opacity(0.16),
                serifAmounts: true, accented: false, red: Color(hex: 0xf29ba2), redText: Color(hex: 0xf8bcc2), orange: orange,
                grey: Color(hex: 0xb0b5ba), glassBar: [Color(hex: 0xe0c06d)]
            )
        case (.oldMoney, _):
            let emerald = Color(hex: 0x14532d), brass = Color(hex: 0xa37f22)
            return SignatureTheme(
                ground: [Color(hex: 0xf7f3e8), Color(hex: 0xf1ecdb), Color(hex: 0xe9e1c8)],
                frame: brass.opacity(0.7), hairline: brass.opacity(0.45),
                // Muted (#5D7263) and brass as text (#A37F22) take the nearest
                // values that hold 4.5:1 and 3:1 (To Budget is large text) at the
                // darkest stop and on glass; the frame and bars keep the brass.
                // On the track over glass the brass end of the bar measures
                // 2.25:1 at the darkest stop (2.48 at the midpoint, 2.62 at the
                // lightest), so the glass bar darkens it in the same hue to
                // #886a1c: 3.06, 3.38 and 3.56:1. The emerald stop holds 5.48 at
                // worst and stays.
                ink: emerald, muted: Color(hex: 0x4f6154), accent: Color(hex: 0x94731f),
                glassFill: emerald.opacity(0.06), glassBorder: emerald.opacity(0.18),
                activeTabFill: emerald, activeTabText: Color(hex: 0xf7f3e8),
                bar: [emerald, brass], barTrack: emerald.opacity(0.10), divider: emerald.opacity(0.14),
                serifAmounts: true, accented: false, red: red, redText: redOnLight, orange: orange, grey: grey,
                glassBar: [emerald, Color(hex: 0x886a1c)]
            )
        }
    }

    /// Heroes and amounts: serif in Old Money, sans elsewhere (6.6).
    func amountFont(_ size: CGFloat, weight: Font.Weight) -> Font {
        .system(size: size, weight: weight, design: serifAmounts ? .serif : .default)
    }
}

// MARK: - Root

struct SignatureWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetContentMargins) private var margins
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    let entry: SignatureEntry
    let variant: SignatureVariant

    var body: some View {
        let theme = SignatureTheme.make(variant, accented: renderingMode == .accented, colorScheme: colorScheme)
        SignatureLayout(
            entry: entry, family: family, theme: theme, locale: locale,
            rowScale: Self.rowScale(dynamicTypeSize), axDrop: Self.axDrop(dynamicTypeSize),
            insets: insets
        )
        // The page padding token is measured from the widget's edge: system
        // margins stay on, and the padding tops them up to 15 / 18 where
        // they're smaller (they're never removed).
        .padding(.top, max(insets.top - margins.top, 0))
        .padding(.bottom, max(insets.bottom - margins.bottom, 0))
        .padding(.leading, max(insets.leading - margins.leading, 0))
        .padding(.trailing, max(insets.trailing - margins.trailing, 0))
        .containerBackground(for: .widget) {
            ZStack {
                LinearGradient(colors: theme.ground, startPoint: .topLeading, endPoint: .bottomTrailing)
                ContainerRelativeShape().strokeBorder(theme.frame, lineWidth: variant == .oldMoney ? 1.5 : 1)
                if let hairline = theme.hairline {
                    ContainerRelativeShape().inset(by: 4).strokeBorder(hairline, lineWidth: 0.75)
                }
            }
        }
        .widgetURL(URL(string: "actuali://budget"))
    }

    private var insets: EdgeInsets {
        EdgeInsets(
            top: max(margins.top, SignatureToken.padVertical), leading: max(margins.leading, SignatureToken.padHorizontal),
            bottom: max(margins.bottom, SignatureToken.padVertical), trailing: max(margins.trailing, SignatureToken.padHorizontal)
        )
    }

    /// Rows hold the type scale until the ladder engages (11.1, 11.2): the
    /// budgets leave 3 points of growth at XL Overview, so any earlier step
    /// up would drop rows before AX 4. Fixed boxes never grow.
    static func rowScale(_ size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .accessibility5: 1.75
        case .accessibility4: 1.3
        default: 1
        }
    }

    /// Rows the ladder drops before fitting starts: one at AX 4, two at AX 5.
    static func axDrop(_ size: DynamicTypeSize) -> Int {
        switch size {
        case .accessibility5: 2
        case .accessibility4: 1
        default: 0
        }
    }
}

/// Which composition a family gets (2.2, 2.4, 9.2, 9.3).
enum Composition {
    case xl, large, medium, small

    init(_ family: WidgetFamily) {
        self = switch family {
        case .systemSmall: .small
        case .systemMedium: .medium
        default: family.isExtraLargePortrait ? .xl : .large
        }
    }

    /// List caps: XL is Extra Large Portrait, with the raised caps (2.2).
    var accountCap: Int {
        self == .xl ? 6 : 2
    }

    var categoryCap: Int {
        self == .xl ? 8 : 4
    }

    /// Large lists the next 4 bills in one list; XL groups them by payday.
    var billCap: (pre: Int, after: Int) {
        self == .xl ? (4, 4) : (4, 0)
    }
}

struct SignatureLayout: View {
    let entry: SignatureEntry
    let family: WidgetFamily
    let theme: SignatureTheme
    let locale: Locale
    let rowScale: CGFloat
    let axDrop: Int
    let insets: EdgeInsets

    private var composition: Composition {
        Composition(family)
    }

    var body: some View {
        if let figures = entry.figures {
            let parts = SignatureParts(
                figures: figures, theme: theme, locale: locale, monthDate: figures.monthName, rowScale: rowScale,
                composition: composition
            )
            switch composition {
            case .small:
                tabbed(gapAfterHeader: SignatureToken.gapAfterHeaderDense) { parts.smallHero(entry.tab) }
            case .medium:
                medium(parts)
            case .large, .xl:
                ladder(parts)
            }
        } else {
            syncState
        }
    }

    // MARK: Structure

    /// Header, content, at least the minimum clearance, tab bar.
    private func tabbed(gapAfterHeader: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            monthHeader
                .padding(.bottom, gapAfterHeader)
            content()
            Spacer(minLength: SignatureToken.minClearance)
            tabBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The hero row centred between the widget's top edge and the tab bar
    /// (9.2): centred in the content area, then lifted by half the top
    /// inset so the gaps measure from the edge.
    private func medium(_ parts: SignatureParts) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            parts.heroRow(entry.tab)
                .offset(y: -insets.top / 2)
            Spacer(minLength: SignatureToken.minClearance)
            tabBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// XL and Large: the AX ladder's caps first, then one row at a time in
    /// the tab's drop order until the content clears the tab bar by the
    /// minimum, so a smaller device drops rows instead of clipping (2.4).
    private func ladder(_ parts: SignatureParts) -> some View {
        let gap = composition == .large ? SignatureToken.gapAfterHeaderDense : SignatureToken.gapAfterHeader
        let steps = SignatureLadder.steps(from: startCaps(parts.figures), dropOrder: dropOrder)
        // Header and hero row never drop, so only what's under them is refitted.
        return VStack(alignment: .leading, spacing: 0) {
            monthHeader
                .padding(.bottom, gap)
            parts.heroRow(entry.tab)
            ViewThatFits(in: .vertical) {
                ForEach(steps.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 0) {
                        parts.content(entry.tab, caps: steps[index])
                        Spacer(minLength: SignatureToken.minClearance)
                    }
                }
            }
            tabBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func startCaps(_ figures: SignatureFigures) -> [Int] {
        switch entry.tab {
        case .overview:
            return [max(min(figures.accounts.count, composition.accountCap) - axDrop, 0)]
        case .budget:
            return [max(min(figures.categories.count, composition.categoryCap) - axDrop, 0)]
        case .bills:
            if composition == .xl, figures.payday != nil {
                // After Payday rows go first (11.2), then pre-payday rows.
                let after = min(figures.afterBills.count, composition.billCap.after)
                let pre = min(figures.preBills.count, composition.billCap.pre)
                return [max(pre - max(axDrop - after, 0), 0), max(after - axDrop, 0)]
            }
            // One list, soonest first: the next bills whatever the payday.
            let cap = composition.billCap.pre + composition.billCap.after
            return [max(min(figures.bills.count, cap) - axDrop, 0), 0]
        }
    }

    /// Index order the ladder empties: Bills drops After Payday (index 1)
    /// before pre-payday rows.
    private var dropOrder: [Int] {
        entry.tab == .bills ? [1, 0] : [0]
    }

    // MARK: Shared pieces

    private var monthHeader: some View {
        Text((entry.figures?.monthName ?? entry.date).formatted(Date.FormatStyle(locale: locale).month(.wide)))
            .font(.system(size: SignatureToken.header, weight: .bold))
            .foregroundStyle(theme.ink)
            .lineLimit(1)
            .frame(height: SignatureToken.headerHeight, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private var tabBar: some View {
        SignatureTabBar(
            selected: entry.tab, family: family, theme: theme, iconsOnly: composition == .small
        )
    }

    /// Month header and one centred line in money row style, no figures; the
    /// tab bar keeps its labels (10.7).
    private var syncState: some View {
        VStack(alignment: .leading, spacing: 0) {
            monthHeader
            Spacer(minLength: 0)
            // One line at every size: condensed, then the short form where
            // even that is wider than Small (most locales).
            ViewThatFits(in: .horizontal) {
                syncLine(String(localized: "Open Actuali to update"), width: .standard)
                syncLine(String(localized: "Open Actuali to update"), width: .condensed)
                syncLine(String(localized: "Open Actuali"), width: .standard)
            }
            .foregroundStyle(theme.muted)
            .frame(maxWidth: .infinity, minHeight: SignatureToken.rowHeight)
            .accessibilityIdentifier("signatureWidget.syncState")
            Spacer(minLength: SignatureToken.minClearance)
            tabBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func syncLine(_ text: String, width: Font.Width) -> some View {
        Text(text)
            .font(.system(size: SignatureToken.rowName).width(width))
            .lineLimit(1)
            .fixedSize()
    }
}

// MARK: - Tab bar

struct SignatureTabBar: View {
    let selected: SignatureTab
    let family: WidgetFamily
    let theme: SignatureTheme
    let iconsOnly: Bool

    var body: some View {
        HStack(spacing: SignatureToken.tabSpacing) {
            ForEach(SignatureTab.allCases, id: \.self) { tab in
                Button(intent: SignatureTabIntent(tab: tab, kind: ActualiWidgetType.kind, family: family.signatureKey)) {
                    segment(tab)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.name(tab))
                .accessibilityAddTraits(tab == selected ? .isSelected : [])
                .accessibilityIdentifier("signatureWidget.tab.\(tab.rawValue)")
            }
        }
        .frame(height: SignatureToken.tabBarHeight)
    }

    private func segment(_ tab: SignatureTab) -> some View {
        let active = tab == selected
        return Group {
            if iconsOnly {
                Image(systemName: Self.icon(tab))
                    .font(.system(size: 14, weight: .semibold))
            } else {
                Text(Self.name(tab))
                    .font(.system(size: SignatureToken.tabLabel, weight: .bold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(active ? theme.activeTabText : theme.muted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if active {
                RoundedRectangle(cornerRadius: SignatureToken.tabRadius).fill(theme.activeTabFill).widgetAccentable()
            } else {
                RoundedRectangle(cornerRadius: SignatureToken.tabRadius).fill(theme.glassFill)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: SignatureToken.tabRadius))
    }

    static func name(_ tab: SignatureTab) -> String {
        switch tab {
        case .overview: String(localized: "Overview")
        case .budget: String(localized: "Budget")
        case .bills: String(localized: "Bills")
        }
    }

    /// Small's icon-only segments (9.3): grid, bars, calendar.
    static func icon(_ tab: SignatureTab) -> String {
        switch tab {
        case .overview: "square.grid.2x2.fill"
        case .budget: "chart.bar.fill"
        case .bills: "calendar"
        }
    }
}

// MARK: - Parts

/// The components every composition assembles, bound to one entry's figures.
@MainActor
struct SignatureParts {
    let figures: SignatureFigures
    let theme: SignatureTheme
    let locale: Locale
    let monthDate: Date
    let rowScale: CGFloat
    let composition: Composition

    private var money: SignatureMoney {
        SignatureMoney(format: figures.format, hidden: figures.balancesHidden, locale: locale)
    }

    private var hidden: Bool {
        figures.balancesHidden
    }

    // MARK: Tab content

    @ViewBuilder
    func content(_ tab: SignatureTab, caps: [Int]) -> some View {
        switch tab {
        case .overview: overview(accounts: caps[0])
        case .budget: budget(categories: caps[0])
        case .bills: bills(pre: caps[0], after: caps[1])
        }
    }

    private func overview(accounts: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tiles
                .padding(.top, SignatureToken.sectionGap)
            if accounts > 0 {
                list(figures.accounts.prefix(accounts)) { accountRow($0) }
                    .padding(.top, composition == .large ? SignatureToken.denseSectionGap : SignatureToken.sectionGap)
            }
            spendingPanel
                .padding(.top, composition == .large ? SignatureToken.denseSectionGap : SignatureToken.sectionGap)
        }
    }

    private func budget(categories: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if figures.categories.isEmpty {
                    emptyLine(String(localized: "No categories selected"))
                } else if categories > 0 {
                    list(figures.categories.prefix(categories)) { categoryRow($0) }
                }
            }
            .padding(.top, composition == .large ? SignatureToken.denseSectionGap : SignatureToken.sectionGap)
        }
    }

    private func bills(pre: Int, after: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !figures.bills.isEmpty {
                let grouped = composition == .xl && figures.payday != nil
                let first = grouped ? Array(figures.preBills.prefix(pre)) : Array(figures.bills.prefix(pre))
                if !first.isEmpty {
                    list(first) { billRow($0) }
                        .padding(.top, SignatureToken.denseSectionGap)
                }
                paydayPanel
                    .padding(.top, SignatureToken.denseSectionGap)
                if grouped, after > 0 {
                    // 14 of whitespace from the panel to the label (the
                    // junction rule), then the After Payday rows.
                    sectionLabel(String(localized: "After Payday"))
                        .padding(.top, 14)
                    list(figures.afterBills.prefix(after)) { billRow($0) }
                }
            }
        }
    }

    // MARK: Hero row

    /// The hero block centred against the side tile (5.3).
    func heroRow(_ tab: SignatureTab) -> some View {
        HStack(alignment: .center, spacing: SignatureToken.heroRowSpacing) {
            heroBlock(tab, small: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            sideTile(tab)
        }
        .frame(height: SignatureToken.sideTile.height)
    }

    /// Small's one hero per tab (9.3).
    func smallHero(_ tab: SignatureTab) -> some View {
        heroBlock(tab, small: true)
    }

    @ViewBuilder
    private func heroBlock(_ tab: SignatureTab, small: Bool) -> some View {
        switch tab {
        case .overview:
            hero(
                label: String(localized: "Net Worth"),
                value: small ? money.wholeUnits(figures.netWorth) : money.amount(figures.netWorth),
                narrowValues: [money.wholeUnits(figures.netWorth)], bare: money.bareWholeUnits(figures.netWorth),
                sub: figures.netWorthChange.map { String(format: String(localized: "%@ this month", locale: locale), money.signed($0)) },
                identifier: "netWorth"
            )
        case .budget:
            hero(
                label: String(localized: "To Budget"),
                value: figures.toBudget.map(money.amount) ?? "—",
                narrowValues: figures.toBudget.map { [money.wholeUnits($0)] } ?? [], bare: figures.toBudget.map(money.bareWholeUnits),
                baseColor: theme.accent, stateColor: toBudgetState, accentable: true,
                sub: String(localized: "Not yet assigned"),
                identifier: "toBudget"
            )
        case .bills:
            if let bill = figures.nextBill {
                VStack(alignment: .leading, spacing: 1) {
                    heroLabel(String(localized: "Next Bill"))
                    countdown(bill)
                        .font(theme.amountFont(SignatureToken.hero, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    billSource(bill)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("signatureWidget.hero.nextBill")
            } else {
                // "—" where the word is wider than Small's hero ("Nenhuma").
                hero(label: String(localized: "Next Bill"), value: String(localized: "No bills"), narrowValues: ["—"], money: false,
                     sub: String(localized: "Nothing scheduled"), identifier: "nextBill")
            }
        }
    }

    /// `narrowValues` are the same figure in narrower forms, tried in order
    /// where the width can't hold the one before at the locked size: without
    /// cents (4.4), then condensed, then `bare`, without the symbol (D11),
    /// before an amount truncates.
    private func hero(
        label: String, value: String, narrowValues: [String] = [], bare: String? = nil, baseColor: Color? = nil,
        stateColor: Color? = nil, accentable: Bool = false,
        money: Bool = true, sub: String?, identifier: String
    ) -> some View {
        let forms = [value] + narrowValues
        let condensed = money ? [forms[forms.count - 1]] + [bare].compactMap(\.self) : []
        let ladder = forms.map { ($0, Font.Width.standard) } + condensed.map { ($0, Font.Width.condensed) }
        return VStack(alignment: .leading, spacing: 1) {
            heroLabel(label)
            ViewThatFits(in: .horizontal) {
                ForEach(Array(ladder.enumerated()), id: \.offset) { _, step in
                    heroValue(step.0, width: step.1)
                }
            }
            .stateColor(stateColor, base: baseColor ?? theme.ink)
            .widgetAccentable(accentable)
            .privacySensitive(money)
            fittedLine(sub ?? " ", size: SignatureToken.heroSub)
                .privacySensitive(money)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("signatureWidget.hero.\(identifier)")
    }

    private func heroValue(_ text: String, width: Font.Width) -> some View {
        Text(text)
            .font(theme.amountFont(SignatureToken.hero, weight: .heavy).width(width))
            .lineLimit(1)
            // ViewThatFits measures each form untightened, so "$49,032" (137
            // in SF Heavy) skips to the condensed form in Small's 134;
            // tightening only spares the last form a truncation.
            .allowsTightening(true)
    }

    /// Condensed at the same size where the standard width doesn't fit, as
    /// the tile labels are (12.3).
    private func heroLabel(_ text: String) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach([Font.Width.standard, .condensed], id: \.self) { width in
                Text(text)
                    .font(.system(size: SignatureToken.label, weight: .semibold).width(width))
                    .tracking(SignatureToken.label * 0.08)
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(theme.muted)
    }

    /// "From Everyday · $1,770.20": the next bill's account and its balance.
    /// Where that's too wide (every locale at Small), "From" goes first,
    /// then the name truncates; the amount never does.
    private func billSource(_ bill: WidgetBillItem) -> some View {
        Group {
            if let account = figures.account(of: bill) {
                let balance = money.amount(account.balance)
                ViewThatFits(in: .horizontal) {
                    sourceLine(String(format: String(localized: "From %@", locale: locale), account.name), balance: balance)
                        .fixedSize()
                    sourceLine(account.name, balance: balance)
                        .fixedSize()
                    sourceLine(account.name, balance: balance)
                }
            } else {
                Text(shortDate(SignatureFigures.dateKey(of: bill)))
                    .lineLimit(1)
            }
        }
        .font(.system(size: SignatureToken.heroSub))
        .foregroundStyle(theme.muted)
    }

    private func sourceLine(_ name: String, balance: String) -> some View {
        HStack(spacing: 0) {
            Text(name)
                .lineLimit(1)
            Text(" · " + balance)
                .lineLimit(1)
                .fixedSize()
                .privacySensitive()
        }
    }

    /// Days to the bill, or the due date where the count is wider than its
    /// space at the locked size ("Aujourd'hui", "Achterstallig", "30 dagen" at
    /// Small): the same fact, shorter, rather than a truncated or shrunk hero
    /// (11.3); the numeric date where the short date is itself too wide
    /// ("5 de dez."). The count is fixed per entry rather than the system's
    /// live offset text (7.5): the provider schedules an entry at each
    /// midnight, the only moment the count changes, so it is always true,
    /// and live date text reports a wider ideal width than it draws, which
    /// made it always lose to the date on device.
    private func countdown(_ bill: WidgetBillItem) -> some View {
        let key = SignatureFigures.dateKey(of: bill)
        return ViewThatFits(in: .horizontal) {
            Text(countdownWords(bill))
                .fixedSize()
            Text(shortDate(key))
                .fixedSize()
            Text(date(key)?.formatted(Date.FormatStyle(locale: locale).day().month(.defaultDigits)) ?? "")
        }
    }

    private func countdownWords(_ bill: WidgetBillItem) -> String {
        let days = figures.daysUntil(bill)
        if bill.status == .overdue || days < 0 {
            return String(localized: "Overdue")
        }
        return days == 0 ? String(localized: "Today") : Self.dayCount(days, locale: locale)
    }

    /// "3 days", in the locale's words.
    static func dayCount(_ days: Int, locale: Locale) -> String {
        Duration.seconds(days * 86400).formatted(.units(allowed: [.days], width: .wide).locale(locale))
    }

    // MARK: Side tile

    @ViewBuilder
    private func sideTile(_ tab: SignatureTab) -> some View {
        switch tab {
        case .overview:
            if let bill = figures.nextBill {
                box(width: SignatureToken.sideTile.width, height: SignatureToken.sideTile.height, identifier: "nextBill") {
                    tileLabel(String(localized: "Next Bill"), size: SignatureToken.label)
                    countdown(bill)
                        .font(theme.amountFont(SignatureToken.tileAmount, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    tileSecondary(bill.title + " · " + money.wholeUnits(SignatureFigures.cost(of: bill)))
                        .privacySensitive()
                }
            } else {
                sideTile(label: String(localized: "Next Bill"), value: String(localized: "None"), valueIsMoney: false,
                         secondary: String(localized: "No bills due"), identifier: "nextBill")
            }
        case .budget:
            let over = figures.overBudget
            sideTile(
                label: String(localized: "Over Budget"),
                // A count only when categories resolve (10.3); the bare number
                // when "2 categories" is wider than the tile at the locked size.
                value: hidden ? SignatureMoney.mask
                    : figures.categories.isEmpty ? String(localized: "None") : Self.categoryCount(over.count, locale: locale),
                narrowValue: hidden || figures.categories.isEmpty ? nil : over.count.formatted(.number.locale(locale)),
                // Redacted with the figures, as hidden balances mask it: the
                // count says which categories ran over.
                valueIsMoney: true,
                secondary: over.first.map { $0.signatureMarkerAndName.name + " · " + money.wholeUnits(-$0.available) },
                secondaryIsMoney: true,
                identifier: "overBudget"
            )
        case .bills:
            sideTile(
                label: String(localized: "This Month"),
                value: money.wholeUnits(figures.thisMonthTotal), narrowValue: money.bareWholeUnits(figures.thisMonthTotal),
                secondary: figures.bills.isEmpty ? String(localized: "No bills due") : Self.billCount(figures.bills.count, locale: locale),
                identifier: "thisMonth"
            )
        }
    }

    private func sideTile(
        label: String, value: String, narrowValue: String? = nil, valueIsMoney: Bool = true, secondary: String?,
        secondaryIsMoney: Bool = false, identifier: String
    ) -> some View {
        box(width: SignatureToken.sideTile.width, height: SignatureToken.sideTile.height, identifier: identifier) {
            tileLabel(label, size: SignatureToken.label)
            ViewThatFits(in: .horizontal) {
                tileAmount(value, money: valueIsMoney)
                    .fixedSize()
                tileAmount(value, width: .condensed, money: valueIsMoney)
                    .fixedSize()
                tileAmount(narrowValue ?? value, width: .condensed, money: valueIsMoney)
            }
            tileSecondary(secondary ?? " ")
                .privacySensitive(secondaryIsMoney)
        }
    }

    static func categoryCount(_ count: Int, locale: Locale) -> String {
        String(localized: "\(count) categories", locale: locale)
    }

    static func billCount(_ count: Int, locale: Locale) -> String {
        String(localized: "\(count) bills remaining", locale: locale)
    }

    // MARK: Tiles

    /// To Budget, Spent, Safe to Spend (or Bills Due without a payday, 10.1),
    /// whole units (4.4).
    private var tiles: some View {
        HStack(spacing: SignatureToken.tileSpacing) {
            smallTile(
                // Its own key: the suite's "To Budget" runs wider than a small
                // tile in Spanish.
                label: String(localized: "signature.tile.toBudget"), value: figures.toBudget.map(money.wholeUnits) ?? "—",
                narrowValue: figures.toBudget.map(money.bareWholeUnits), color: theme.accent, state: toBudgetState, accentable: true, secondary: String(localized: "Unassigned"), identifier: "toBudget"
            )
            smallTile(
                label: String(localized: "Spent"), value: money.wholeUnits(figures.spending), narrowValue: money.bareWholeUnits(figures.spending),
                secondary: String(format: String(localized: "of %@", locale: locale), money.wholeUnits(figures.budgeted)),
                identifier: "spent"
            )
            if let safe = figures.safeToSpend, let payday = figures.payday {
                smallTile(
                    label: String(localized: "Safe to Spend"), value: money.wholeUnits(safe), narrowValue: money.bareWholeUnits(safe),
                    secondary: String(format: String(localized: "Until %@", locale: locale), shortDate(payday.dateKey)),
                    identifier: "safeToSpend"
                )
            } else {
                smallTile(
                    label: String(localized: "Bills Due"), value: money.wholeUnits(figures.thisMonthTotal),
                    narrowValue: money.bareWholeUnits(figures.thisMonthTotal),
                    secondary: String(localized: "This month"), identifier: "billsDue"
                )
            }
        }
    }

    /// Whole units condense, then `narrowValue` drops the symbol (D11),
    /// where the one before is wider than the tile, before it truncates.
    private func smallTile(
        label: String, value: String, narrowValue: String? = nil, color: Color? = nil, state: Color? = nil,
        accentable: Bool = false,
        secondary: String, identifier: String
    ) -> some View {
        box(height: SignatureToken.tileHeight, identifier: identifier) {
            tileLabel(label, size: SignatureToken.smallTileLabel)
            ViewThatFits(in: .horizontal) {
                tileAmount(value, color: color, state: state, accentable: accentable)
                    .fixedSize()
                tileAmount(value, width: .condensed, color: color, state: state, accentable: accentable)
                    .fixedSize()
                tileAmount(narrowValue ?? value, width: .condensed, color: color, state: state, accentable: accentable)
            }
            tileSecondary(secondary)
                .privacySensitive()
        }
    }

    /// A fixed box with its content block centred by construction (5.10).
    private func box(
        width: CGFloat? = nil, height: CGFloat, identifier: String, @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            content()
        }
        .padding(.horizontal, SignatureToken.boxPadHorizontal)
        .padding(.vertical, SignatureToken.boxPadVertical)
        .frame(maxWidth: width ?? .infinity, alignment: .leading)
        .frame(width: width, height: height)
        .glass(theme)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("signatureWidget.tile.\(identifier)")
    }

    /// One 13-high line at the label size with 0.03em tracking (5.5), so a
    /// label never wraps off the shared baseline.
    /// SF is wider than the mockups' face: "SAFE TO SPEND" needs about 85
    /// at 10pt against the tile's 79, so a label that doesn't fit takes the
    /// condensed width at the same size rather than truncating or shrinking.
    private func tileLabel(_ text: String, size: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            labelText(text, size: size, width: .standard)
            labelText(text, size: size, width: .condensed)
        }
        .foregroundStyle(theme.muted)
        .frame(height: 13)
    }

    private func labelText(_ text: String, size: CGFloat, width: Font.Width) -> some View {
        Text(text)
            .font(.system(size: size, weight: .semibold).width(width))
            .tracking(size * 0.03)
            .textCase(.uppercase)
            .lineLimit(1)
            .fixedSize()
    }

    private func tileAmount(
        _ value: String, width: Font.Width = .standard, color: Color? = nil, state: Color? = nil, accentable: Bool = false,
        money: Bool = true
    ) -> some View {
        Text(value)
            .font(theme.amountFont(SignatureToken.tileAmount, weight: .heavy).width(width))
            .stateColor(state, base: color ?? theme.ink)
            .lineLimit(1)
            .widgetAccentable(accentable)
            .privacySensitive(money)
    }

    private func tileSecondary(_ text: String) -> some View {
        fittedLine(text, size: SignatureToken.secondary)
    }

    /// Condensed at the same size when the standard width doesn't fit, as
    /// the labels are (12.3).
    private func fittedLine(_ text: String, size: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach([Font.Width.standard, .condensed], id: \.self) { width in
                Text(text)
                    .font(.system(size: size).width(width))
                    .lineLimit(1)
                    .fixedSize()
            }
            // When neither fits, ViewThatFits falls back to its last child;
            // a fixed-size one would keep its full width and run out of its
            // box (a long Next Bill name), so the last one truncates instead.
            Text(text)
                .font(.system(size: size).width(.condensed))
                .lineLimit(1)
        }
        .foregroundStyle(theme.muted)
    }

    // MARK: Panels

    /// XL: the three-line spending panel. Large: one line (2.4).
    @ViewBuilder
    private var spendingPanel: some View {
        let title = String(format: String(localized: "%@ Spending", locale: locale),
                           monthDate.formatted(Date.FormatStyle(locale: locale).month(.wide)))
        let percent = figures.percentOfBudget.map { "\($0)%" } ?? "—"
        if composition == .xl {
            panel(height: SignatureToken.spendingPanelHeight, identifier: "spending") {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        sectionLabel(title)
                        Spacer(minLength: 6)
                        Text(String(format: String(localized: "Day %1$lld of %2$lld", locale: locale), figures.dayOfMonth, figures.daysInMonth))
                            .font(.system(size: SignatureToken.secondary))
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                    bar(figures.spentFraction, over: false, onGlass: true)
                    HStack {
                        Text(String(format: String(localized: "%@ spent", locale: locale), money.amount(figures.spending)))
                            .privacySensitive()
                        Spacer(minLength: 6)
                        Text(String(format: String(localized: "%@ of budget", locale: locale), hidden ? SignatureMoney.mask : percent))
                            .privacySensitive()
                    }
                    .font(.system(size: SignatureToken.secondary))
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                }
            }
        } else {
            panel(height: SignatureToken.compactPanelHeight, identifier: "spending") {
                HStack(spacing: 10) {
                    sectionLabel(title)
                        .fixedSize()
                    bar(figures.spentFraction, over: false, onGlass: true)
                    Text(hidden ? SignatureMoney.mask : percent)
                        .font(.system(size: SignatureToken.secondary))
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .privacySensitive()
                }
            }
        }
    }

    /// Due Before Payday and the payday, or Due This Month with no payday
    /// column when none is known (10.1).
    private var paydayPanel: some View {
        panel(height: SignatureToken.paydayPanelHeight, identifier: "dueBeforePayday") {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    sectionLabel(figures.payday == nil ? String(localized: "Due This Month") : String(localized: "Due Before Payday"))
                    Text(money.amount(figures.payday == nil ? figures.thisMonthTotal : figures.dueBeforePayday))
                        .font(theme.amountFont(SignatureToken.tileAmount, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .privacySensitive()
                }
                Spacer(minLength: 8)
                if let payday = figures.payday {
                    VStack(alignment: .trailing, spacing: 3) {
                        sectionLabel(String(localized: "Payday"))
                        Text(shortDate(payday.dateKey))
                            .font(theme.amountFont(SignatureToken.tileAmount, weight: .heavy))
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func panel(height: CGFloat, identifier: String, @ViewBuilder content: () -> some View) -> some View {
        content()
            .padding(.horizontal, SignatureToken.boxPadHorizontal)
            .padding(.vertical, SignatureToken.boxPadVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .glass(theme)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("signatureWidget.panel.\(identifier)")
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SignatureToken.label, weight: .semibold))
            .tracking(SignatureToken.label * 0.08)
            .textCase(.uppercase)
            .foregroundStyle(theme.muted)
            .lineLimit(1)
    }

    private func bar(_ fraction: Double, over: Bool, onGlass: Bool = false) -> some View {
        let fill = onGlass ? theme.glassBar ?? theme.bar : theme.bar
        return SignatureBar(
            fraction: fraction, track: theme.barTrack,
            fill: over ? AnyShapeStyle(theme.red) : AnyShapeStyle(LinearGradient(colors: fill, startPoint: .leading, endPoint: .trailing))
        )
    }

    // MARK: Rows

    /// Money rows with a divider between them.
    private func list<Rows: Collection>(_ rows: Rows, @ViewBuilder row: @escaping (Rows.Element) -> some View) -> some View
        where Rows.Element: Identifiable {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle().fill(theme.divider).frame(height: 0.5)
                }
                row(item)
            }
        }
    }

    /// The one row style (5.6): marker, name, muted detail, amount right.
    private func moneyRow(
        marker: some View, name: String, detail: String? = nil, amount: String, amountColor: Color? = nil
    ) -> some View {
        HStack(spacing: 8 * rowScale) {
            marker
            Text(name)
                .font(.system(size: SignatureToken.rowName * rowScale))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
            if let detail {
                // The detail shows only where it fits beside the name, as
                // WidgetDatedRow's category does, so at AX sizes it goes
                // before the name truncates.
                ViewThatFits(in: .horizontal) {
                    Text(detail)
                        .font(.system(size: SignatureToken.rowDetail * rowScale))
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                .layoutPriority(-1)
            }
            Spacer(minLength: 6)
            Text(amount)
                .font(theme.amountFont(SignatureToken.rowAmount * rowScale, weight: .semibold))
                .stateColor(amountColor, base: theme.ink)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
                .privacySensitive()
        }
        .padding(.vertical, SignatureToken.rowPadVertical)
        .frame(minHeight: SignatureToken.rowHeight * rowScale)
        .accessibilityElement(children: .combine)
    }

    /// The name's emoji, or the row dot where it has none (5.6): a "•"
    /// glyph at the name size draws about 4 points across, too faint to read
    /// as a marker.
    @ViewBuilder
    private func categoryMarker(_ marker: String?) -> some View {
        if let marker {
            emoji(marker)
        } else {
            Circle().fill(theme.muted).frame(width: SignatureToken.dotSize * rowScale, height: SignatureToken.dotSize * rowScale)
                .accessibilityHidden(true)
        }
    }

    private func emoji(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SignatureToken.rowName * rowScale))
            .accessibilityHidden(true)
    }

    private func accountRow(_ account: WidgetAccountBalance) -> some View {
        moneyRow(marker: emoji(Self.accountMarker(account.type)), name: account.name, amount: money.amount(account.balance))
            .accessibilityIdentifier("signatureWidget.accountRow")
    }

    /// Decorative only (6.4c); the name and figure carry the meaning.
    static func accountMarker(_ type: String) -> String {
        switch type {
        case "checking": "🏠"
        case "savings": "💰"
        case "credit": "💳"
        case "investment": "📈"
        case "mortgage": "🏡"
        case "debt": "🧾"
        default: "💼"
        }
    }

    /// The money row plus one bar beneath, red when over (5.7). Over budget
    /// is always stated as a figure, never by colour alone (6.5).
    private func categoryRow(_ category: WidgetCategoryBalance) -> some View {
        let parts = category.signatureMarkerAndName
        let over = category.showsOverspentWarning(balancesHidden: hidden)
        let amount = over
            ? String(format: String(localized: "%@ over", locale: locale), money.amount(-category.available))
            : String(format: String(localized: "%@ left", locale: locale), money.amount(category.available))
        return VStack(spacing: 0) {
            moneyRow(marker: categoryMarker(parts.marker), name: parts.name, amount: amount, amountColor: over ? theme.redText : nil)
                .frame(minHeight: SignatureToken.rowHeight * rowScale)
            bar(figures.barFraction(of: category), over: over)
                .padding(.bottom, SignatureToken.rowPadVertical)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("signatureWidget.categoryRow")
    }

    private func billRow(_ bill: WidgetBillItem) -> some View {
        let color = switch figures.urgency(of: bill) {
        case .soon: theme.red
        case .thisWeek: theme.orange
        case .later: theme.grey
        }
        return moneyRow(
            marker: Circle().fill(color).frame(width: SignatureToken.dotSize * rowScale, height: SignatureToken.dotSize * rowScale).accessibilityHidden(true),
            name: bill.title, detail: rowDate(SignatureFigures.dateKey(of: bill)), amount: money.amount(SignatureFigures.cost(of: bill))
        )
        .accessibilityIdentifier("signatureWidget.billRow")
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SignatureToken.rowName * rowScale))
            .foregroundStyle(theme.muted)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: SignatureToken.rowHeight * rowScale, alignment: .leading)
    }

    // MARK: Helpers

    /// Red when negative (10.5), over the accent; none when hidden so the
    /// mask doesn't leak the sign.
    private var toBudgetState: Color? {
        !hidden && (figures.toBudget ?? 0) < 0 ? theme.redText : nil
    }

    private func date(_ key: Int) -> Date? {
        Calendar.current.date(from: DateComponents(year: key / 10000, month: key / 100 % 100, day: key % 100))
    }

    /// "19 Dec", in the locale's order.
    private func shortDate(_ key: Int) -> String {
        date(key)?.formatted(Date.FormatStyle(locale: locale).day().month(.abbreviated)) ?? ""
    }

    /// "Thu 10 Dec", the system short form for a row (12.2).
    private func rowDate(_ key: Int) -> String {
        date(key)?.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated).day().month(.abbreviated)) ?? ""
    }
}

/// A share of a budget, track and fill. Under privacy redaction the fill
/// empties, as it does for hidden balances: `.privacySensitive()` masks text
/// but leaves shapes drawn, so the proportion would show past the masked
/// figures (8.5).
struct SignatureBar: View {
    @Environment(\.redactionReasons) private var redactionReasons

    let fraction: Double
    let track: Color
    let fill: AnyShapeStyle

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(fill)
                    .frame(width: geo.size.width * (redactionReasons.contains(.privacy) ? 0 : fraction))
                    .widgetAccentable()
            }
        }
        .frame(height: SignatureToken.barHeight)
        .accessibilityHidden(true)
    }
}

/// A state colour (over budget, a negative To Budget) over its base. Under
/// privacy redaction the base shows instead: the placeholder takes the text's
/// colour, so red would still say which figure is over or negative (8.5).
private struct StateColor: ViewModifier {
    @Environment(\.redactionReasons) private var redactionReasons

    let state: Color?
    let base: Color

    func body(content: Content) -> some View {
        content.foregroundStyle(redactionReasons.contains(.privacy) ? base : state ?? base)
    }
}

private extension View {
    func stateColor(_ state: Color?, base: Color) -> some View {
        modifier(StateColor(state: state, base: base))
    }

    /// Tile, pill and panel surface: glass fill and border (5.8).
    func glass(_ theme: SignatureTheme) -> some View {
        background {
            RoundedRectangle(cornerRadius: SignatureToken.boxRadius)
                .fill(theme.glassFill)
                .strokeBorder(theme.glassBorder, lineWidth: 1)
        }
    }
}

// MARK: - Sample

extension SignatureEntry {
    /// Gallery, placeholder and preview content: the approved mockups'
    /// figures, never the user's (10.6). `edit` adjusts the sample snapshot
    /// for the previews' states.
    static func sample(tab: SignatureTab, edit: (inout WidgetSnapshot) -> Void = { _ in }) -> SignatureEntry {
        var snapshot = SignatureSample.snapshot()
        edit(&snapshot)
        return SignatureEntry(
            date: SignatureSample.now, tab: tab,
            figures: SignatureFigures(snapshot: snapshot, accountIds: [], categoryIds: [], now: SignatureSample.now)
        )
    }
}

enum SignatureSample {
    /// 7 December 2026, the mockups' day.
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10)) ?? .now

    static func snapshot() -> WidgetSnapshot {
        let category = { (id: String, name: String, budgeted: Int, spent: Int) in
            WidgetCategoryBalance(id: id, name: name, available: budgeted + spent, formattedAvailable: "",
                                  budgeted: budgeted, spent: spent)
        }
        let bill = { (id: String, title: String, amount: Int, day: Int) in
            WidgetBillItem(id: id, title: title, amount: amount, formattedAmount: "", dueDay: day, dueMonth: 12,
                           dueYear: 2026, status: .upcoming, accountId: "everyday")
        }
        var snapshot = WidgetSnapshot(
            month: "2026-12", generatedAt: now, balancesHidden: false,
            categories: [
                category("groceries", "🛒 Groceries", 50000, -31200),
                category("fun", "🎉 Fun Money", 17000, -6800),
                category("takeaway", "🍔 Takeaway", 15000, -9600),
                category("transport", "⛽ Transport", 10000, -12200),
                category("home", "🏠 Home", 30000, -6600),
                category("gifts", "🎁 Gifts", 15000, -7900),
            ]
        )
        snapshot.accounts = [
            WidgetAccountBalance(id: "everyday", name: "Everyday", balance: 177_020, formattedBalance: "", type: "checking", offBudget: false),
            WidgetAccountBalance(id: "savings", name: "Savings", balance: 3_845_000, formattedBalance: "", type: "savings", offBudget: false),
            WidgetAccountBalance(id: "investments", name: "Investments", balance: 981_130, formattedBalance: "", type: "investment", offBudget: false),
            WidgetAccountBalance(id: "bills", name: "Bills account", balance: 64285, formattedBalance: "", type: "credit", offBudget: false),
            WidgetAccountBalance(id: "car", name: "Car loan", balance: -164_285, formattedBalance: "", type: "debt", offBudget: true),
        ]
        snapshot.netWorth = 4_903_150
        snapshot.netWorthChangeThisMonth = 61240
        snapshot.toBudget = 62900
        snapshot.totalBudgeted = 320_000
        snapshot.totalSpent = -184_200
        snapshot.upcomingBills = [
            bill("loan", "Home loan", -31200, 10),
            bill("energy", "Energy", -11800, 15),
            bill("health", "Health fund", -5600, 17),
            bill("salary", "Salary", 420_000, 19),
            bill("rates", "Rates", -21400, 22),
            bill("internet", "Internet", -7900, 28),
            bill("water", "Water", -6400, 29),
        ]
        snapshot.payday = WidgetPayday(day: 19, month: 12, year: 2026, accountId: "everyday")
        snapshot.amountFormat = WidgetAmountFormat(currencyCode: "USD", numberFormat: "comma-dot", hideDecimalPlaces: false)
        return snapshot
    }
}
