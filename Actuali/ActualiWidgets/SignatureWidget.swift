import AppIntents
import SwiftUI
import WidgetKit

/// The Theme setting, shown for the Signature type only.
extension SignatureVariant: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Theme"
    static let caseDisplayRepresentations: [SignatureVariant: DisplayRepresentation] = [
        .dark: "Purple Dark",
        .dynamic: "Purple Automatic",
        .oldMoney: "Old Money",
    ]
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

extension SignatureEntry {
    /// One snapshot read for the whole timeline, so every entry's figures
    /// come from the same version; each entry re-runs the freshness gate at
    /// its own date.
    static func timeline(accountIds: [String], categoryIds: [String], family: WidgetFamily) -> [SignatureEntry] {
        let now = Date.now
        let snapshot = WidgetSnapshotStore.standard()?.read()
        let stored = SignatureTabStore.standard()?.tab(kind: ActualiWidgetType.kind, family: family.signatureKey, at: now) ?? .overview
        return SignatureTimeline.dates(now: now, generatedAt: snapshot?.generatedAt).enumerated().map { index, date in
            SignatureEntry(
                date: date,
                tab: SignatureTimeline.tab(forEntryAt: index, stored: stored),
                figures: SignatureFigures(snapshot: snapshot, accountIds: accountIds, categoryIds: categoryIds, now: date)
            )
        }
    }
}
