import Foundation

/// Private reconciliation notes. A promised refund never changes cash, and a
/// friend's settlement never changes the cost of the purchase.
public struct PaymentFollowUp: Identifiable, Equatable, Sendable, Codable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case refund, deposit, reimbursement, shared }
    public enum Issue: Error, Equatable { case invalid, capacity, changed }
    public enum Action: Codable, Equatable, Sendable {
        /// Nil beneficiary shares the credit across the whole party. Zero is the payer.
        case refund(original: Decimal, credited: Decimal, beneficiary: Int?)
        /// Positive means received from a friend. Negative means paid back to a friend.
        case settlement(person: Int, received: Decimal)
    }
    public struct Event: Identifiable, Codable, Equatable, Sendable {
        public let id: UUID
        public let date: Date
        public let action: Action
    }
    public let id: UUID
    public let kind: Kind
    public let title: String
    public let price: Money
    public let debit: Money
    public let expected: Decimal
    public let friends: [String]
    public let createdAt: Date
    public let due: Date?
    public let sourceEntryID: UUID?
    public private(set) var events: [Event] = []

    public init(kind: Kind, title: String, price: Money, debit: Money, expected: Decimal,
                friends: [String] = [], createdAt: Date, due: Date? = nil, sourceEntryID: UUID? = nil) throws {
        id = UUID()
        self.kind = kind
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.price = price
        self.debit = debit
        self.expected = expected
        self.friends = friends.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.createdAt = createdAt
        self.due = due
        self.sourceEntryID = sourceEntryID
        _ = try overview()
    }

    public struct Overview: Equatable, Sendable {
        public let pending: Money
        public let originalRefunded: Money
        public let credited: Money
        /// Original debit pro-rated to the refunded portion, less actual credit.
        public let difference: Money
        public let cashOutflow: Money
        public let personalCost: Money
        /// Signed. Positive means still owed to the payer.
        public let balances: [Money]
        public var isSettled: Bool { pending.isZero && balances.allSatisfy(\.isZero) }
    }

    public func recording(_ action: Action, at date: Date) throws -> Self {
        guard events.count < 64 else { throw Issue.capacity }
        var copy = self
        copy.events.append(Event(id: UUID(), date: date, action: action))
        _ = try copy.overview()
        return copy
    }

    public func undoingLast() -> Self {
        var copy = self
        _ = copy.events.popLast()
        return copy
    }

    private static func validName(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 160
            && value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private func validate() throws {
        guard ["SGD", "MYR"].contains(price.currency.value), ["SGD", "MYR"].contains(debit.currency.value),
              price.amount > 0, debit.amount > 0, expected >= 0, expected <= price.amount,
              price.currency != debit.currency || price == debit,
              Self.validName(title), friends.count <= 11, friends.allSatisfy(Self.validName),
              Set(friends.map { $0.lowercased() }).count == friends.count,
              kind == .shared ? !friends.isEmpty : (friends.isEmpty && expected > 0),
              createdAt.timeIntervalSinceReferenceDate.isFinite, due?.timeIntervalSinceReferenceDate.isFinite != false,
              events.count <= 64, Set(events.map(\.id)).count == events.count else { throw Issue.invalid }
        try MonetaryInputPolicy.validate(expected, currency: price.currency)
    }

    /// Both supported currencies have two minor units. The new-write ceiling
    /// keeps each input below 10^17 cents. Up to 64 events fit in Int64.
    private static func cents(_ value: Decimal, _ currency: CurrencyCode) throws -> Int64 {
        try MonetaryInputPolicy.validate(value, currency: currency)
        let scaled = try CheckedDecimal.multiplying(value, 100)
        let units = NSDecimalNumber(decimal: scaled).int64Value
        guard Decimal(units) == scaled else { throw Issue.invalid }
        return units
    }

    public func overview() throws -> Overview {
        try validate()
        let original = try Self.cents(price.amount, price.currency)
        let paid = try Self.cents(debit.amount, debit.currency)
        var split = Split(paid: paid, count: friends.count + 1)
        var returned: Int64 = 0
        var credited: Int64 = 0
        for event in events {
            guard event.date.timeIntervalSinceReferenceDate.isFinite else { throw Issue.invalid }
            switch event.action {
            case let .refund(amount, credit, person):
                let units = try Self.cents(amount, price.currency)
                let actual = try Self.cents(credit, debit.currency)
                guard units > 0, actual > 0, units <= original - returned,
                      debit.currency != price.currency || units == actual else { throw Issue.invalid }
                returned += units
                credited += actual
                try split.applyCredit(actual, to: person)
            case let .settlement(person, amount):
                try split.settle(person, units: Self.cents(amount, debit.currency))
            }
        }
        func money(_ units: Int64) throws -> Money {
            try Money(CheckedDecimal.dividing(Decimal(units), 100), currency: debit.currency)
        }
        // Only this comparison uses a rounded ratio. Settlement always uses posted cents.
        var reference = try CheckedDecimal.multiplying(Decimal(paid), Decimal(returned)) / Decimal(original)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &reference, 0, .plain)
        let originalRefund = try CheckedDecimal.dividing(Decimal(returned), 100)
        return try Overview(
            pending: Money(max(0, expected - originalRefund), currency: price.currency),
            originalRefunded: Money(originalRefund, currency: price.currency),
            credited: money(credited), difference: money(NSDecimalNumber(decimal: rounded).int64Value - credited),
            cashOutflow: money(paid - credited - split.received.reduce(0, +)),
            personalCost: money(split.share(0)),
            balances: split.received.indices.dropFirst().map { try money(split.share($0) - split.received[$0]) }
        )
    }

    private struct Split {
        var pool: Int64
        var directed: [Int64]
        var received: [Int64]

        init(paid: Int64, count: Int) {
            pool = paid
            directed = Array(repeating: 0, count: count)
            received = directed
        }

        /// Deterministic remainder order, starting with the payer.
        func share(_ person: Int) -> Int64 {
            let count = Int64(received.count)
            let extra = Int64(person) < abs(pool % count) ? pool.signum() : 0
            return pool / count + extra - directed[person]
        }

        mutating func applyCredit(_ units: Int64, to person: Int?) throws {
            if let person {
                guard directed.count > 1, directed.indices.contains(person),
                      units <= share(person) else { throw Issue.invalid }
                directed[person] += units
            } else {
                pool -= units
                guard !directed.indices.contains(where: { directed[$0] > 0 && share($0) < 0 }) else {
                    throw Issue.invalid
                }
            }
        }

        mutating func settle(_ person: Int, units: Int64) throws {
            guard person > 0, received.indices.contains(person), units != 0 else { throw Issue.invalid }
            let due = share(person) - received[person]
            guard units.signum() == due.signum(), abs(units) <= abs(due) else { throw Issue.invalid }
            received[person] += units
        }
    }
}

/// A bounded part of the encrypted profile, included in the existing backup and erase paths.
public struct PaymentFollowUps: Equatable, Sendable, Codable {
    public private(set) var items: [PaymentFollowUp] = []
    public init() {}
    private enum CodingKeys: String, CodingKey { case items }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decode([PaymentFollowUp].self, forKey: .items)
        for item in decoded.reversed() { try replace(nil, with: item) }
    }

    public mutating func replace(_ prior: PaymentFollowUp?, with next: PaymentFollowUp?) throws {
        if let next { _ = try next.overview() }
        if let prior {
            guard let index = items.firstIndex(of: prior) else { throw PaymentFollowUp.Issue.changed }
            if let next {
                guard next.id == prior.id, next.sourceEntryID == prior.sourceEntryID else {
                    throw PaymentFollowUp.Issue.changed
                }
                items[index] = next
            } else {
                items.remove(at: index)
            }
        } else if let next {
            guard items.count < 64 else { throw PaymentFollowUp.Issue.capacity }
            guard !items.contains(where: { $0.id == next.id ||
                (next.sourceEntryID != nil && next.sourceEntryID == $0.sourceEntryID)
            }) else { throw PaymentFollowUp.Issue.changed }
            items.insert(next, at: 0)
        }
    }
}

extension PaymentFollowUps {
    /// Preserve both directions. A debt to one person cannot cancel another
    /// person's obligation. Never net the two currencies against each other.
    public func totals() throws -> (incoming: [Money], outgoing: [Money]) {
        var incoming: [CurrencyCode: Money] = [:]
        var outgoing: [CurrencyCode: Money] = [:]
        for item in items {
            let state = try item.overview()
            for amount in [state.pending] + state.balances where !amount.isZero {
                let code = amount.currency
                if amount.amount > 0 {
                    incoming[code] = try (incoming[code] ?? .zero(currency: code)).adding(amount)
                } else {
                    outgoing[code] = try (outgoing[code] ?? .zero(currency: code)).subtracting(amount)
                }
            }
        }
        return (incoming.values.sorted { $0.currency < $1.currency },
                outgoing.values.sorted { $0.currency < $1.currency })
    }
}
