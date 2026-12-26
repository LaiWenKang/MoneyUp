import Foundation
import MoneyUpCore
import XCTest

final class PaymentFollowUpTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let calendar = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "Asia/Singapore")

    private func money(_ cents: Int, _ code: String = "MYR") throws -> Money {
        try Money(Decimal(cents) / 100, currency: CurrencyCode(code))
    }

    private func meal(_ source: UUID? = nil) throws -> PaymentFollowUp {
        try PaymentFollowUp(kind: .shared, title: "Lunch", price: money(6000, "SGD"),
                            debit: money(20400), expected: 15, friends: ["A", "B"],
                            createdAt: now, sourceEntryID: source)
    }

    func testPendingAndPostedFXRefundAfterOneFriendHasPaid() throws {
        let first = try meal().recording(.settlement(person: 1, received: 68), at: now)
        let pending = try first.overview()
        XCTAssertEqual(pending.cashOutflow, try money(13600))
        XCTAssertEqual(pending.personalCost, try money(6800))
        XCTAssertEqual(pending.pending, try money(1500, "SGD"))
        let post = try first.recording(.refund(original: 15, credited: Decimal(498) / 10, beneficiary: nil), at: now)
        let result = try post.overview()
        XCTAssertEqual(result.cashOutflow, try money(8620))
        XCTAssertEqual(result.personalCost, try money(5140))
        XCTAssertEqual(result.balances, try [money(-1660), money(5140)])
        XCTAssertEqual(result.difference, try money(120))
        let paid = try post.recording(.settlement(person: 1, received: Decimal(-166) / 10), at: now)
            .recording(.settlement(person: 2, received: Decimal(514) / 10), at: now)
        XCTAssertTrue(try paid.overview().isSettled)
        XCTAssertEqual(try paid.overview().cashOutflow, result.personalCost)
        XCTAssertEqual(post.undoingLast(), first)
    }

    func testDirectedCreditAndInvalidOverPayments() throws {
        let first = try meal().recording(.settlement(person: 1, received: 68), at: now)
        let post = try first.recording(.refund(original: 15, credited: Decimal(498) / 10, beneficiary: 1), at: now)
        XCTAssertEqual(try post.overview().balances, try [money(-4980), money(6800)])
        XCTAssertEqual(try post.overview().personalCost, try money(6800))
        XCTAssertThrowsError(try post.recording(.settlement(person: 1, received: 5), at: now))
        XCTAssertThrowsError(try post.recording(.settlement(person: 2, received: 69), at: now))
        XCTAssertThrowsError(try post.recording(.refund(original: 46, credited: 51, beneficiary: nil), at: now))
        XCTAssertThrowsError(try post.recording(.refund(original: 1, credited: 50, beneficiary: 1), at: now))
    }

    func testOppositeDirectionMultipleCreditsAndFavourableRate() throws {
        let item = try PaymentFollowUp(kind: .refund, title: "Hotel", price: money(18000),
                                       debit: money(5400, "SGD"), expected: 180, createdAt: now)
        let first = try item.recording(.refund(original: 45, credited: Decimal(132) / 10, beneficiary: nil), at: now)
        XCTAssertEqual(try first.overview().pending, try money(13500))
        XCTAssertEqual(try first.overview().difference, try money(30, "SGD"))
        let final = try first.recording(.refund(original: 135, credited: 41, beneficiary: nil), at: now)
        XCTAssertEqual(try final.overview().difference, try money(-20, "SGD"))
        XCTAssertEqual(try final.overview().cashOutflow, try money(-20, "SGD"))
        XCTAssertTrue(try final.overview().isSettled)
    }

    func testEveryCentConservedAcrossPartySizesAndRefunds() throws {
        for count in 2...12 {
            for units in [1, 8, 13, 1823, 4999, 5000] {
                let value = try PaymentFollowUp(kind: .shared, title: "Meal", price: money(5000), debit: money(5000),
                    expected: 0, friends: (1..<count).map { String($0) }, createdAt: now)
                let amount = Decimal(units) / 100
                let result = try value.recording(.refund(original: amount, credited: amount, beneficiary: nil),
                                                 at: now).overview()
                XCTAssertEqual(result.personalCost.amount + result.balances.map(\.amount).reduce(0, +), 50 - amount)
            }
        }
    }

    func testStoreRoundTripDuplicateSourceAndConcurrentEdits() throws {
        let source = UUID()
        let initial = try meal(source)
        var profile = try UserProfile(baseCurrency: CurrencyCode("MYR"))
        let legacy = try JSONEncoder().encode(profile)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("paymentFollowUps"))
        XCTAssertEqual(try JSONDecoder().decode(UserProfile.self, from: legacy).paymentFollowUps.items, [])
        try profile.paymentFollowUps.replace(nil, with: initial)
        XCTAssertThrowsError(try profile.paymentFollowUps.replace(nil, with: meal(source)))
        let paid = try initial.recording(.settlement(person: 1, received: 12), at: now)
        try profile.paymentFollowUps.replace(initial, with: paid)
        XCTAssertThrowsError(try profile.paymentFollowUps.replace(initial, with: nil))
        let decoded = try JSONDecoder().decode(UserProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded.paymentFollowUps.items, [paid])
        try profile.paymentFollowUps.replace(paid, with: nil)
        XCTAssertTrue(profile.paymentFollowUps.items.isEmpty)
    }

    func testDepositAndReimbursementOnlyCountConfirmedMoney() throws {
        for kind in [PaymentFollowUp.Kind.deposit, .reimbursement] {
            let item = try PaymentFollowUp(kind: kind, title: "Claim", price: money(5000), debit: money(5000),
                                           expected: 40, createdAt: now)
            let partial = try item.recording(.refund(original: 15, credited: 15, beneficiary: nil), at: now)
            XCTAssertEqual(try partial.overview().pending, try money(2500))
            XCTAssertEqual(try partial.overview().cashOutflow, try money(3500))
            XCTAssertThrowsError(try item.recording(.refund(original: 10, credited: 12, beneficiary: nil), at: now))
            XCTAssertThrowsError(try item.recording(.refund(original: -1, credited: -1, beneficiary: nil), at: now))
            XCTAssertThrowsError(try item.recording(.settlement(person: 1, received: 15), at: now))
        }
    }

    func testInvalidNamesPrecisionAndArchiveRejected() throws {
        XCTAssertThrowsError(try PaymentFollowUp(kind: .shared, title: "X", price: money(10), debit: money(10),
            expected: 0, friends: ["A", " a "], createdAt: now))
        XCTAssertThrowsError(try meal().recording(.settlement(person: 1, received: Decimal(1) / 1000), at: now))
        var store = PaymentFollowUps()
        try store.replace(nil, with: meal())
        let original = String(decoding: try JSONEncoder().encode(store), as: UTF8.self)
        let invalid = original.replacingOccurrences(of: "Lunch", with: "")
        XCTAssertThrowsError(try JSONDecoder().decode(PaymentFollowUps.self, from: Data(invalid.utf8)))
    }

    func testPendingByCurrencyNeverOffsetsAnAmountOwed() throws {
        var list = PaymentFollowUps()
        let partial = try meal().recording(.settlement(person: 1, received: 68), at: now)
            .recording(.refund(original: 3, credited: 9, beneficiary: nil), at: now)
        try list.replace(nil, with: partial)
        let totals = try list.totals()
        XCTAssertEqual(totals.incoming, try [money(6500), money(1200, "SGD")])
        XCTAssertEqual(totals.outgoing, try [money(300)])
    }

    private func option(_ code: String, balance: Int, quoted: Int, reserve: Int = 0,
                        bill: Int = 0, day: Int = 1, accountType: FinancialAccountType = .bank) throws -> PaymentChoice.Option {
        let account = try LedgerAccount(name: "Wallet", kind: .asset, currency: CurrencyCode(code), accountType: accountType)
        let payday = try XCTUnwrap(calendar.date(byAdding: .day, value: 5, to: now))
        let date = try XCTUnwrap(calendar.date(byAdding: .day, value: day, to: now))
        let other = try ScheduledTransaction(kind: .expense, name: "Other", amount: money(90000, code),
            accountID: UUID(), categoryAccountID: UUID(), nextOccurrence: now, frequency: .weekly)
        var items = [other]
        if bill > 0 {
            items.append(try ScheduledTransaction(kind: .expense, name: "Rent", amount: money(bill, code),
                accountID: account.id, categoryAccountID: UUID(), nextOccurrence: date, frequency: .monthly))
        }
        return try PaymentChoice.Option(account: account, balance: money(balance, code), quote: money(quoted, code),
            reserve: money(reserve, code), schedules: items, today: now, payday: payday, calendar: calendar)
    }

    func testFundingUsesOnlySelectedAccountsAndUpcomingBills() throws {
        let my = try option("MYR", balance: 43000, quoted: 20400, bill: 30000)
        let sg = try option("SGD", balance: 18000, quoted: 6000, reserve: 10000)
        XCTAssertEqual(my.remaining, try money(-7400))
        XCTAssertEqual(sg.remaining, try money(2000, "SGD"))
        XCTAssertEqual(try PaymentChoice(my, sg).suggestion, .only(sg.balance.currency))
        let after = try option("MYR", balance: 20400, quoted: 20400, bill: 30000, day: 5)
        XCTAssertTrue(after.remaining.isZero)
        XCTAssertEqual(try PaymentChoice(after, sg).suggestion, .either)
        XCTAssertEqual(try PaymentChoice(my, option("SGD", balance: 4000, quoted: 5000)).suggestion, .neither)
    }

    func testNoFundingSuggestionForOverdueOrRestrictedAccount() throws {
        XCTAssertThrowsError(try option("MYR", balance: 100, quoted: 25, bill: 10, day: -1))
        XCTAssertThrowsError(try option("SGD", balance: 100, quoted: 25, accountType: .restrictedAllowance))
        XCTAssertThrowsError(try option("SGD", balance: 100, quoted: 0))
        XCTAssertThrowsError(try option("MYR", balance: 100, quoted: 25, reserve: -1))
    }
}
