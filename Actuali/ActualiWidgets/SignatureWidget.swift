import AppIntents
import SwiftUI
import WidgetKit

/// The Signature range: one tabbed design in three colourways, each its own
/// widget kind so the picker lists them separately. On iPhone the tabbed
/// composition ships at Large; Extra Large is the iPad family (the Signature
/// standard's 2.2), so Extra Large Portrait is deliberately not offered.
enum SignatureVariant: String, CaseIterable {
    case dark, light, oldMoney

    var kind: String {
        switch self {
        case .dark: "SignatureDarkWidget"
        case .light: "SignatureLightWidget"
        case .oldMoney: "SignatureOldMoneyWidget"
        }
    }

    static let families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
}

struct SignatureDarkWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: SignatureVariant.dark.kind,
            intent: SignatureDarkConfigurationIntent.self,
            provider: SignatureProvider<SignatureDarkConfigurationIntent>(variant: .dark)
        ) { entry in
            SignatureWidgetView(entry: entry, variant: .dark)
        }
        .configurationDisplayName(String(localized: "Signature - Dark"))
        .description(String(localized: "Your month at a glance, in Actual Budget style."))
        .supportedFamilies(SignatureVariant.families)
    }
}

struct SignatureLightWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: SignatureVariant.light.kind,
            intent: SignatureLightConfigurationIntent.self,
            provider: SignatureProvider<SignatureLightConfigurationIntent>(variant: .light)
        ) { entry in
            SignatureWidgetView(entry: entry, variant: .light)
        }
        .configurationDisplayName(String(localized: "Signature - Light"))
        .description(String(localized: "Your month at a glance, in Actual Budget style."))
        .supportedFamilies(SignatureVariant.families)
    }
}

struct SignatureOldMoneyWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: SignatureVariant.oldMoney.kind,
            intent: SignatureOldMoneyConfigurationIntent.self,
            provider: SignatureProvider<SignatureOldMoneyConfigurationIntent>(variant: .oldMoney)
        ) { entry in
            SignatureWidgetView(entry: entry, variant: .oldMoney)
        }
        .configurationDisplayName(String(localized: "Signature - Old Money"))
        .description(String(localized: "Your month at a glance, in Actual Budget style."))
        .supportedFamilies(SignatureVariant.families)
    }
}

// MARK: - Configuration

/// Each variant owns its intent type: WidgetKit keys saved settings to the
/// type, so a shared one would tie the variants' selections together, as
/// Overview's once was to Category Balances. The entities and queries are
/// Overview's, unchanged.
protocol SignatureConfigurationIntent: WidgetConfigurationIntent {
    var accounts: [WidgetAccountEntity]? { get }
    var categories: [WidgetCategoryEntity]? { get }
}

struct SignatureDarkConfigurationIntent: SignatureConfigurationIntent {
    static let title: LocalizedStringResource = "Signature - Dark"
    static let description = IntentDescription("Your month at a glance, in Actual Budget style.")

    /// Above Categories, as in Overview. nil / empty falls back to the
    /// on-budget accounts.
    @Parameter(title: "Accounts")
    var accounts: [WidgetAccountEntity]?

    /// nil / empty falls back to the budget's first categories.
    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?
}

struct SignatureLightConfigurationIntent: SignatureConfigurationIntent {
    static let title: LocalizedStringResource = "Signature - Light"
    static let description = IntentDescription("Your month at a glance, in Actual Budget style.")

    @Parameter(title: "Accounts")
    var accounts: [WidgetAccountEntity]?

    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?
}

struct SignatureOldMoneyConfigurationIntent: SignatureConfigurationIntent {
    static let title: LocalizedStringResource = "Signature - Old Money"
    static let description = IntentDescription("Your month at a glance, in Actual Budget style.")

    @Parameter(title: "Accounts")
    var accounts: [WidgetAccountEntity]?

    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?
}

// MARK: - Tabs

extension SignatureTab: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tab"
    static let caseDisplayRepresentations: [SignatureTab: DisplayRepresentation] = [
        .overview: "Overview",
        .budget: "Budget",
        .bills: "Bills",
    ]
}

/// A tab segment's action: records the tab in the App Group store and asks
/// WidgetKit to rebuild this kind's timeline. Runs in the widget extension,
/// so tapping a tab never opens the app.
struct SignatureTabIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Tab"
    static let isDiscoverable = false

    @Parameter(title: "Tab")
    var tab: SignatureTab

    @Parameter(title: "Widget")
    var kind: String

    @Parameter(title: "Size")
    var family: String

    init() {}

    init(tab: SignatureTab, kind: String, family: String) {
        self.tab = tab
        self.kind = kind
        self.family = family
    }

    func perform() async throws -> some IntentResult {
        SignatureTabStore.standard()?.select(tab, kind: kind, family: family, at: .now)
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
        return .result()
    }
}

extension WidgetFamily {
    /// The tab store's key for this family.
    var signatureKey: String {
        String(describing: self)
    }
}

// MARK: - Timeline

struct SignatureEntry: TimelineEntry {
    let date: Date
    let tab: SignatureTab
    /// nil shows the sync state (the standard's 10.7).
    let figures: SignatureFigures?
}

struct SignatureProvider<Intent: SignatureConfigurationIntent>: AppIntentTimelineProvider {
    let variant: SignatureVariant

    func placeholder(in context: Context) -> SignatureEntry {
        .sample(tab: .overview)
    }

    func snapshot(for configuration: Intent, in context: Context) async -> SignatureEntry {
        context.isPreview ? .sample(tab: .overview) : entries(for: configuration, in: context)[0]
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<SignatureEntry> {
        let entries = entries(for: configuration, in: context)
        return Timeline(entries: entries, policy: .after(entries.last?.date ?? .now))
    }

    /// One snapshot read for the whole timeline, so every entry's figures
    /// come from the same version; each entry re-runs the freshness gate at
    /// its own date.
    private func entries(for configuration: Intent, in context: Context) -> [SignatureEntry] {
        let now = Date.now
        let snapshot = WidgetSnapshotStore.standard()?.read()
        let stored = SignatureTabStore.standard()?.tab(kind: variant.kind, family: context.family.signatureKey, at: now) ?? .overview
        return SignatureTimeline.dates(now: now, generatedAt: snapshot?.generatedAt).enumerated().map { index, date in
            SignatureEntry(
                date: date,
                tab: SignatureTimeline.tab(forEntryAt: index, stored: stored),
                figures: SignatureFigures(
                    snapshot: snapshot,
                    accountIds: (configuration.accounts ?? []).map(\.id),
                    categoryIds: (configuration.categories ?? []).map(\.id),
                    now: date
                )
            )
        }
    }
}
