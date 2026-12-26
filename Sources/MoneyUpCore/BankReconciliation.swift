import Foundation

extension BankStatement {
    public enum Status: Equatable, Sendable {
        case likelyMatch
        case possibleRepeat
        case differentAmount(Decimal)
        case missing
        case verifyPayee
    }

    public struct Review: Identifiable, Sendable {
        public let row: Row
        public let status: Status
        /// Present once on the first row of a repeated debit group.
        public let debitCheck: DebitCheck?
        public var id: Int { row.id }
    }

    private struct Movement: Hashable {
        let day: Int
        let amount: Decimal
    }

    private struct Merchant: Hashable {
        let day: Int
        let name: String
        let debit: Bool

        init(_ day: Int, _ text: String?, _ amount: Decimal) {
            self.day = day
            name = (text ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
            debit = amount < 0
        }
    }

    private struct Exact: Hashable {
        let merchant: Merchant
        let amount: Decimal

        init(_ day: Int, _ text: String?, _ amount: Decimal) {
            merchant = Merchant(day, text, amount)
            self.amount = amount
        }
    }

    /// Avoid consuming the same posting twice, even for two identical coffees.
    /// A date and amount alone are insufficient evidence of a merchant match.
    public func reconcile(with entries: [JournalEntry], accountID: UUID) -> [Review] {
        var ledger: [Exact: Int] = [:]
        var payeeChecks = Set<Movement>()
        var amounts: [Merchant: [Decimal]] = [:]
        for entry in entries {
            for posting in entry.postings where posting.accountID == accountID && posting.money.currency == currency {
                let day = entry.originContext.dayKey
                let amount = posting.money.amount
                let key = Exact(day, entry.payee, amount)
                ledger[key, default: 0] += 1
                payeeChecks.insert(Movement(day: day, amount: amount))
                amounts[key.merchant, default: []].append(amount)
            }
        }
        let keys = rows.map { Exact($0.dayKey, $0.detail, $0.amount) }
        let groups = Dictionary(grouping: rows.indices) { keys[$0] }
        // Different bank descriptions can include different reference numbers.
        // Ask to check the payee rather than recommending two missing expenses.
        var seen = Set<Movement>()
        for row in rows {
            let movement = Movement(day: row.dayKey, amount: row.amount)
            if !seen.insert(movement).inserted { payeeChecks.insert(movement) }
        }
        return rows.indices.map { index in
            let row = rows[index]
            let key = keys[index]
            let merchant = key.merchant
            let matches = ledger[key, default: 0]
            let group = groups[key] ?? []
            let status: Status
            var check: DebitCheck?
            if merchant.name.isEmpty {
                status = .verifyPayee
            } else if group.count > 1 || matches > 1 {
                status = .possibleRepeat
                if group.first == index, row.amount < 0, let unit = try? Money(-row.amount, currency: currency) {
                    check = DebitCheck(statementCount: group.count, ledgerCount: matches, unitAmount: unit)
                }
            } else if matches == 1 {
                status = .likelyMatch
            } else if payeeChecks.contains(Movement(day: row.dayKey, amount: row.amount)) {
                status = .verifyPayee
            } else if let others = amounts[merchant], let other = others.first {
                status = others.count == 1 ? .differentAmount(other) : .verifyPayee
            } else {
                status = .missing
            }
            return Review(row: row, status: status, debitCheck: check)
        }
    }
}
