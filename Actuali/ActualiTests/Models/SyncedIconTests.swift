import Foundation
import Testing
@testable import Actuali

struct SyncedIconTests {
    @Test func localNamesMapToSyncedKeysAndBack() {
        #expect(SyncedIcon.syncedKey(forLocal: "🏠") == "emoji:🏠")
        #expect(SyncedIcon.syncedKey(forLocal: "lucide:house") == "lucide:house")
        #expect(SyncedIcon.syncedKey(forLocal: "house.fill") == "symbol:house.fill")
        #expect(SyncedIcon.localName(forSynced: "emoji:🏠") == "🏠")
        #expect(SyncedIcon.localName(forSynced: "lucide:house") == "lucide:house")
        #expect(SyncedIcon.localName(forSynced: "symbol:house.fill") == "house.fill")
        #expect(SyncedIcon.localName(forSynced: "other:x") == nil)
        #expect(SyncedIcon.localName(forSynced: "emoji:") == nil)
    }

    @Test func decodesIconAndColorAndIgnoresJunk() {
        #expect(SyncedIcon.decode(#"{"icon":"emoji:🏠","color":"3478F6"}"#) == .init(icon: "emoji:🏠", color: "3478F6"))
        #expect(SyncedIcon.decode(#"{"color":"3478F6"}"#) == .init(icon: nil, color: "3478F6"))
        #expect(SyncedIcon.decode(#"{"icon":null,"color":"3478F6"}"#) == .init(icon: nil, color: "3478F6"))
        #expect(SyncedIcon.decode(#"{"icon":"🏠"}"#) == nil)
        #expect(SyncedIcon.decode(#"{"icon":1}"#) == nil)
        #expect(SyncedIcon.decode("not json") == nil)
        #expect(SyncedIcon.decode(nil) == nil)
    }

    @Test func encodeKeepsUnknownFieldsAndClearsAnEmptyRow() throws {
        let value = try #require(SyncedIcon.encode(existing: #"{"other":1}"#, icon: "emoji:🏠", color: "3478F6"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
        #expect(object["icon"] as? String == "emoji:🏠")
        #expect(object["color"] as? String == "3478F6")
        #expect(object["other"] as? Int == 1)
        #expect(SyncedIcon.encode(existing: #"{"icon":"emoji:🏠"}"#, icon: nil, color: nil) == nil)
        #expect(SyncedIcon.encode(existing: nil, icon: "emoji:🏠", color: nil) == #"{"icon":"emoji:🏠"}"#)
    }
}
