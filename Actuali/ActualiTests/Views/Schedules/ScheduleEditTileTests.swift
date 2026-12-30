import Testing
@testable import Actuali

struct ScheduleEditTileTests {
    @Test(arguments: [("🏠", "🏠"), (" 🏠 ", "🏠"), ("🏠🏠", nil), ("house", nil), ("", nil), ("7", nil)] as [(String, String?)])
    func theTileTakesTheTypedEmojiOnlyWhenItIsOne(text: String, expected: String?) {
        #expect(ScheduleEditView.tileEmoji(usesEmoji: true, text: text) == expected)
    }

    @Test func monogramModeIgnoresWhateverIsTyped() {
        #expect(ScheduleEditView.tileEmoji(usesEmoji: false, text: "🏠") == nil)
    }

    @Test func thePreviewStyleMatchesTheCalendarsForTheSameSchedule() {
        let preview = BillTileStyle(scheduleId: "s1", title: "Figma", isIncome: false, emoji: nil)
        #expect(preview.monogram == "F")
        #expect(preview.accent == BillTileStyle.hashedAccent(key: "s1"))
        #expect(BillTileStyle(scheduleId: "s1", title: "Payday", isIncome: true, emoji: "💰").accent == .blue)
        #expect(BillTileStyle(scheduleId: "s1", title: "Payday", isIncome: true, emoji: "💰").glyph == "💰")
        #expect(BillTileStyle(scheduleId: "s1", title: "Payday", isIncome: true, emoji: "nope").glyph == "P")
    }
}
