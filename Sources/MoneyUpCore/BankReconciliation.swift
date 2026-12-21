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

    /// Avoid consuming the same posting twice, even for two identical coffees.
    /// A date and amount alone are insufficient evidence of a merchant match.
    public func reconcile(with entries: [JournalEntry], accountID: UUID) -> [Review] {
        var names: [Movement: [Merchant]] = [:]
        var amounts: [Merchant: [Decimal]] = [:]
        for entry in entries {
            for posting in entry.postings where posting.accountID == accountID && posting.money.currency == currency {
                let day = entry.originContext.dayKey
                let amount = posting.money.amount
                let merchant = Merchant(day, entry.payee, amount)
                names[Movement(day: day, amount: amount), default: []].append(merchant)
                amounts[merchant, default: []].append(amount)
            }
        }
        let grouped = Dictionary(grouping: rows) { Movement(day: $0.dayKey, amount: $0.amount) }
        return rows.map { row in
            let movement = Movement(day: row.dayKey, amount: row.amount)
            let merchant = Merchant(row.dayKey, row.detail, row.amount)
            let candidates = names[movement] ?? []
            let status: Status
            if grouped[movement]?.count != 1 || candidates.count > 1 {
                status = .possibleRepeat
            } else if let candidate = candidates.first {
                status = !merchant.name.isEmpty && candidate == merchant ? .likelyMatch : .verifyPayee
            } else if !merchant.name.isEmpty, let others = amounts[merchant], let other = others.first {
                status = others.count == 1 ? .differentAmount(other) : .verifyPayee
            } else {
                status = .missing
            }
            return Review(row: row, status: status)
        }
    }
}
