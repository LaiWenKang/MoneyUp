import Foundation
@testable import MoneyUp
import MoneyUpCore
import XCTest

extension SharedPaymentTests {
    private func review(_ lines: [String]) throws -> SharedPayment {
        try SharedPayment(recognition: ReceiptRecognitionResult(lines: lines), now: Date(),
                          calendar: FinancialPeriodBoundary.gregorianCalendar())
    }

    func testPaymentInstructionsAndIncomingTransfersOverrideSuccess() {
        let stops = [
            "Please confirm payment", "Slide to confirm", "Swipe to pay", "Authorisation required",
            "Request to pay", "Payment request", "Please approve this transaction",
            "Transfer is on the way", "Payment will be made on 30 Dec", "Waiting for approval",
            "Transaction status: Under review", "Not yet completed", "Payment not made",
            "Money added to your account", "Funds credited", "Credit advice",
            "Sila sahkan pembayaran", "Permintaan bayaran", "Pindahan masuk", "Dalam semakan",
            "请确认付款", "請確認付款", "待授权", "待授權", "等待批准", "转账申请", "轉帳申請",
            "已收钱", "已收錢", "收款通知", "转账中", "轉帳中",
            "Pen\u{200b}ding", "Trans\u{00ad}fer failed", "Ｐｅｎｄｉｎｇ"
        ]
        for (rail, code) in [("PayNow", "SGD"), ("DuitNow QR", "MYR")] {
            let base = [rail, "Payment successful", "Amount: \(code) 12.50", "Merchant: Example"]
            for stop in stops {
                XCTAssertThrowsError(try review(base + [stop]), rail + " " + stop)
            }
            XCTAssertThrowsError(try review(base + ["Please", "confirm payment"]))
        }
    }

    func testAmbiguousDebitsNeverOverrideThePaymentAmount() throws {
        for (rail, code) in [("PayNow", "SGD"), ("DuitNow QR", "MYR")] {
            let base = [rail, "Payment successful", "Merchant: Example", "Amount: \(code) 12.50"]
            for extra in ["\(code) 99.99", "99.99 \(code)", "Total debited: \(code) 99.99",
                          "Original amount \(code) 99.99", "Jumlah didebitkan: \(code) 99.99",
                          "实际扣款 \(code) 99.99", "實際扣款 \(code) 99.99"] {
                XCTAssertThrowsError(try review(base + [extra]), extra)
            }
            let supported = ["Available balance", code + " 544.76", "Fee: " + code + " 0.00"]
            XCTAssertEqual(try review(base + supported).money.amount, 12.50)
            XCTAssertEqual(try review(base + ["Receipt details", "No further action required"]).money.amount, 12.50)
        }
    }

    func testPaymentRereadRequiresExactlyMatchingStrongDigitsAndCurrency() {
        let original = "SGD 10.00"
        let lines = ["Successful", "Amount in", original, "PayNow Transfer"]
        let good: [Float] = [1, 1, 0.30, 1]
        XCTAssertEqual(PaymentAmountCheck.candidate(lines: lines, scores: good), 2)
        for scores: [Float] in [[0.25, 1, 1, 1], [1, 0.25, 0.30, 1], [1, 1, 1, 1], [1, 1], [1, 1, .nan, 1]] {
            XCTAssertNil(PaymentAmountCheck.candidate(lines: lines, scores: scores))
        }
        for label in ["Balance", "Available balance", "Fee", "Reference"] {
            XCTAssertNil(PaymentAmountCheck.candidate(lines: [label, original], scores: [1, 0.30]))
        }
        for value in ["10.00", "SGD 1O.00", "SGD 10", "SGD 10.00 20.00", "SGD 1,20.00"] {
            XCTAssertNil(PaymentAmountCheck.candidate(lines: ["Amount in", value], scores: [1, 0.30]))
        }
        XCTAssertEqual(PaymentAmountCheck.corroboratedScore(
            original: original, fragments: [("SGD", 1.0), ("10.00", 0.75)]
        ), 0.75)
        for candidate: [(String, Float)] in [
            [("SGD 10.00", 0.3)], [("SGD 10.01", 1)], [("MYR 10.00", 1)], [("10.00", 1)],
            [("SGD", 0.3), ("10.00", 1)], [("SGD", 1), ("10.00", 0.3)], [("SGD 10.00", .nan)]
        ] {
            XCTAssertNil(PaymentAmountCheck.corroboratedScore(original: original, fragments: candidate))
        }
    }

    func testAmountRecheckOnlyCompactsAnEmptyColumnGap() {
        let width = 240, height = 24, stride = 4 * width + 16
        var pixels = [UInt8](repeating: 120, count: stride * height)
        func gap(_ buffer: [UInt8]) -> Range<Int>? {
            buffer.withUnsafeBufferPointer {
                PaymentAmountCheck.blankGap(in: $0, width: width, height: height, stride: stride)
            }
        }
        XCTAssertNil(gap([]))
        XCTAssertNil(gap(pixels))
        pixels[4 * 38] = 255
        pixels[4 * 200 + 8 * stride] = 255
        XCTAssertEqual(gap(pixels), 45..<194)
        // A dot or dash in the middle must not disappear into the gap.
        pixels[4 * 120 + 13 * stride] = 10
        XCTAssertNil(gap(pixels))
        pixels[4 * 120 + 13 * stride] = 120
        pixels[4 * 80 + 11 * stride] = 0
        XCTAssertEqual(gap(pixels), 87..<194)
    }

    func testSeparateCurrencyNeedsTwoMatchingReadsAndUnchangedDigits() {
        let valid: [(String, Float)] = [("SGD", 1), ("10.00", 1)]
        let lines = ["Successful", "Amount in", "10.00"]
        XCTAssertEqual(PaymentAmountCheck.separateColumn(lines: lines, scores: [1, 1, 1]), 2)
        XCTAssertNil(PaymentAmountCheck.separateColumn(lines: lines, scores: [0.3, 1, 1]))
        for amount in ["SCD 10.00", "$10.00", "USD 10.00", "10.00 100.00", "10.0O", "-10.00", "SGD"] {
            XCTAssertNil(PaymentAmountCheck.separateColumn(lines: ["Amount in", amount], scores: [1, 1]))
        }
        let confirmed = PaymentAmountCheck.confirmedColumn(digits: "10.00", accurate: valid, fast: [("SGD 10.00", 0.75)])
        XCTAssertEqual(confirmed?.line, "SGD 10.00")
        XCTAssertEqual(confirmed?.score, 0.75)
        for bad: [(String, Float)] in [
            [], [("10.00", 1)], [("SGD 10.01", 1)], [("MYR 10.00", 1)], [("SGD", 0.3), ("10.00", 1)]
        ] {
            XCTAssertNil(PaymentAmountCheck.confirmedColumn(digits: "10.00", accurate: valid, fast: bad))
        }
        XCTAssertNil(PaymentAmountCheck.confirmedColumn(digits: "90.00", accurate: valid, fast: valid))
    }
}
