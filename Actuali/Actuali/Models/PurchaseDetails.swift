import Foundation

/// Keep the original block, including unknown fields, even if we can't decode it.
struct PurchaseNote {
    var before: String?
    var after: String?
    private var block: String?
    private(set) var summary: String?
    private var payload: Substring?

    init(_ notes: String) {
        before = notes
        guard notes.utf8.contains(UInt8(ascii: "\n")) else { return }

        // Split on bytes so a trailing CR or leading combining mark stays intact.
        let lines = notes.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map(Substring.init)
        // Built once per note: Regex isn't Sendable, so it can't be a static.
        let startMarker = /--- purchase-details:v[0-9]+ ---/.matchingSemantics(.unicodeScalar)
        let starts = lines.indices.filter { lines[$0].wholeMatch(of: startMarker) != nil }
        let ends = lines.indices.filter { lines[$0] == "--- end purchase-details ---" }
        guard starts.count == 1, let start = starts.first, start > 0, ends == [start + 2],
              lines[start - 1].utf8.starts(with: "🛒 ".utf8) else { return }

        before = start > 1 ? lines[..<(start - 1)].joined(separator: "\n") : nil
        after = start + 3 < lines.count ? lines[(start + 3)...].joined(separator: "\n") : nil
        summary = String(lines[start - 1])
        let raw = lines[(start - 1)...(start + 2)].joined(separator: "\n")
        block = raw
        if lines[start] == "--- purchase-details:v1 ---", raw.utf8.count <= 4000 {
            payload = lines[start + 1]
        }
    }

    var userText: String {
        guard after != nil else { return before ?? "" }
        return [before, after].compactMap(\.self).joined(separator: "\n")
    }

    var visibleText: String {
        [before, summary, after].compactMap(\.self).joined(separator: "\n")
    }

    var notes: String {
        [before, block, after].compactMap(\.self).joined(separator: "\n")
    }

    func replacingUserText(_ text: String) -> String {
        guard let block else { return text }
        if text.utf8.elementsEqual(userText.utf8) {
            return notes
        }
        // Preserve an unchanged suffix. Otherwise put the block after the edited text.
        if let after {
            let suffix = ("\n" + after).utf8
            if text.utf8.suffix(suffix.count).elementsEqual(suffix) {
                return String(decoding: text.utf8.dropLast(suffix.count), as: UTF8.self) + "\n" + block + "\n" + after
            }
        }
        return text.isEmpty ? block : text + "\n" + block
    }

    /// Transfers share the user's text, but each leg keeps its own receipt.
    func copyingText(to target: String?) -> String? {
        let result = PurchaseNote(target ?? "").replacingUserText(userText)
        return result.isEmpty ? nil : result
    }

    /// Only the editor needs to decode JSON. Lists and tag filters use the envelope.
    var details: PurchaseDetails? {
        guard let payload else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard var details = try? decoder.decode(PurchaseDetails.self, from: Data(payload.utf8)),
              details.v == 1, details.hasValidNumbers else { return nil }

        var remaining = 25
        for index in details.orders.indices {
            let items = details.orders[index].items
            details.orders[index].items = items.prefix(remaining).map { item in
                var item = item
                item.title = String(item.title.prefix(100))
                return item
            }
            if items.count > remaining {
                details.moreItems = (details.moreItems ?? 0) + items.count - remaining
            }
            remaining = max(0, remaining - items.count)
        }
        return details
    }
}

struct PurchaseDetails: Decodable {
    struct Item: Decodable {
        var title: String
        let qty: Int?
        let totalMinor: Int?
    }

    struct Order: Decodable {
        let id: String?
        let url: String?
        let totalMinor: Int?
        let taxMinor: Int?
        let shippingMinor: Int?
        let discountMinor: Int?
        var items: [Item]
    }

    let v: Int
    let merchant: String?
    let chargeMinor: Int?
    let allocation: String?
    var orders: [Order]
    var moreItems: Int?

    var isVerified: Bool {
        allocation == nil || allocation == "verified"
    }

    /// Reject extreme values before formatting or negating them, including Int.min.
    fileprivate var hasValidNumbers: Bool {
        func valid(_ value: Int?) -> Bool {
            (value ?? 0).magnitude <= 1_000_000_000_000
        }
        return valid(chargeMinor) && valid(moreItems) && orders.allSatisfy { order in
            [order.totalMinor, order.taxMinor, order.shippingMinor, order.discountMinor].allSatisfy(valid)
                && order.items.allSatisfy { ($0.qty ?? 1) > 0 && valid($0.qty) && valid($0.totalMinor) }
        }
    }

    static func httpsURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.host()?.isEmpty == false else { return nil }
        return url
    }
}
