import Testing
@testable import Actuali

struct SyncedSettingsTests {
    private let key = "showBalancePills"

    private func plan(local: String, base: String?, remote: String?) -> SyncedSettings.Plan {
        SyncedSettings.plan(
            local: [key: local],
            base: base.map { [key: $0] } ?? [:],
            remote: remote.map { [key: $0] } ?? [:]
        )
    }

    @Test func aMissingRowIsNotWrittenUntilTheSettingChanges() {
        let first = plan(local: "false", base: nil, remote: nil)
        #expect(first.write.isEmpty && first.apply.isEmpty)
        #expect(first.base == [key: "false"])

        let unchanged = plan(local: "false", base: "false", remote: nil)
        #expect(unchanged.write.isEmpty && unchanged.apply.isEmpty)

        let changed = plan(local: "true", base: "false", remote: nil)
        #expect(changed.write == [key: "true"])
        #expect(changed.base == [key: "true"])
    }

    @Test func aSettingWithNoHistoryTakesTheSyncedValue() {
        let result = plan(local: "true", base: nil, remote: "false")
        #expect(result.apply == [key: "false"])
        #expect(result.write.isEmpty)
    }

    @Test func aLocalChangeIsWritten() {
        let result = plan(local: "false", base: "true", remote: "true")
        #expect(result.write == [key: "false"])
        #expect(result.apply.isEmpty)
    }

    @Test func aRemoteChangeIsApplied() {
        let result = plan(local: "true", base: "true", remote: "false")
        #expect(result.apply == [key: "false"])
        #expect(result.base == [key: "false"])
        #expect(result.write.isEmpty)
    }

    @Test func whenBothChangedThisDeviceWins() {
        let result = plan(local: "false", base: "true", remote: "maybe-not")
        #expect(result.write.isEmpty && result.apply.isEmpty)
        let both = SyncedSettings.plan(local: [key: "false"], base: [key: "x"], remote: [key: "true"])
        #expect(both.write == [key: "false"])
    }

    @Test func theMonthStartIsComparedByMeaning() {
        let payday = #"{"day":25,"adjustment":"previousWorkingDay","weekend":["fri","sat"]}"#
        let reordered = #"{ "weekend": ["sat", "fri"], "adjustment": "previousWorkingDay", "day": 25 }"#
        let key = SyncedSettings.monthStart
        let same = SyncedSettings.plan(local: [key: payday], base: [key: payday], remote: [key: reordered])
        #expect(same.write.isEmpty && same.apply.isEmpty)
        let junk = SyncedSettings.plan(local: [key: payday], base: [:], remote: [key: "true"])
        #expect(junk.write.isEmpty && junk.apply.isEmpty)
    }

    @Test func agreementAndJunkRowsChangeNothing() {
        let same = plan(local: "true", base: "false", remote: "true")
        #expect(same.write.isEmpty && same.apply.isEmpty)
        #expect(same.base == [key: "true"])
    }
}
