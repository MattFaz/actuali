import Foundation
import Testing
import UIKit
@testable import Actuali

struct BillTileStyleTests {
    private func schedule(_ id: String) -> ScheduleSummary {
        ScheduleSummary(
            id: id, name: nil, ruleId: nil, nextDate: nil, nextDateRowId: nil, baseNextDateTs: nil,
            accountId: nil, payeeId: nil, amount: nil, amountOp: .isExactly, dateOp: nil,
            dateCondition: nil, postsTransaction: false, completed: false,
            customUpcomingLength: nil, sortOrder: nil, isCustom: false,
            conditionsJSON: nil, actionsJSON: nil
        )
    }

    private func item(
        _ id: String, title: String = "Rent", amount: Int = -10000, status: ScheduleStatus = .upcoming,
        card: Bool = false, accountId: String? = nil, accountName: String? = nil
    ) -> BillCalendarItem {
        BillCalendarItem(
            id: "\(id)_20261118", date: DayDate(year: 2026, month: 11, day: 18), title: title, amount: amount,
            categoryName: nil, accountName: accountName, accountId: accountId, status: status,
            kind: card ? .creditCard : .schedule(schedule(id)), relativeDueText: ""
        )
    }

    @Test(arguments: [
        ("Figma", "F"), ("figma", "F"), ("  rent", "R"), ("ß Bank", "S"), ("7-Eleven", "7"),
        ("🏠 Mortgage", "M"), ("— – Électricité", "É"), ("", "?"), ("🏠 💰", "?"), ("   ", "?"),
    ])
    func monogramIsOneUppercasedLetterOrDigit(name: String, expected: String) {
        #expect(BillTileStyle.monogram(for: name) == expected)
    }

    @Test func scheduleItemsUseTheirTitleAndCardItemsTheAccountName() {
        let bill = BillTileStyle(item: item("s1", title: "Netflix", accountName: "Visa"))
        #expect(bill.monogram == "N")
        let card = BillTileStyle(item: item("cc_a1", title: "Visa Annual Fee", card: true, accountId: "a1", accountName: "Visa"))
        #expect(card.monogram == "V")
    }

    @Test func theHashIsStableAcrossLaunches() {
        // FNV-1a reference values, so a change of algorithm shows up as a failure.
        #expect(BillTileStyle.stableHash("") == 0x811c9dc5)
        #expect(BillTileStyle.stableHash("a") == 0xe40c292c)
        #expect(BillTileStyle.stableHash("foobar") == 0xbf9cf968)
        #expect(BillTileStyle.hashedAccent(key: "schedule-1") == BillTileStyle.hashedAccent(key: "schedule-1"))
    }

    @Test func theRotationHoldsOutTheRedFamilyAndGreen() {
        #expect(BillTileStyle.palette.count == 10)
        for held in [CatppuccinAccent.red, .maroon, .flamingo, .green] {
            #expect(!BillTileStyle.palette.contains(held))
        }
        let used = Set((0..<500).map { BillTileStyle.hashedAccent(key: "key-\($0)") })
        #expect(used == Set(BillTileStyle.palette))
    }

    @Test func scheduleTintsKeyOnTheScheduleIdAndCardTintsOnTheAccountId() {
        let one = BillTileStyle(item: item("s1", title: "Rent"))
        let renamed = BillTileStyle(item: item("s1", title: "Zebra"))
        #expect(one.accent == renamed.accent)
        #expect(one.accent == BillTileStyle.hashedAccent(key: "s1"))
        let card = BillTileStyle(item: item("cc_a1_1", title: "Visa", card: true, accountId: "a1", accountName: "Visa"))
        let fee = BillTileStyle(item: item("cc_fee_a1_1", title: "Visa Annual Fee", card: true, accountId: "a1", accountName: "Visa"))
        #expect(card.accent == BillTileStyle.hashedAccent(key: "a1"))
        #expect(fee.accent == card.accent)
    }

    @Test func incomeIsBlueAndCardItemsAreNeverIncome() {
        let payday = BillTileStyle(item: item("s1", title: "Payday", amount: 200_000))
        #expect(payday.accent == .blue)
        let bill = BillTileStyle(item: item("s1", title: "Rent", amount: -200_000))
        #expect(bill.accent == BillTileStyle.hashedAccent(key: "s1"))
        let positiveCard = BillTileStyle(item: item("cc_a1_1", amount: 500, card: true, accountId: "a1", accountName: "Visa"))
        #expect(positiveCard.accent == BillTileStyle.hashedAccent(key: "a1"))
    }

    @Test func overdueOverridesEveryTintIncludingIncome() {
        var payday = BillTileStyle(item: item("s1", amount: 200_000))
        #expect(payday.tint == .blue)
        payday.isOverdue = true
        #expect(payday.tint == .red)
    }

    @Test func aDayIsOverdueWhenAnyItemIsMissedNotOnlyTheFirst() throws {
        let items = [item("a", status: .upcoming), item("b", status: .missed), item("c", status: .paid)]
        let style = try #require(BillTileStyle.day(items))
        #expect(style.isOverdue)
        #expect(style.tint == .red)
        #expect(style.monogram == "R")
    }

    @Test func dueAndPaidDaysGetNoTileTreatment() throws {
        for status in [ScheduleStatus.due, .paid, .upcoming, .completed, .scheduled] {
            let style = try #require(BillTileStyle.day([item("a", status: status)]))
            #expect(!style.isOverdue)
            #expect(style.tint == style.accent)
        }
    }

    @Test func aDayShowsItsFirstItemInEngineOrder() throws {
        let items = [item("first", title: "Alpha"), item("second", title: "Beta", amount: 900)]
        let style = try #require(BillTileStyle.day(items))
        #expect(style.monogram == "A")
        #expect(style.accent == BillTileStyle.hashedAccent(key: "first"))
        #expect(BillTileStyle.day([]) == nil)
    }

    @Test func theTileIconIsTheChosenOneElseTheMonogram() {
        #expect(BillTileStyle(item: item("s1", title: "Rent")).icon == nil)
        for choice in ["🏠", "house.fill", "lucide:house"] {
            let chosen = BillTileStyle(item: item("s1", title: "Rent"), icons: ["s1": choice, "other": "💪"])
            #expect(chosen.icon == choice)
        }
        // An icon this device can't draw falls back to the monogram.
        for junk in ["not.a.real.symbol", "lucide:not-a-real-icon", "🏠🏠"] {
            #expect(BillTileStyle(item: item("s1", title: "Rent"), icons: ["s1": junk]).icon == nil)
        }
        // Card items have no icon, even if one shares their id.
        let card = BillTileStyle(item: item("cc_a1_1", card: true, accountId: "a1", accountName: "Visa"), icons: ["cc_a1_1": "💳"])
        #expect(card.icon == nil)
        #expect(card.monogram == "V")
    }

    // MARK: - Chosen tint

    @Test func aChosenTintBeatsIncomeBlueWhichBeatsTheHash() throws {
        let hashed = BillTileStyle.hashedAccent(key: "s1")
        let chosen = CatppuccinAccent.allCases.first { $0 != .blue && $0 != hashed }
        let tint = try #require(chosen)
        #expect(BillTileStyle(item: item("s1", amount: -100), tints: ["s1": tint]).accent == tint)
        #expect(BillTileStyle(item: item("s1", amount: 100), tints: ["s1": tint]).accent == tint)
        #expect(BillTileStyle(item: item("s1", amount: 100), tints: ["other": tint]).accent == .blue)
        #expect(BillTileStyle(item: item("s1", amount: -100), tints: ["other": tint]).accent == hashed)
        #expect(BillTileStyle(scheduleId: "s1", title: "Pay", isIncome: true, icon: nil, tint: tint).accent == tint)
    }

    @Test func everyAccentCanBeChosenIncludingTheHeldOutOnes() {
        for accent in CatppuccinAccent.allCases {
            #expect(BillTileStyle(item: item("s1"), tints: ["s1": accent]).accent == accent)
        }
    }

    @Test func aChosenRedFamilyTintStillGetsTheOverdueTreatment() throws {
        for accent in [CatppuccinAccent.red, .maroon, .flamingo, .green, .blue] {
            let calm = try #require(BillTileStyle.day([item("s1", status: .upcoming)], tints: ["s1": accent]))
            #expect(!calm.isOverdue)
            #expect(calm.tint == accent)
            #expect(calm.overdueDayColor == nil)
            let missed = try #require(BillTileStyle.day([item("s1", status: .missed)], tints: ["s1": accent]))
            #expect(missed.isOverdue)
            #expect(missed.tint == .red)
            #expect(missed.overdueDayColor != nil)
        }
    }

    @Test func automaticMatchesTheStyleBeforeTints() {
        for (id, amount) in [("s1", -100), ("s2", 100), ("s3", -5), ("cc_a1_1", -5)] {
            let bill = item(id, amount: amount, card: id.hasPrefix("cc"), accountId: "a1", accountName: "Visa")
            #expect(BillTileStyle(item: bill) == BillTileStyle(item: bill, tints: [:]))
            #expect(BillTileStyle(item: bill) == BillTileStyle(item: bill, tints: ["unrelated": .teal]))
        }
        let hashed = BillTileStyle(scheduleId: "s1", title: "Rent", isIncome: false, icon: nil)
        #expect(hashed.accent == BillTileStyle.hashedAccent(key: "s1"))
        #expect(BillTileStyle(scheduleId: "s1", title: "Pay", isIncome: true, icon: nil).accent == .blue)
    }

    @Test func aTintOnACardItemsScheduleIdIsIgnored() {
        let card = item("cc_a1_1", card: true, accountId: "a1", accountName: "Visa")
        #expect(BillTileStyle(item: card, tints: ["cc_a1_1": .teal, "a1": .teal]).accent == BillTileStyle.hashedAccent(key: "a1"))
    }
}

/// A monogram sits on its own tint over the grid card, so it is judged against the two
/// composited, as large text (WCAG 3:1): it is a bold 17 pt glyph, not body copy.
@Suite("Bill tile contrast")
struct BillTileContrastTests {
    private let minimumRatio = 3.0

    private func channels(_ color: UIColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }

    private func luminance(_ color: UIColor) -> Double {
        let c = channels(color)
        func linear(_ v: CGFloat) -> Double {
            v <= 0.03928 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    private func ratio(_ first: UIColor, _ second: UIColor) -> Double {
        let a = luminance(first)
        let b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func everyMonogramReadsOnItsOwnFill(style: UIUserInterfaceStyle) {
        let card = UIColor.secondarySystemGroupedBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        // The palette plus red, which an overdue day draws in whatever its items' own tints.
        for accent in BillTileStyle.palette + [.red] {
            let fill = composite(BillTileStyle.fillUIColor(accent, in: style), over: card)
            let monogram = BillTileStyle.monogramUIColor(accent, in: style)
            let value = ratio(monogram, fill)
            #expect(value >= minimumRatio, "\(accent.name) in \(style == .dark ? "dark" : "light") is \(value), needs \(minimumRatio)")
        }
    }

    @Test func fillStrengthIsAsMocked() {
        #expect(BillTileStyle.fillUIColor(.blue, in: .light).cgColor.alpha == 0.16)
        #expect(BillTileStyle.fillUIColor(.blue, in: .dark).cgColor.alpha == 0.20)
    }
}
