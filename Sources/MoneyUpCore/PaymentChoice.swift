import Foundation

/// A quote for each account, in that account's own currency. No future income,
/// unconfirmed refund or money owed by a friend is available for spending.
public struct PaymentChoice: Equatable, Sendable {
    public enum Issue: Error { case invalid, unresolvedBills }
    public struct Option: Equatable, Sendable {
        public let balance: Money
        public let quote: Money
        public let bills: Money
        public let reserve: Money
        public let remaining: Money
        public var coversCommitments: Bool { remaining.amount >= 0 }

        public init(account: LedgerAccount, balance: Money, quote: Money, reserve: Money,
                    schedules: [ScheduledTransaction], today: Date, payday: Date, calendar: Calendar) throws {
            guard account.kind == .asset, (account.accountType?.isUnrestrictedLiquidity ?? true), !account.isHiddenFromEntry,
                  !account.isArchived, account.systemRole == nil, account.currency == balance.currency,
                  quote.amount > 0, reserve.amount >= 0, quote.currency == balance.currency,
                  reserve.currency == balance.currency, ["SGD", "MYR"].contains(balance.currency.value) else {
                throw Issue.invalid
            }
            try MonetaryInputPolicy.validate(quote.amount, currency: balance.currency)
            try MonetaryInputPolicy.validate(reserve.amount, currency: balance.currency)
            let relevant = schedules.filter { $0.accountID == account.id && $0.isActive && $0.kind == .expense }
            guard relevant.allSatisfy({ $0.amount.currency == balance.currency && $0.amount.amount > 0 }) else {
                throw Issue.invalid
            }
            let forecast = try BillForecast(schedules: relevant, from: calendar.startOfDay(for: today),
                                            until: calendar.startOfDay(for: payday), calendar: calendar)
            guard forecast.overdue.isEmpty else { throw Issue.unresolvedBills }
            self.bills = forecast.totals[balance.currency] ?? .zero(currency: balance.currency)
            self.quote = quote
            self.reserve = reserve
            self.balance = balance
            self.remaining = try balance.subtracting(bills).subtracting(reserve).subtracting(quote)
        }
    }

    public enum Suggestion: Equatable, Sendable {
        case either, neither, only(CurrencyCode)
    }

    public let suggestion: Suggestion
    public init(_ first: Option, _ second: Option) throws {
        guard first.balance.currency != second.balance.currency else { throw Issue.invalid }
        switch (first.coversCommitments, second.coversCommitments) {
        case (true, true): suggestion = .either
        case (false, false): suggestion = .neither
        case (true, false): suggestion = .only(first.balance.currency)
        case (false, true): suggestion = .only(second.balance.currency)
        }
    }
}
