import Foundation
import MoneyUpCore
import XCTest

final class SpendingReviewTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func day(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
    }

    private func money(_ amount: Decimal, _ code: String = "MYR") throws -> Money {
        try Money(amount, currency: CurrencyCode(code))
    }

    private func schedule(
        _ date: Date, _ amount: Decimal, _ frequency: RecurrenceFrequency = .monthly,
        kind: JournalEntryKind = .expense, currency: String = "MYR"
    ) throws -> ScheduledTransaction {
        try ScheduledTransaction(
            kind: kind, name: "Example", amount: money(amount, currency),
            accountID: UUID(), categoryAccountID: UUID(), nextOccurrence: date, frequency: frequency,
            recurrenceTimeZoneIdentifier: calendar.timeZone.identifier
        )
    }

    func testWeeksAreAdjacentReportingDaysThroughDaylightSaving() throws {
        let window = try XCTUnwrap(ReviewWindow(now: day(3, 9), calendar: calendar))
        XCTAssertEqual(window.previous.start, day(2, 24))
        XCTAssertEqual(window.previous.end, window.current.start)
        XCTAssertEqual(window.current.start, day(3, 3))
        XCTAssertEqual(window.current.end, day(3, 10))
        XCTAssertEqual(window.current.duration, 167 * 3600)
        XCTAssertEqual(window.upcoming, DateInterval(start: day(3, 9), end: day(3, 16)))
    }

    func testReportSeparatesCurrenciesRefundsAndTransfersIncludingPriorOnlyCurrencies() throws {
        let myr = try CurrencyCode("MYR")
        let sgd = try CurrencyCode("SGD")
        let current = HistorySummary(
            transactionCount: 4, amountsByCurrency: [try CurrencyCode("USD"): 75],
            spendingByCurrency: [myr: 35], incomeByCurrency: [myr: 500], refundsByCurrency: [myr: 50]
        )
        let previous = HistorySummary(
            transactionCount: 3, amountsByCurrency: [:], spendingByCurrency: [myr: 23, sgd: 60],
            refundsByCurrency: [myr: 3]
        )
        let rows = try WeeklyMovement.compare(current: current, previous: previous)
        XCTAssertEqual(rows.map(\.spending), try [money(-15), money(0, "SGD")])
        XCTAssertEqual(rows.map(\.change), try [money(-35), money(-60, "SGD")])
        XCTAssertEqual(rows.first?.income.amount, 500)
        XCTAssertEqual(rows.first?.refunds.amount, 50)
    }

    func testForecastPreservesMonthEndAndSkipsInactiveItems() throws {
        let bill = try schedule(day(1, 31), 22)
        var paused = try schedule(day(1, 1), 99)
        var ended = try schedule(day(2, 1), 99)
        try paused.pause()
        try ended.end(at: day(1, 1))
        let forecast = try BillForecast(
            schedules: [paused, ended, bill], from: day(1, 31), until: day(4, 1), calendar: calendar
        )
        XCTAssertTrue(forecast.overdue.isEmpty)
        XCTAssertEqual(forecast.payments.map(\.date), [day(1, 31), day(2, 28), day(3, 31)])
        XCTAssertEqual(forecast.totals[bill.amount.currency]?.amount, 66)
    }

    func testPaydayReservesEveryBillBeforePaydayAndNeverCreditsFutureIncome() throws {
        let items = try [
            schedule(day(3, 1), 100, .weekly), schedule(day(3, 12), 180),
            schedule(day(3, 13), 700), schedule(day(3, 2), 2000, kind: .income),
            schedule(day(3, 1), 90, currency: "SGD")
        ]
        let plan = try PaydayEstimate(
            now: day(3, 1), payday: day(3, 13), calendar: calendar,
            funds: money(1280), reserve: money(300), schedules: items
        )
        XCTAssertEqual(plan.days, 12)
        XCTAssertEqual(plan.bills, try money(380))
        XCTAssertEqual(plan.remaining, try money(600))
        XCTAssertEqual(plan.daily, try money(50))
    }

    func testDailyRoundsDownAndPreservesShortfall() throws {
        func plan(_ balance: Decimal, _ code: String) throws -> PaydayEstimate {
            try PaydayEstimate(
                now: day(3, 1), payday: day(3, 4), calendar: calendar,
                funds: money(balance, code), reserve: money(1, code), schedules: []
            )
        }
        XCTAssertEqual(try plan(12, "MYR").daily, try money(3.66))
        XCTAssertEqual(try plan(12, "JPY").daily, try money(3, "JPY"))
        XCTAssertEqual(try plan(-3, "MYR").daily.amount, 0)
        XCTAssertEqual(try plan(-3, "MYR").remaining.amount, -4)
    }

    func testUnresolvedBillsBlockPaydayProjectionInTheirCurrency() throws {
        let old = try schedule(day(2, 28), 7, .weekly)
        let forecast = try BillForecast(schedules: [old], from: day(3, 1), until: day(3, 9), calendar: calendar)
        XCTAssertEqual(forecast.overdue, [old.id])
        XCTAssertThrowsError(try PaydayEstimate(
            now: day(3, 1), payday: day(3, 9), calendar: calendar,
            funds: money(75), reserve: money(0), schedules: [old]
        )) { XCTAssertEqual($0 as? BillForecast.Issue, .overdue) }
    }

    func testInvalidPaydayAndReserveAreRejected() throws {
        func plan(_ end: Date, _ reserve: Money) throws -> PaydayEstimate {
            try PaydayEstimate(
                now: day(1, 1), payday: end, calendar: calendar, funds: money(1), reserve: reserve, schedules: []
            )
        }
        XCTAssertThrowsError(try plan(day(1, 1), money(0)))
        XCTAssertThrowsError(try plan(day(1, 2), money(-1)))
        XCTAssertThrowsError(try plan(day(1, 2), money(1, "USD")))
        XCTAssertThrowsError(try plan(day(1, 368), money(0)))
    }
}
