import Foundation

struct UnusualSpending: Identifiable, Equatable {
    let id: String
    let name: String
    let transactionDate: Int?
    let amount: Int
    let median: Int

    static func alerts(_ transactions: [Transaction], today: DayDate) -> [Self] {
        let start = DayDate(year: today.year, month: today.month, day: 1)
        let earliest = start.adding(months: -3).yyyymmdd
        let current = start.yyyymmdd
        let end = today.yyyymmdd
        var charges: [String: [Int]] = [:]
        var spending: [String: [Int: Int128]] = [:]
        var names: [String: String] = [:]
        var purchases: [Transaction] = []

        for row in transactions where (earliest...end).contains(row.date)
            && !row.tombstone && !row.isParent && row.transferId == nil && row.transferAcct == nil {
            if let category = row.categoryId {
                spending[category, default: [:]][row.date / 100, default: 0] -= Int128(row.amount)
                if row.date >= current {
                    names[category] = row.categoryName
                }
            }
            // Split portions count toward categories, but aren't standalone purchases.
            guard row.parentId == nil, row.amount < 0, row.amount != .min, let payee = row.payeeId else { continue }
            if row.date < current {
                charges[payee, default: []].append(-row.amount)
            } else {
                purchases.append(row)
            }
        }

        let medians = charges.compactMapValues { amounts -> Int? in
            guard amounts.count >= 3 else { return nil }
            let sorted = amounts.sorted()
            let low = sorted[(sorted.count - 1) / 2]
            return low + (sorted[sorted.count / 2] - low) / 2
        }
        var alerts: [Self] = []
        for row in purchases {
            guard let payee = row.payeeId, let name = row.payeeName, !name.isEmpty,
                  let median = medians[payee], -row.amount / 2 >= median else { continue }
            alerts.append(Self(id: "transaction.\(row.id)", name: name, transactionDate: row.date,
                               amount: -row.amount, median: median))
        }
        for (category, name) in names where !name.isEmpty {
            guard var months = spending[category], let total = months.removeValue(forKey: current / 100),
                  let amount = Int(exactly: total), amount > 0,
                  months.count == 3, months.values.allSatisfy({ $0 > 0 }) else { continue }
            // Compare against full months so a recurring bill paid early won't trigger an alert.
            guard let median = Int(exactly: months.values.sorted()[1]), amount - median >= median - median / 2 else { continue }
            alerts.append(Self(id: "category.\(category)", name: name, transactionDate: nil,
                               amount: amount, median: median))
        }
        return alerts.sorted {
            let lhs = $0.amount - $0.median, rhs = $1.amount - $1.median
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
    }
}
