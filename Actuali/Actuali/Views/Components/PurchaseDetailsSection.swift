import SwiftUI

struct PurchaseDetailsSection: View {
    let details: PurchaseDetails
    let transactionAmount: Int
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale

    var body: some View {
        Section("Order details") {
            ForEach(details.orders.indices, id: \.self) { index in
                let order = details.orders[index]
                if details.orders.count > 1, let id = order.id {
                    Text(verbatim: id).font(.headline)
                }
                ForEach(order.items.indices, id: \.self) { index in
                    let item = order.items[index]
                    LabeledContent {
                        if let total = item.totalMinor {
                            amount(total)
                        }
                    } label: {
                        Text(verbatim: item.title).lineLimit(3)
                        if let qty = item.qty, qty > 1 {
                            Text(verbatim: "× \(qty.formatted(.number.locale(locale)))")
                        }
                    }
                    .accessibilityIdentifier("purchaseDetails.item")
                }
                if let tax = order.taxMinor, tax != 0 {
                    LabeledContent("Tax") { amount(tax) }
                }
                if let shipping = order.shippingMinor, shipping != 0 {
                    LabeledContent("Shipping") { amount(shipping) }
                }
                if let discount = order.discountMinor, discount != 0 {
                    LabeledContent("Discount") { amount(-abs(discount)) }
                }
                if !details.isVerified, let total = order.totalMinor {
                    LabeledContent("Total") { amount(total) }.bold()
                }
            }
            if let more = details.moreItems, more > 0 {
                Text("…and \(more) more").foregroundStyle(.secondary)
            }
            if details.isVerified {
                let row = Self.chargeRow(details, transactionAmount: transactionAmount)
                LabeledContent {
                    amount(row.amount)
                } label: {
                    if row.isRefund {
                        Text("Total refunded")
                    } else {
                        Text("Total")
                    }
                }
                .bold()
                .accessibilityIdentifier("purchaseDetails.total")
            }
        }
        // Own section so the link doesn't sit between the line items and the total.
        let links = Self.orderLinks(details)
        if !links.isEmpty {
            Section {
                ForEach(links, id: \.self) { url in
                    Link(destination: url) {
                        Label("View order on \(Self.linkLabel(for: url, merchant: details.merchant))", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityIdentifier("purchaseDetails.orderLink")
                }
            }
        }
    }

    /// The merchant comes from an external writer. Always show the actual destination.
    nonisolated static func linkLabel(for url: URL, merchant: String?) -> String {
        let host = url.host(percentEncoded: true) ?? ""
        let name = merchant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty || name == host ? host : "\(name) (\(host))"
    }

    /// One link per distinct order page: two shipments of one order can share a URL.
    nonisolated static func orderLinks(_ details: PurchaseDetails) -> [URL] {
        details.orders.compactMap { PurchaseDetails.httpsURL($0.url) }
            .reduce(into: []) {
                if !$0.contains($1) {
                    $0.append($1)
                }
            }
    }

    /// A positive charge is money back to the account, so the row reads as a refund.
    nonisolated static func chargeRow(_ details: PurchaseDetails, transactionAmount: Int) -> (amount: Int, isRefund: Bool) {
        let charge = details.chargeMinor ?? transactionAmount
        return (Int(clamping: charge.magnitude), charge > 0)
    }

    private func amount(_ cents: Int) -> Text {
        Text(verbatim: budgetStore.displayBalance(cents, locale: locale)).monospacedDigit()
    }
}
