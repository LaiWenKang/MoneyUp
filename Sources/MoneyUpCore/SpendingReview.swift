import Foundation

/// Half-open reporting days, using the book's calendar even across DST.
public struct ReviewWindow: Equatable, Sendable {
    public let previous: DateInterval
    public let current: DateInterval
    public let upcoming: DateInterval

    public init?(now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: today),
              let start = calendar.date(byAdding: .day, value: -6, to: today),
              let prior = calendar.date(byAdding: .day, value: -7, to: start),
              let horizon = calendar.date(byAdding: .day, value: 7, to: today),
              prior < start, start < end, today < horizon else { return nil }
        previous = DateInterval(start: prior, end: start)
        current = DateInterval(start: start, end: end)
        upcoming = DateInterval(start: today, end: horizon)
    }
}

/// A refund reduces spending. A transfer is never treated as income.
public struct WeeklyMovement: Equatable, Sendable {
    public let spending: Money
    public let income: Money
    public let refunds: Money
    public let change: Money

    public static func compare(current: HistorySummary, previous: HistorySummary) throws -> [WeeklyMovement] {
        let currencies = [current, previous].reduce(into: Set<CurrencyCode>()) { codes, summary in
            codes.formUnion(summary.spendingByCurrency.keys)
            codes.formUnion(summary.refundsByCurrency.keys)
            codes.formUnion(summary.incomeByCurrency.keys)
        }
        return try currencies.sorted().map { currency in
            func net(_ summary: HistorySummary) throws -> Money {
                try Money(CheckedDecimal.subtracting(
                    summary.spendingByCurrency[currency] ?? 0,
                    summary.refundsByCurrency[currency] ?? 0
                ), currency: currency)
            }
            let spending = try net(current)
            return try WeeklyMovement(
                spending: spending,
                income: Money(current.incomeByCurrency[currency] ?? 0, currency: currency),
                refunds: Money(current.refundsByCurrency[currency] ?? 0, currency: currency),
                change: spending.subtracting(net(previous))
            )
        }
    }
}

public struct BillForecast: Equatable, Sendable {
    public enum Issue: Error, Equatable, Sendable {
        case invalidWindow, invalidReserve, overdue, missingOccurrence
    }

    public struct Due: Equatable, Sendable {
        public let scheduleID: UUID
        public let date: Date
        public let amount: Money
    }

    public let payments: [Due]
    public let totals: [CurrencyCode: Money]
    public let overdue: Set<UUID>

    /// Use the anchored recurrence implementation. Exclude payday itself and
    /// never roll an unresolved bill forward as if it had already been paid.
    public init(schedules: [ScheduledTransaction], from: Date, until: Date, calendar: Calendar) throws {
        guard let days = calendar.dateComponents([.day], from: from, to: until).day,
              (1...366).contains(days), from < until else { throw Issue.invalidWindow }
        var totals: [CurrencyCode: Money] = [:]
        var payments: [Due] = []
        var overdue = Set<UUID>()
        for item in schedules where item.isActive && item.kind == .expense {
            try Task.checkCancellation()
            guard item.nextOccurrence >= from else { overdue.insert(item.id); continue }
            guard item.nextOccurrence < until else { continue }
            // Weekly is the highest supported frequency. A year fits in 54.
            let dates = item.occurrences(through: until, calendar: calendar, maximumCount: 55)
            guard !dates.isEmpty, dates.count < 55 else { throw Issue.missingOccurrence }
            for date in dates where date >= from && date < until {
                let code = item.amount.currency
                totals[code] = try (totals[code] ?? .zero(currency: code)).adding(item.amount)
                payments.append(Due(scheduleID: item.id, date: date, amount: item.amount))
            }
        }
        self.payments = payments.sorted {
            $0.date == $1.date ? $0.scheduleID.uuidString < $1.scheduleID.uuidString : $0.date < $1.date
        }
        self.totals = totals
        self.overdue = overdue
    }
}

public struct PaydayEstimate: Equatable, Sendable {
    public let days: Int
    public let bills: Money
    public let remaining: Money
    public let daily: Money

    /// No anticipated income is credited. A deficit is shown separately from
    /// the non-negative, minor-unit-floored daily spending estimate.
    public init(
        now: Date, payday: Date, calendar: Calendar, funds: Money,
        reserve: Money, schedules: [ScheduledTransaction]
    ) throws {
        let start = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: payday)
        guard let days = calendar.dateComponents([.day], from: start, to: end).day,
              (1...366).contains(days) else { throw BillForecast.Issue.invalidWindow }
        guard reserve.amount >= 0 else { throw BillForecast.Issue.invalidReserve }
        let forecast = try BillForecast(
            schedules: schedules.filter { $0.amount.currency == funds.currency },
            from: start, until: end, calendar: calendar
        )
        guard forecast.overdue.isEmpty else { throw BillForecast.Issue.overdue }
        self.days = days
        bills = forecast.totals[funds.currency] ?? .zero(currency: funds.currency)
        remaining = try funds.subtracting(bills).subtracting(reserve)
        daily = try Money(
            CheckedDecimal.divideForCurrencyFloor(max(.zero, remaining.amount), Decimal(days), currency: funds.currency),
            currency: funds.currency
        )
    }
}
