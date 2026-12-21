import Foundation
import MoneyUpCore
import XCTest

final class BankStatementTests: XCTestCase {
    private let calendar = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "Asia/Singapore")

    private func read(_ text: String, _ code: String = "SGD", pdf: Bool = false) throws -> BankStatement {
        try BankStatement(text: text, isPDF: pdf, currency: CurrencyCode(code), calendar: calendar)
    }

    func testSingaporeMerchantAndPersonalPaymentsStaySeparate() throws {
        for rail in ["PayNow", "SGQR", "PayNow QR"] {
            let result = ReceiptTextParser.analyze(fromLines: [
                rail, "Status: Successful", "Merchant: Tea Garden", "Amount: S$12.50", "Balance SGD 1000.00"
            ])
            XCTAssertEqual(result.bankReview, .merchantPayment)
            XCTAssertEqual(result.draft.amount, 12.5)
            XCTAssertFalse(try result.currencyEvidence.permitsExplicitUse(in: CurrencyCode("MYR")))
        }
        for rail in ["FAST transfer", "PayNow transfer", "PayNow"] {
            let result = ReceiptTextParser.analyze(fromLines: [rail, "Completed", "Amount SGD 92.50"])
            XCTAssertEqual(result.bankReview, .checkTransfer)
            XCTAssertEqual(result.amountCandidates, [92.5])
            XCTAssertTrue(result.draft.isEmpty)
        }
    }

    func testAmbiguousAndCrossBorderReceiptsAreNeverPrefilled() {
        for row in ["Amount RM 12.00", "Amount $12.00", "Amount SGD 12.00 pending", "Amount SGD 1.234",
                    "Amount SGD 12.00 MYR 42.00", "Amount SGD 12.00 DuitNow"] {
            let result = ReceiptTextParser.analyze(fromLines: ["PayNow", "Successful", "Merchant: Central", row])
            XCTAssertTrue(result.draft.isEmpty)
            XCTAssertTrue(result.amountCandidates.isEmpty)
        }
    }

    func testSplitColumnsWithQuotedDetailsAndNoBalanceGuess() throws {
        let preview = try read("""
        Transaction Date,Transaction Description,Withdrawal (SGD),Deposit (SGD),Balance
        03/04/2026,"Tea, Garden",4.05,,200.10
        04/04/2026,Salary,0,"1,000.00",1200.10
        04/04/2026,Opening,,,300.00
        04/04/2026,Conflicting,20,10,1200
        """)
        XCTAssertEqual(preview.rows.map(\.amount), [-4.05, 1000])
        XCTAssertEqual(preview.rows.first?.dayKey, 20260403)
        let travel = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "America/Los_Angeles")
        let localDate = try XCTUnwrap(preview.rows.first?.captureDate(in: travel))
        XCTAssertEqual(FinancialPeriodBoundary.dayKey(for: localDate, calendar: travel), 20260403)
        XCTAssertEqual(preview.skipped, 2)
    }

    func testMalayAndChineseAndExplicitSigns() throws {
        let values = try read("Tarikh;Butiran;Amaun;Mata Wang\n02 Feb 2026;LRT;RM 9.00DR;MYR\n2026-02-03;ABC;(20.00);MYR", "MYR")
        XCTAssertEqual(values.rows.map(\.amount), [-9, -20])
        let chinese = try read("日期\t摘要\t金额\t收支\n2026-02-01\t工资\t100.20\t收入\n2026-02-03\t午餐\t9\t支出")
        XCTAssertEqual(chinese.rows.map(\.amount), [100.20, -9])
    }

    func testForeignOrAmbiguousColumnsRejected() {
        for text in ["Date,Details,Amount,Currency\n01/12/2026,A,12,MYR",
                     "Date,Details,Amount\n01/12/2026,A,RM 12",
                     "Date,Details,Amount (RM)\n01/12/2026,A,12",
                     "Date,Details,Balance\n01/12/2026,X,3100",
                     "Date,Details,Debit,Credit,Amount\n01/12/2026,A,1,,2"] {
            XCTAssertThrowsError(try read(text))
        }
    }

    func testCustomBankColumnsPreserveCurrencyAndAvoidBalance() throws {
        let table = try BankStatement.CSV("When,Counterparty,Value,Type,CCY,Balance\n05/10/2026,Lunch,5.70,D,MYR,2876.01")
        var mapping: [BankStatement.Field: Int] = [.date: 0, .description: 1, .amount: 2, .direction: 3, .currency: 4]
        func apply(_ code: String = "MYR") throws -> BankStatement {
            try table.statement(mapping: mapping, currency: CurrencyCode(code), calendar: calendar)
        }
        XCTAssertEqual(try apply().rows.first?.amount, -5.70)
        XCTAssertThrowsError(try apply("SGD"))
        mapping[.currency] = nil
        XCTAssertThrowsError(try apply())
        mapping[.currency] = 4
        mapping[.amount] = 5
        XCTAssertThrowsError(try apply())
        mapping[.amount] = 1
        XCTAssertThrowsError(try apply())
    }

    func testInvalidCalendarDaysPrecisionSignAndLongSpansRejected() throws {
        let header = "Date,Details,Amount\n"
        let values = try read(header + "29/02/2026,ABC,2\n01/01/2026,XYZ,-2CR\n03/01/2026,A,1.001\n04/01/2026,B,-4")
        XCTAssertEqual(values.skipped, 3)
        XCTAssertThrowsError(try read(header + "01/01/2024,A,1\n02/01/2026,B,2"))
        XCTAssertThrowsError(try read(header + String(repeating: "01/01/2026,B,1\n", count: 5001)))
    }

    func testPDFRejectsBalanceAndAmbiguousOrIncompleteLines() throws {
        let preview = try read("""
        12/09/2026 QR Lunch SGD 12.20 DR
        13 Sep 2026 Payroll +2000.00
        14/09/2026 Opening Balance 2000.00 CR
        14/09/2026 Two amounts 2.00 1000.00 CR
        15/09/2026 No direction 200.20
        """, pdf: true)
        XCTAssertEqual(preview.rows.map(\.amount), [-12.20, 2000])
        XCTAssertEqual(preview.skipped, 3)
    }

    func testReconcileAccountDayDirectionMerchantAndDuplicates() throws {
        let data = try read("""
        Date,Description,Amount
        2026-03-04,ABC,-5
        2026-03-04,ABC,-4
        2026-03-04,ABC,+5
        2026-03-04,CDE,-6
        2026-03-04,CDE,-6
        2026-03-04,XXX,-7
        """)
        let id = UUID()
        func entry(_ amount: Decimal, _ payee: String) throws -> JournalEntry {
            try JournalEntry(kind: .expense, occurredAt: data.rows[0].date, payee: payee, postings: [
                Posting(accountID: id, money: Money(amount, currency: data.currency)),
                Posting(accountID: UUID(), money: Money(-amount, currency: data.currency))
            ])
        }
        let entries = try [entry(-5, "A.B.C."), entry(-7, "Other")]
        let statuses = data.reconcile(with: entries, accountID: id).map(\.status)
        XCTAssertEqual(statuses, [.likelyMatch, .differentAmount(-5), .missing, .possibleRepeat, .possibleRepeat, .verifyPayee])
        XCTAssertEqual(data.reconcile(with: entries, accountID: UUID()).first?.status, .missing)
        XCTAssertEqual(data.reconcile(with: entries + entries, accountID: id).first?.status, .possibleRepeat)
    }
}
