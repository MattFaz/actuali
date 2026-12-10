import Foundation
import Testing
@testable import Actuali

struct ReceiptPromptTests {
    /// The tip is reported apart from the total that includes it.
    @Test func aTipIsKeptApartFromTheTotal() throws {
        let reply = #"{"orders":[{"payee":"Seasons 52","date":"2026-12-05","total":237.98,"tip":39.66,"items":[]}]}"#

        let order = try #require(ReceiptPrompt.decode(reply, categories: []).first)

        #expect(order.totalCents == 23798)
        #expect(order.tipCents == 3966)
    }

    private let categories = [
        AICategory(id: "cat-food", name: "Everyday: Groceries"),
        AICategory(id: "cat-home", name: "Everyday: Household"),
    ]

    @Test func decodesOrdersIntoCentsAndDayIntegers() throws {
        let reply = """
        {"orders":[{"payee":" Amazon ","date":"2026-12-05","total":42.18,"images":[2,3,0],"items":[
          {"name":"Olive oil","amount":12.99,"category_id":"cat-food"},
          {"name":"Dish soap","amount":25.5,"category_id":"cat-home"}]}]}
        """

        let orders = try ReceiptPrompt.decode(reply, categories: categories)

        #expect(orders == [ReceiptOrder(
            payee: "Amazon",
            date: 20_261_205,
            totalCents: 4218,
            items: [
                ReceiptItem(name: "Olive oil", amountCents: 1299, categoryId: "cat-food"),
                ReceiptItem(name: "Dish soap", amountCents: 2550, categoryId: "cat-home"),
            ],
            // The reply numbers images from 1; a number that can't be one is dropped.
            photoIndexes: [1, 2]
        )])
    }

    /// Models without strict structured output wrap the JSON in a code fence
    /// and prose; the object inside still decodes.
    @Test func decodesAReplyWrappedInACodeFence() throws {
        let reply = """
        Here you go:
        ```json
        {"orders":[{"payee":"Target","date":"","total":5,"items":[]}]}
        ```
        """

        let orders = try ReceiptPrompt.decode(reply, categories: categories)

        #expect(orders == [ReceiptOrder(payee: "Target", date: nil, totalCents: 500, items: [])])
    }

    /// Not every model enforces the schema's enum, and an invented category
    /// must not reach the budget.
    @Test(arguments: ["", "cat-invented"])
    func aCategoryThatWasNotOfferedBecomesNil(_ categoryId: String) throws {
        let reply = """
        {"orders":[{"payee":"Shop","date":"2026-01-02","total":1,"items":[
          {"name":"Thing","amount":1,"category_id":"\(categoryId)"}]}]}
        """

        let orders = try ReceiptPrompt.decode(reply, categories: categories)

        #expect(orders.first?.items.first?.categoryId == nil)
    }

    @Test(arguments: ["not a date", "2026-13-01", "2026-12", "12/05/2026"])
    func anUnreadableDateBecomesNil(_ date: String) throws {
        let reply = #"{"orders":[{"payee":"Shop","date":"\#(date)","total":1,"items":[]}]}"#

        #expect(try ReceiptPrompt.decode(reply, categories: categories).first?.date == nil)
    }

    @Test(arguments: ["", "no json here", #"{"orders":"nope"}"#, #"{"orders":[{"payee":"Shop"}]}"#])
    func aReplyThatIsNotTheSchemaIsAnInvalidResponse(_ reply: String) {
        #expect(throws: LLMError.invalidResponse) {
            _ = try ReceiptPrompt.decode(reply, categories: categories)
        }
    }

    /// The category enum is what stops a strict-mode model inventing ids; the
    /// empty string is its way to say "none fits".
    /// A barcode or an order number read as an amount makes the reply
    /// untrustworthy, rather than an order of a trillion.
    @Test(arguments: [
        #"{"orders":[{"payee":"Shop","date":"","total":4006381333931.0,"items":[]}]}"#,
        #"{"orders":[{"payee":"Shop","date":"","total":12.5,"items":[{"name":"Code","amount":1e15,"category_id":""}]}]}"#,
    ])
    func anAmountNoReceiptCouldShowIsAnInvalidReply(_ reply: String) {
        #expect(throws: LLMError.invalidResponse) {
            _ = try ReceiptPrompt.decode(reply, categories: [])
        }
    }

    @Test func schemaLimitsCategoriesToTheOfferedIdsPlusNone() throws {
        let schema = ReceiptPrompt.schema(categories: categories)

        let orders = try #require((schema["properties"] as? [String: Any])?["orders"] as? [String: Any])
        let order = try #require(orders["items"] as? [String: Any])
        let items = try #require((order["properties"] as? [String: Any])?["items"] as? [String: Any])
        let item = try #require(items["items"] as? [String: Any])
        let categoryId = try #require((item["properties"] as? [String: Any])?["category_id"] as? [String: Any])

        #expect(categoryId["enum"] as? [String] == ["cat-food", "cat-home", ""])
        #expect(item["required"] as? [String] == ["amount", "category_id", "name"])
        #expect(item["additionalProperties"] as? Bool == false)
        #expect(order["required"] as? [String] == ["date", "images", "items", "payee", "tip", "total"])
    }

    @Test func userTextListsEveryCategoryWithItsId() {
        let text = ReceiptPrompt.userText(categories: categories)

        #expect(text.contains("cat-food: Everyday: Groceries"))
        #expect(text.contains("cat-home: Everyday: Household"))
    }
}
