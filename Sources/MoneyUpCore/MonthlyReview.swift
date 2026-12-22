import Foundation

public struct MonthToDate: Sendable {
    public let current: DateInterval
    public let previous: DateInterval

    public init?(now: Date, calendar: Calendar) {
        guard let month = calendar.dateInterval(of: .month, for: now),
              let start = calendar.date(byAdding: .month, value: -1, to: month.start),
              let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
              let priorEnd = calendar.date(byAdding: .day, value: calendar.component(.day, from: now), to: start),
              start < month.start, month.start < end, priorEnd > start else { return nil }
        current = DateInterval(start: month.start, end: end)
        previous = DateInterval(start: start, end: min(priorEnd, month.start))
    }
}

public struct MonthlyReview: Sendable {
    public struct Category: Sendable, Identifiable {
        public let accountID: UUID
        public let spent: Money
        public let change: Money
        public let elevated: Bool
        public var id: String { accountID.uuidString + spent.currency.value }
    }

    private struct Key: Hashable {
        let account: UUID
        let currency: CurrencyCode
    }

    private struct RepeatKey: Hashable {
        let day: Int
        let payee: String
        let source: Key
        let amount: Decimal
    }

    public let totals: [WeeklyMovement]
    public let categories: [Category]
    public let possibleRepeats: Int
    private let repeatCounts: [CurrencyCode: Int]

    public func possibleRepeats(in currency: CurrencyCode?) -> Int {
        guard let currency else { return possibleRepeats }
        return repeatCounts[currency, default: 0]
    }

    /// Input arrays must already be scoped by the ledger's financial day keys.
    public init(current: [JournalEntry], previous: [JournalEntry], accounts: [LedgerAccount]) throws {
        let history = HistoryQuery()
        totals = try WeeklyMovement.compare(
            current: history.summary(for: current, accounts: accounts),
            previous: history.summary(for: previous, accounts: accounts)
        )
        let kinds = Dictionary(accounts.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        func net(_ entries: [JournalEntry]) throws -> [Key: Decimal] {
            var values: [Key: Decimal] = [:]
            for entry in entries {
                for line in entry.postings where kinds[line.accountID] == .expense {
                    let key = Key(account: line.accountID, currency: line.money.currency)
                    values[key] = try CheckedDecimal.adding(values[key] ?? 0, line.money.amount)
                }
            }
            return values
        }
        let before = try net(previous)
        let after = try net(current)
        categories = try Set(before.keys).union(after.keys).map { key in
            let prior = before[key] ?? 0
            let amount = after[key] ?? 0
            let threshold = try CheckedDecimal.multiplying(prior, Decimal(125) / 100)
            return Category(
                accountID: key.account, spent: try Money(amount, currency: key.currency),
                change: try Money(CheckedDecimal.subtracting(amount, prior), currency: key.currency),
                elevated: prior > 0 && amount >= threshold
            )
        }.sorted {
            if $0.spent.currency != $1.spent.currency { return $0.spent.currency < $1.spent.currency }
            if $0.spent.amount != $1.spent.amount { return $0.spent.amount > $1.spent.amount }
            return $0.id < $1.id
        }
        var seen = Set<RepeatKey>()
        var repeats: [CurrencyCode: Int] = [:]
        for entry in current where entry.kind == .expense {
            guard let payee = entry.payee?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !payee.isEmpty else { continue }
            let sources = entry.postings.filter {
                (kinds[$0.accountID] == .asset || kinds[$0.accountID] == .liability) && $0.money.amount < 0
            }
            guard sources.count == 1, let source = sources.first else { continue }
            let key = RepeatKey(day: entry.originContext.dayKey, payee: payee,
                                source: Key(account: source.accountID, currency: source.money.currency),
                                amount: source.money.amount)
            if !seen.insert(key).inserted { repeats[source.money.currency, default: 0] += 1 }
        }
        repeatCounts = repeats
        possibleRepeats = repeats.values.reduce(0, +)
    }
}
