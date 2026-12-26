import Foundation
import MoneyUpCore
import XCTest

final class BankDebitCheckTests: XCTestCase {
    private typealias Check = BankStatement.DebitCheck
    private let account = UUID()
    private let calendar = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "Asia/Kuala_Lumpur")

    private func statement(_ lines: String, currency: String = "MYR") throws -> BankStatement {
        try BankStatement(text: "Date,Description,Amount\n" + lines, isPDF: false,
                          currency: CurrencyCode(currency), calendar: calendar)
    }

    private func payment(_ name: String, row: BankStatement.Row, id: UUID? = nil,
                         currency: String = "MYR") throws -> JournalEntry {
        let money = try Money(row.amount, currency: CurrencyCode(currency))
        return try JournalEntry(kind: .expense, occurredAt: row.date, payee: name, postings: [
            Posting(accountID: id ?? account, money: money),
            Posting(accountID: UUID(), money: money.negated)
        ], originContext: .capture(for: row.date, calendar: calendar, timeZone: calendar.timeZone))
    }

    func testEqualAmountsAtDifferentShopsMatchIndependently() throws {
        let data = try statement("""
        2026-03-04,Kopi,-18.50
        2026-03-04,Tea,-18.50
        2026-03-04,Market,-18.50
        """)
        let unconfirmed = data.reconcile(with: [], accountID: account)
        XCTAssertEqual(unconfirmed.map(\.status), [.verifyPayee, .verifyPayee, .verifyPayee])
        let entries = try [payment("KOPI", row: data.rows[0]), payment("Tea", row: data.rows[1])]
        let rows = data.reconcile(with: entries, accountID: account)
        XCTAssertEqual(rows.map(\.status), [.likelyMatch, .likelyMatch, .verifyPayee])
        XCTAssertTrue(rows.compactMap(\.debitCheck).isEmpty)
    }

    func testSameDebitChecksOnlyTheSelectedAccountDayCurrencyAndDirection() throws {
        for code in ["MYR", "SGD"] {
            let data = try statement("""
            2026-03-04,Tea Garden,-18.50
            2026-03-04,Tea Garden,+18.50
            2026-03-04,Tea-Garden,-18.50
            2026-03-05,Tea Garden,-18.50
            2026-03-04,茶馆,-18.50
            """, currency: code)
            let entries = try [
                payment("TEA GARDEN", row: data.rows[0], currency: code),
                payment("Tea Garden", row: data.rows[0], id: UUID(), currency: code),
                payment("Tea Garden", row: data.rows[0], currency: code == "MYR" ? "SGD" : "MYR"),
                payment("Tea Garden", row: data.rows[3], currency: code),
                payment("茶馆", row: data.rows[4], currency: code)
            ]
            let rows = data.reconcile(with: entries, accountID: account)
            XCTAssertEqual(rows.map(\.status), [.possibleRepeat, .missing, .possibleRepeat, .likelyMatch, .likelyMatch])
            XCTAssertEqual(rows.map(\.id), data.rows.map(\.id))
            XCTAssertEqual(rows.compactMap(\.debitCheck).count, 1)
            let check = try XCTUnwrap(rows[0].debitCheck)
            XCTAssertEqual(check.statementCount, 2)
            XCTAssertEqual(check.ledgerCount, 1)
            XCTAssertEqual(check.unitAmount.currency.value, code)
            XCTAssertEqual(check.unitAmount.amount, 18.5)
            XCTAssertNil(check.assess(bank: .unverified, purchases: .once).netOutflow)
            XCTAssertEqual(check.assess(bank: .twoDebits, purchases: .once).netOutflow?.amount, 37)
        }
    }

    func testUserVerifiedChargeAndPurchaseMatrix() throws {
        let data = try statement("""
        2026-03-04,Kopi,-18.51
        2026-03-04,Kopi,-18.51
        """)
        let reviews = data.reconcile(with: [], accountID: account)
        let check = try XCTUnwrap(reviews.first?.debitCheck)
        let outcomes: [(Check.BankResult, Decimal?, [Check.Guidance])] = [
            (.unverified, nil, [.verifyBank, .verifyBank, .verifyBank]),
            (.oneDebit, Decimal(1851) / 100, [.verifyPurchases, .onePurchase, .checkOtherPayment]),
            (.twoDebits, Decimal(3702) / 100, [.verifyPurchases, .checkExtraDebit, .twoPurchases]),
            (.oneReversed, Decimal(1851) / 100, [.verifyPurchases, .reversal, .checkOtherPayment])
        ]
        for (bank, net, guidance) in outcomes {
            for (index, count) in [Check.Purchases.unsure, .once, .twice].enumerated() {
                let result = check.assess(bank: bank, purchases: count)
                XCTAssertEqual(result.netOutflow?.amount, net)
                XCTAssertEqual(result.guidance, guidance[index])
            }
        }
        XCTAssertEqual(data.reconcile(with: [], accountID: account).first?.debitCheck, check)
    }

    func testTwoBookPostingsDoNotProveTwoCharges() throws {
        let data = try statement("2026-03-04,PayNow Kopi,-4.10", currency: "SGD")
        let entries = try (1...2).map { _ in try payment("PayNow Kopi", row: data.rows[0], currency: "SGD") }
        let check = try XCTUnwrap(data.reconcile(with: entries, accountID: account).first?.debitCheck)
        XCTAssertEqual(check.statementCount, 1)
        XCTAssertEqual(check.ledgerCount, 2)
        XCTAssertEqual(check.assess(bank: .oneDebit, purchases: .once).guidance, .checkLedger)
        XCTAssertNil(check.assess(bank: .twoDebits, purchases: .twice).netOutflow)
        XCTAssertNil(check.assess(bank: .oneReversed, purchases: .once).netOutflow)
    }

    func testLargerGroupsCreditsAndAmbiguousNamesDoNotGuess() throws {
        let data = try statement("""
        2026-03-04,Kopi,-5.00
        2026-03-04,Kopi,-5.00
        2026-03-04,Kopi,-5.00
        2026-03-04,Kopi,+5.00
        2026-03-04,Kopi,+5.00
        2026-03-04,***,-5.00
        """)
        let rows = data.reconcile(with: [], accountID: account)
        XCTAssertEqual(rows.compactMap(\.debitCheck).count, 1)
        XCTAssertEqual(rows.last?.status, .verifyPayee)
        let check = try XCTUnwrap(rows.first?.debitCheck)
        XCTAssertFalse(check.supportsPairReview)
        XCTAssertEqual(check.statementCount, 3)
        XCTAssertNil(check.assess(bank: .twoDebits, purchases: .twice).netOutflow)
    }
}
