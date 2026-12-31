import Testing
@testable import Actuali

struct ScheduleEditTileTests {
    @Test func thePreviewStyleMatchesTheCalendarsForTheSameSchedule() {
        let preview = BillTileStyle(scheduleId: "s1", title: "Figma", isIncome: false, icon: nil)
        #expect(preview.monogram == "F")
        #expect(preview.icon == nil)
        #expect(preview.accent == BillTileStyle.hashedAccent(key: "s1"))
        #expect(BillTileStyle(scheduleId: "s1", title: "Payday", isIncome: true, icon: "💰").accent == .blue)
    }

    @Test(arguments: ["💰", "banknote.fill", "lucide:house"])
    func thePreviewTakesAnyIconThePickerOffers(choice: String) {
        #expect(BillTileStyle(scheduleId: "s1", title: "Payday", isIncome: true, icon: choice).icon == choice)
    }

    @Test(arguments: ["nope", "not.a.real.symbol", "lucide:not-a-real-icon"])
    func thePreviewFallsBackToTheMonogramForAnIconItCannotDraw(choice: String) {
        let style = BillTileStyle(scheduleId: "s1", title: "Payday", isIncome: true, icon: choice)
        #expect(style.icon == nil)
        #expect(style.monogram == "P")
    }
}
