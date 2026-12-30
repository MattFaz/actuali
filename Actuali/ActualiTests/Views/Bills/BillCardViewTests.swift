import SwiftUI
import Testing
import UIKit
@testable import Actuali

@MainActor
struct BillCardViewTests {
    private func schedule(_ id: String) -> ScheduleSummary {
        ScheduleSummary(
            id: id, name: nil, ruleId: nil, nextDate: nil, nextDateRowId: nil, baseNextDateTs: nil,
            accountId: nil, payeeId: nil, amount: nil, amountOp: .isExactly, dateOp: nil,
            dateCondition: nil, postsTransaction: false, completed: false,
            customUpcomingLength: nil, sortOrder: nil, isCustom: false,
            conditionsJSON: nil, actionsJSON: nil
        )
    }

    private func card(_ item: BillCalendarItem, emojis: [String: String] = [:]) -> some View {
        BillCardView(
            item: item, style: BillTileStyle(item: item, emojis: emojis), budgetStore: BudgetStore.previewInstance(),
            onEdit: {}, onPost: { _ in }, onSkip: {}, onDelete: {}
        )
        .padding(.vertical, 8)
    }

    private func item(_ id: String, status: ScheduleStatus = .upcoming, card: Bool = false) -> BillCalendarItem {
        BillCalendarItem(
            id: "\(id)_1", date: DayDate(year: 2026, month: 11, day: 18), title: card ? "Visa Annual Fee" : "Figma",
            amount: -2000, categoryName: nil, accountName: card ? "Visa" : nil, accountId: card ? "a1" : nil,
            status: status, kind: card ? .creditCard : .schedule(schedule(id)), relativeDueText: "Due in 6 days"
        )
    }

    /// Inside the circle (centre 32 pt in, 12 pt padding + 8 pt), clear of the 17 to 19 pt glyph.
    private func circleFill(_ pixels: RenderedPixels) -> (x: Int, y: Int) {
        (x: 12 + 6, y: pixels.height / 2)
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func theCircleIsTheItemsSoftTintNotTheTertiaryFill(scheme: ColorScheme, withEmoji: Bool) throws {
        let figma = item("s1")
        let style = scheme == .dark ? UIUserInterfaceStyle.dark : .light
        let pixels = try RenderedPixels(card(figma, emojis: withEmoji ? ["s1": "🧩"] : [:]), scheme: scheme, width: 340)
        let cardBackground = UIColor.secondarySystemGroupedBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        let expected = composite(BillTileStyle.fillUIColor(BillTileStyle(item: figma).accent, in: style), over: cardBackground)
        let point = circleFill(pixels)
        #expect(pixels.matches(expected, x: point.x, y: point.y), "got \(pixels.color(x: point.x, y: point.y))")
    }

    @Test func aCreditCardItemUsesItsAccountsTint() throws {
        let bill = item("cc_a1_1", card: true)
        let pixels = try RenderedPixels(card(bill), width: 340)
        let white = UIColor.secondarySystemGroupedBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let expected = composite(BillTileStyle.fillUIColor(BillTileStyle.hashedAccent(key: "a1"), in: .light), over: white)
        let point = circleFill(pixels)
        #expect(pixels.matches(expected, x: point.x, y: point.y), "got \(pixels.color(x: point.x, y: point.y))")
    }
}
