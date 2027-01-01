import Foundation

/// A page the user can give a place in the tab bar. More isn't one of them: it
/// is always there, always last, and the way to every page left out.
enum AppTab: String, CaseIterable, Identifiable {
    case budget
    case accounts
    case reports
    case bills
    case schedules

    var id: String {
        rawValue
    }

    /// Tag of the matching tab in MainTabView.
    var tabTag: Int {
        switch self {
        case .accounts: 0
        case .budget: 1
        case .reports: 3
        case .bills: 5
        case .schedules: 6
        }
    }

    var systemImage: String {
        switch self {
        case .budget: "wallet.bifold"
        case .accounts: "building.columns"
        case .reports: "chart.bar.xaxis"
        case .bills: "calendar"
        case .schedules: "calendar.badge.clock"
        }
    }

    func label(locale: Locale, bundle: Bundle = .main) -> String {
        switch self {
        case .accounts: ReportStrings.text("Accounts", locale: locale, bundle: bundle)
        case .budget: ReportStrings.text("Budget", locale: locale, bundle: bundle)
        case .reports: ReportStrings.text("Reports", locale: locale, bundle: bundle)
        case .bills: ReportStrings.text("Bills", locale: locale, bundle: bundle)
        case .schedules: ReportStrings.text("Schedules", locale: locale, bundle: bundle)
        }
    }

    // MARK: - Tab bar

    static let barKey = "tabBarPages"
    static let defaultBar: [AppTab] = [.budget, .accounts, .reports]

    /// An iPhone's tab bar holds five items, and More is one of them.
    static let maxInBar = 4

    /// The stored pages, without any this version doesn't know.
    static func bar(from raw: String?) -> [AppTab] {
        var tabs: [AppTab] = []
        for tab in (raw ?? "").split(separator: ",").compactMap({ AppTab(rawValue: String($0)) })
            where !tabs.contains(tab) {
            tabs.append(tab)
        }
        return tabs.isEmpty ? defaultBar : Array(tabs.prefix(maxInBar))
    }

    static var persistedBar: [AppTab] {
        bar(from: UserDefaults.standard.string(forKey: barKey))
    }

    /// The pages to draw while the tab tagged `selected` is open. A page that
    /// isn't in the bar (picked in More, or the target of a widget link or a
    /// notification) has a place there for as long as it is open, because a
    /// TabView can only show a page that has a tab. In a full bar it takes the
    /// last place.
    static func shown(_ bar: [AppTab], selected: Int) -> [AppTab] {
        guard let open = allCases.first(where: { $0.tabTag == selected }), !bar.contains(open) else { return bar }
        return bar.prefix(maxInBar - 1) + [open]
    }

    // MARK: - Start page

    static let startKey = "startTab"

    /// Anything unrecognised opens Accounts, including "addTransaction" stored
    /// back when Add was a tab.
    static func start(from raw: String?) -> AppTab {
        raw.flatMap(AppTab.init(rawValue:)) ?? .accounts
    }

    static var persistedStart: AppTab {
        start(from: UserDefaults.standard.string(forKey: startKey))
    }

    /// The page to open on: this one, or the first in the bar if this one isn't there.
    func start(in bar: [AppTab]) -> AppTab {
        bar.contains(self) ? self : bar.first ?? self
    }
}
