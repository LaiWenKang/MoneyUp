import Foundation
import MoneyUpCore
import XCTest

final class MonthlyReviewTests: XCTestCase {
    func testMonthBoundariesUseProfileZoneAndCapFebruary() throws {
        let calendar = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "Asia/Kuala_Lumpur")
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-03-30T17:00:00Z"))
        let window = try XCTUnwrap(MonthToDate(now: now, calendar: calendar))
        XCTAssertEqual(window.previous.end, window.current.start)
        XCTAssertEqual(FinancialPeriodBoundary.dayKey(for: window.previous.start, calendar: calendar), 20240201)
        XCTAssertEqual(FinancialPeriodBoundary.dayKey(for: window.current.end, calendar: calendar), 20240401)
    }

    func testNetCategoryGrowthAndRepeatedPurchasesStayCurrencyScoped() throws {
        let category = LedgerAccount(name: "Meals", kind: .expense)
        let bank = LedgerAccount(name: "Bank", kind: .asset)
        func expense(_ amount: Decimal, _ code: String = "MYR") throws -> JournalEntry {
            let currency = try CurrencyCode(code)
            return try JournalEntry(kind: .expense, payee: "Kopi", postings: [
                Posting(accountID: category.id, money: Money(amount, currency: currency)),
                Posting(accountID: bank.id, money: Money(-amount, currency: currency))
            ])
        }
        let review = try MonthlyReview(
            current: [expense(8), expense(8), expense(-1), expense(8, "SGD")],
            previous: [expense(12)], accounts: [category, bank]
        )
        XCTAssertEqual(review.totals.map(\.spending.amount), [15, 8])
        XCTAssertEqual(review.possibleRepeats, 1)
        XCTAssertEqual(review.possibleRepeats(in: nil), 1)
        XCTAssertEqual(try review.possibleRepeats(in: CurrencyCode("MYR")), 1)
        XCTAssertEqual(try review.possibleRepeats(in: CurrencyCode("SGD")), 0)
        XCTAssertEqual(review.categories.map(\.elevated), [true, false])
        XCTAssertEqual(review.categories.map(\.change.amount), [3, 8])
    }
}
