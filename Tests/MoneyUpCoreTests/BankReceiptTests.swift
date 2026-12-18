import Foundation
import MoneyUpCore
import XCTest

final class BankReceiptTests: XCTestCase {
    private let merchant = [
        "DuitNow QR", "Payment successful", "Merchant name: Kopi Corner",
        "Amount paid", "RM 18.50", "Transaction date: 14/12/2026",
        "Reference: 1234567890", "Available balance", "RM 4,009.90", "Fee RM 0.50"
    ]

    func testMerchantUsesOnlyLabelledFieldsAndOmitsBankMetadata() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T10:00:00Z"))
        let parsed = ReceiptTextParser.analyze(fromLines: merchant, now: now)
        XCTAssertEqual(parsed.bankReview, .merchantPayment)
        XCTAssertFalse(parsed.requiresExplicitReview)
        XCTAssertEqual(parsed.draft.payee, "Kopi Corner")
        XCTAssertEqual(parsed.draft.amount, 18.50)
        XCTAssertNotNil(parsed.draft.occurredAt)
        XCTAssertEqual(parsed.amountCandidates, [18.50])
        XCTAssertEqual(parsed.merchantCandidates, ["Kopi Corner"])
        XCTAssertNil(parsed.recognizedText)
        XCTAssertNil(parsed.noteCandidate)
        XCTAssertTrue(try parsed.currencyEvidence.permitsAutomaticFill(in: CurrencyCode("MYR")))
        XCTAssertFalse(try parsed.currencyEvidence.permitsExplicitUse(in: CurrencyCode("SGD")))
    }

    func testMalayChineseAndEnglishRowFormats() {
        for lines in [
            ["DuitNow QR", "Pembayaran berjaya", "Nama peniaga", "Kedai Kopi", "Jumlah bayaran: RM1,200.08"],
            ["DuitNow QR", "付款成功", "商家：山茶坊", "支付金额：MYR 1200.08", "可用余额 RM 8900.00"],
            ["DUIT NOW QR", "Transaction Status: Successful", "Merchant: Kedai Kopi", "Amount RM 1,200.08"]
        ] {
            let result = ReceiptTextParser.analyze(fromLines: lines, locale: Locale(identifier: "fr_FR"))
            XCTAssertEqual(result.bankReview, .merchantPayment)
            XCTAssertEqual(result.draft.amount, Decimal(string: "1200.08"))
            XCTAssertNotNil(result.draft.payee)
        }
    }

    func testTransferAndPersonalQRExposeAChoiceWithoutExpenseDraft() {
        for header in ["Transfer successful", "DuitNow Transfer", "DuitNow QR", "Bank transfer", "转账成功"] {
            let lines = [header, "Status: Successful", "Recipient: Example", "Amount: MYR 49.00", "Balance: RM 330.00"]
            let result = ReceiptTextParser.analyze(fromLines: lines)
            XCTAssertEqual(result.bankReview, .checkTransfer)
            XCTAssertTrue(result.requiresExplicitReview)
            XCTAssertTrue(result.draft.isEmpty)
            XCTAssertTrue(ReceiptTextParser.draft(fromLines: lines).isEmpty)
            XCTAssertEqual(result.amountCandidates, [49])
            XCTAssertTrue(result.merchantCandidates.isEmpty)
            XCTAssertNil(result.recognizedText)
        }
    }

    func testNegativeOrIncomingStatusOverridesAnApparentSuccess() {
        for status in ["Pending", "Failed", "Refunded", "Transaction reversed", "Scheduled", "Payment received",
                       "Tidak berjaya", "Dalam proses", "Ditolak", "已退款", "处理中", "交易失败", "转入"] {
            let result = ReceiptTextParser.analyze(fromLines: merchant + [status])
            XCTAssertEqual(result.bankReview, .unconfirmed, status)
            XCTAssertTrue(result.draft.isEmpty)
            XCTAssertTrue(result.amountCandidates.isEmpty)
            XCTAssertTrue(result.merchantCandidates.isEmpty)
        }
    }

    func testMissingStatusPartialOrWeakRecognitionCannotPrefill() {
        let partial = ReceiptTextParser.analyze(fromLines: merchant, requiresExplicitReview: true)
        var scores = Array(repeating: Float(1), count: merchant.count)
        scores[1] = 0.3
        let weak = ReceiptTextParser.analyze(fromLines: merchant, ocrConfidence: 0.9, ocrLineConfidences: scores)
        let unknown = ReceiptTextParser.analyze(fromLines: merchant.filter { !$0.contains("successful") })
        for result in [partial, weak, unknown] {
            XCTAssertEqual(result.bankReview, .unconfirmed)
            XCTAssertTrue(result.draft.isEmpty)
            XCTAssertTrue(result.amountCandidates.isEmpty)
        }
    }

    func testNoFallbackToBalanceFeesIdentifiersOrAnAmbiguousAmount() {
        for rows in [
            ["Balance", "RM 427.25"], ["Available balance: RM 4,801.25", "Fee: RM 0.20"],
            ["Amount RM 20.00", "Total amount RM 20.50"], ["Reference: 9876123456"],
            ["Amount: RM 18.555"], ["Amount -RM 150.00"], ["Amount RM 0.00"], ["Amount RM 1O.00"],
            ["Amount RM 1.00", "Original amount USD 0.24"], ["Amount SGD 24.00"], ["Amount: RM 19.00 $"]
        ] {
            let result = ReceiptTextParser.analyze(fromLines: ["DuitNow QR", "Successful", "Merchant: Cafe"] + rows)
            XCTAssertEqual(result.bankReview, .unclearAmount)
            XCTAssertTrue(result.amountCandidates.isEmpty)
            XCTAssertTrue(result.draft.isEmpty)
        }
    }

    func testUnsafeOrMultipleMerchantNamesRequireManualSelection() {
        for extra in [["Merchant: Store 123456"], ["Merchant: A@B"], ["Merchant: Store", "Merchant: Cafe"],
                      ["Merchant: Transfer to own account"], ["Merchant: OTP 1234"], ["Merchant name: 12345678"]] {
            let result = ReceiptTextParser.analyze(fromLines: ["DuitNow QR", "Successful", "Amount RM 12.00"] + extra)
            XCTAssertEqual(result.bankReview, .checkTransfer)
            XCTAssertTrue(result.draft.isEmpty)
            XCTAssertTrue(result.merchantCandidates.isEmpty)
        }
    }

    func testOrdinaryShopReceiptWithPaymentMethodFooterRemainsItemized() {
        let result = ReceiptTextParser.analyze(
            fromLines: ["Garden Cafe", "Tax invoice", "Subtotal 12.00", "Grand total RM 14.00", "Paid via DuitNow QR"]
        )
        XCTAssertNil(result.bankReview)
        XCTAssertEqual(result.draft.amount, 14)
    }
}
