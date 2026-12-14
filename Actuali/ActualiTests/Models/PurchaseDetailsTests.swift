import Foundation
import Testing
@testable import Actuali

struct PurchaseDetailsTests {
    static func block(_ json: String) -> String {
        "🛒 #trip\n--- purchase-details:v1 ---\n\(json)\n--- end purchase-details ---"
    }

    static let taggedBlock = block(##"{"v":1,"orders":[{"items":[{"title":"#trip"}]}],"extra":42}"##)

    @Test(arguments: ["", "Gift\n", "\n", "Gift\r\n", "Line one\n\nLine two\n"])
    func roundTrip(prefix: String) throws {
        let notes = prefix + Self.taggedBlock
        let note = PurchaseNote(notes)
        #expect(note.userText == String(decoding: prefix.utf8.dropLast(), as: UTF8.self))
        #expect(note.summary == "🛒 #trip")
        #expect(note.replacingUserText(note.userText).utf8.elementsEqual(notes.utf8))
        let details = try #require(note.details)
        #expect(details.orders.first?.items.first?.title == "#trip")
        #expect(details.isVerified)
    }

    @Test func editsPreserveReceipt() {
        let block = Self.taggedBlock
        let note = PurchaseNote("Gift\n" + block + "\nBelow")
        #expect(note.userText == "Gift\nBelow")
        #expect(note.replacingUserText("New\nBelow") == "New\n" + block + "\nBelow")
        #expect(note.replacingUserText("New") == "New\n" + block)
        #expect(note.replacingUserText("") == block)
        #expect(note.copyingText(to: nil) == "Gift\nBelow")
        #expect(note.copyingText(to: "Old\n" + Self.block("{}")) == "Gift\nBelow\n" + Self.block("{}"))
    }

    @Test func tagsOnlyUseUserText() {
        let notes = "Gift #home\n" + Self.taggedBlock + "\nBelow #after"
        #expect(TagFilter.extractHashtags(from: notes) == ["#home", "#after"])
        #expect(!TagFilter.notesContainTag(notes, tag: "#trip", caseSensitive: false))
        #expect(TransactionBulkEdit.notes(adding: "trip", to: notes) == "Gift #home #trip\n" + Self.taggedBlock + "\nBelow #after")
    }

    @Test(arguments: [
        "Plain", String(taggedBlock.dropLast()), taggedBlock + "\n" + taggedBlock,
        taggedBlock.replacingOccurrences(of: "🛒 ", with: ""),
        taggedBlock.replacingOccurrences(of: "v1", with: "v١"),
        block("extra\n{}"),
    ])
    func damagedEnvelopeStaysEditable(_ notes: String) {
        #expect(PurchaseNote(notes).userText == notes)
        #expect(PurchaseNote(notes).summary == nil)
    }

    @Test(arguments: [
        block("{"), block(#"{"v":2,"orders":[]}"#), taggedBlock.replacingOccurrences(of: "v1", with: "v2"),
        block(#"{"v":1,"orders":[{"items":[{}]}]}"#),
        block(#"{"v":1,"orders":[{"items":[{"title":"a","qty":0}]}]}"#),
        block(#"{"v":1,"charge_minor":-9223372036854775808,"orders":[]}"#),
        block(#"{"v":1,"more_items":9223372036854775807,"orders":[]}"#),
        block(#"{"v":1,"orders":[{"items":[],"discount_minor":-9223372036854775808}]}"#),
        block(#"{"v":1,"orders":[{"items":[{"title":"a","total_minor":1000000000001}]}]}"#),
        taggedBlock.replacingOccurrences(of: "42", with: "\"" + String(repeating: "é", count: 2000) + "\""),
    ])
    func unreadableBlockKeepsSummaryAndOriginalBytes(_ block: String) {
        let note = PurchaseNote(block)
        #expect(note.details == nil)
        #expect(note.summary == "🛒 #trip")
        #expect(note.replacingUserText("Gift") == "Gift\n" + block)
    }

    @Test func limitsApplyAcrossOrders() throws {
        let title = String(repeating: "a", count: 110)
        let items = Array(repeating: #"{"title":"x"}"#, count: 27).joined(separator: ",")
        let json = #"{"v":1,"allocation":"unknown","more_items":2,"orders":[{"items":[{"title":"\#(title)"}]},{"items":[\#(items)]}]}"#
        let details = try #require(PurchaseNote(Self.block(json)).details)
        #expect(!details.isVerified)
        #expect(details.orders.first?.items.first?.title.count == 100)
        #expect(details.orders.last?.items.count == 24)
        #expect(details.moreItems == 5)
    }

    @Test(arguments: [
        ("https://shop.example/order", true), ("http://shop.example", false), ("https:///x", false),
        ("https://user@shop.example", false), ("https://u:p@shop.example", false), ("javascript:alert(1)", false),
    ])
    func onlyHTTPSWithoutCredentials(_ url: String, allowed: Bool) {
        #expect((PurchaseDetails.httpsURL(url) != nil) == allowed)
    }

    @Test func clearingNotesTakesTheTextThenTheReceipt() {
        let note = PurchaseNote("Gift\n" + Self.taggedBlock)
        let first = AddTransactionView.clearingNotes("Gift", purchase: note)
        #expect(first.0 == "" && first.1.summary != nil)
        let second = AddTransactionView.clearingNotes(first.0, purchase: first.1)
        #expect(second.1.summary == nil && second.1.replacingUserText("").isEmpty)
    }
}
