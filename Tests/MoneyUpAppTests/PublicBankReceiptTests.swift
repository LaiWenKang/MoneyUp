import Foundation
@testable import MoneyUp
import MoneyUpCore
import XCTest

// Source pages and screenshot positions are listed in docs/RECEIPT_SAMPLES.md.
// These are short layout transcriptions. Real names, numbers and references
// are unnecessary for classification and must stay out of the fixtures.
extension SharedPaymentTests {
    struct Example {
        let key: String
        let source: String
        let code: String
        let amount: Decimal
        let lines: [String]
    }

    var completions: [Example] {
        [
            Example(key: "simulator", source: "PayNow simulator", code: "SGD", amount: 50, lines: [
                "PayNow", "TRANSFERRED", "Amount in", "SGD 50.00", "From:", "Savings Account",
                "To:", "Example", "Comment:", "Share Transfer Details"
            ]),
            Example(key: "dbs", source: "DBS digibank", code: "SGD", amount: 10, lines: [
                "Successful", "on 29 Jun 2023 21:00", "Amount in", "SGD 10.00", "From",
                "DBS Multiplier Account", "To", "Example", "Your Comments", "PayNow Transfer",
                "Reference No.", "SHARE TRANSFER DETAILS", "MAKE ANOTHER TRANSFER"
            ]),
            Example(key: "ocbc", source: "OCBC", code: "SGD", amount: 50, lines: [
                "You have sent money to", "Example", "Inform recipient", "PayNow name:", "Example",
                "Amount (SGD)", "50.00", "From", "360 Account", "Purpose of transfer", "Other",
                "Date of transfer: 17 May 2022, 08:25 AM", "Make another transfer"
            ]),
            Example(key: "uob", source: "UOB TMRW", code: "SGD", amount: 20, lines: [
                "Log out", "Successful", "20.00 SGD", "To", "Example", "From", "UniPlus Account",
                "Comments", "Transfer - Mobile", "Reference no.", "01 Jul 2021, 11:55 AM", "Back to Home"
            ]),
            Example(key: "mae", source: "Maybank MAE", code: "MYR", amount: 10, lines: [
                "Payment successful", "RM 10.00", "Nasi Lemak", "Reference ID", "Date & time",
                "Share Receipt", "Done"
            ]),
            Example(key: "cimb", source: "CIMB OCTO", code: "MYR", amount: 90.10, lines: [
                "Successful", "Transaction Summary", "MYR 90.10", "31 Jul 2021 3:52:41 PM", "Reference No.",
                "To", "Example", "From", "Basic SA with fee", "When", "Today, 31 Jul 2021",
                "Transfer Method", "DuitNow to Account", "Payment Type", "Fund Transfer", "Done"
            ]),
            Example(key: "hsbc", source: "HSBC Malaysia", code: "MYR", amount: 38, lines: [
                "Thank you", "Payment completed", "From", "Statement Savings Account-i", "To", "Example",
                "Amount", "38.00 MYR", "Recipient reference", "QR PAYMENT", "Other payment details",
                "Transaction reference", "Make another transfer"
            ])
        ]
    }

    private func readPublicSample(_ rows: [String], confidence: Float = 1) throws -> SharedPayment {
        try SharedPayment(
            recognition: ReceiptRecognitionResult(lines: rows, meanConfidence: confidence),
            now: Date(timeIntervalSince1970: 1_798_761_600),
            calendar: FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "Asia/Singapore")
        )
    }

    @MainActor
    func testPublicCompletionScreensKeepPersonalAndUnlabelledNamesOutOfExpenses() async throws {
        for example in completions {
            let payment = try readPublicSample(example.lines)
            XCTAssertEqual(payment.money.currency.value, example.code, example.source)
            XCTAssertEqual(payment.money.amount, example.amount, example.source)
            XCTAssertNil(payment.merchant, example.source)
        }
        #if PUBLIC_RECEIPT_IMAGES
        try await checkPublishedScreens()
        #endif
    }

    #if PUBLIC_RECEIPT_IMAGES
    /// Optional device OCR measurement. Never log OCR, account details or
    /// screenshots. Report every miss separately from an unsafe acceptance.
    @MainActor
    private func checkPublishedScreens() async throws {
        let bundle = Bundle(for: SharedPaymentTests.self)
        let completed = completions.map(\.key)
        let unfinished = unfinishedScreens.map(\.key)
        let expected = Dictionary(uniqueKeysWithValues: zip(completed, completions))
        var available = Set<String>()
        var matched = Set<String>()
        for name in completed + unfinished {
            let ext = name.hasPrefix("hsbc") ? "jpg" : "png"
            guard let url = bundle.url(forResource: name, withExtension: ext) else {
                print("Public receipt " + name + " unavailable")
                continue
            }
            if let sample = expected[name] { available.insert(sample.code) }
            let data = try Data(contentsOf: url)
            do {
                let result = try await PaymentShareReader.analyze(data, isText: false)
                guard let sample = expected[name] else {
                    XCTFail("Unfinished screen accepted: " + name)
                    continue
                }
                XCTAssertEqual(result.money.currency.value, sample.code, name)
                XCTAssertEqual(result.money.amount, sample.amount, name)
                XCTAssertNil(result.merchant, name)
                matched.insert(sample.code)
                print("Public receipt " + name + " accepted for review")
            } catch let reason as SharedPayment.Problem {
                let outcome = expected[name] == nil ? "blocked" : "missed"
                print("Public receipt " + name + " " + outcome + " " + String(describing: reason))
            } catch ReceiptScannerError.noTextFound {
                print("Public receipt " + name + " unreadable")
            }
        }
        XCTAssertFalse(available.isEmpty, "No verified completion samples were available for OCR")
        XCTAssertEqual(matched, available, "No recognized payment in a market with available screens")
    }
    #endif

    var unfinishedScreens: [(key: String, lines: [String])] {
        [
            ("simulator-input", ["PayNow", "Balance: SGD 100,000", "Amount in", "SGD 50.00", "Transfer Details:"]),
            ("dbs-review", ["Review Transfer", "Amount in", "SGD 10.00", "PayNow Transfer", "TRANSFER NOW"]),
            ("ocbc-confirm", ["Confirm Transfer", "PayNow name: Example", "Amount - SGD", "50.00", "Confirm Transfer"]),
            ("uob-review", ["Review and confirm", "20.00 SGD", "Transfer - Mobile", "Confirm"]),
            ("maybank-confirm", ["PAYNOW", "TRANSFER TO", "AMOUNT", "SGD 1,001.00", "SERVICE FEE", "SGD 0.00", "CONFIRM"]),
            ("maybank-quote", ["Overseas", "DuitNow (Malaysia)", "MYR 100", "SGD 30.48", "Processing fee SGD 0.00", "Continue"]),
            ("hsbc-review", ["Review", "Cancel", "From", "To NRIC", "Amount 1.00 MYR", "Payee reference", "Date Today"])
        ]
    }

    func testPublicReviewAndQuoteScreensDoNotRepresentCompletedTransfers() {
        for screen in unfinishedScreens {
            XCTAssertThrowsError(try readPublicSample(screen.lines), screen.key)
        }
    }

    func testPublicFormatsFailClosedOnConflictingOrWeakEvidence() {
        for example in completions {
            for extra in ["Pending", "Refunded", "Payment received", "Confirm transfer", "Amount: " + example.code + " 9.00",
                          example.code == "SGD" ? "Original amount MYR 30.00" : "Original amount SGD 4.00"] {
                XCTAssertThrowsError(try readPublicSample(example.lines + [extra]), example.source + " " + extra)
            }
            XCTAssertThrowsError(try readPublicSample(example.lines, confidence: 0.3), example.source)
        }
    }

    func testScreenshotOCRLineBreaksIconsAndMissingFields() throws {
        let labelled = ["DuitNow QR", "Payment successful", "Merchant: Example", "Amount: RM 12.00", "Share receipt"]
        XCTAssertEqual(try readPublicSample(labelled).merchant, "Example")
        let ocbc = ["You have sent money to", "PayNow name: Example", "Amount (SGD) 50.00"]
        XCTAssertEqual(try readPublicSample(ocbc).money.amount, 50)
        let uob = ["@ Successful", "20.00 SGD", "To", "From", "Transfer - Mobile", "Reference no."]
        XCTAssertEqual(try readPublicSample(uob).money.amount, 20)
        for label in ["Transfer–Mobile", "Transfer— Mobile", "Transfer -Mobile", "Transfer Mobile"] {
            let visible = ["Successful", "20.00 SGD", "From", "UniPlus Account", label, "Back to Home"]
            XCTAssertEqual(try readPublicSample(visible).money.amount, 20)
            XCTAssertThrowsError(try readPublicSample(visible + ["Pending"]))
        }
        XCTAssertThrowsError(try readPublicSample(["Successful", "20.00 SGD", "Transfer Mobile"]))
        let hsbc = ["Payment completed", "Amount 38.00 MYR", "Recipient reference QR PAYMENT", "Make another transfer"]
        XCTAssertEqual(try readPublicSample(hsbc).money.amount, 38)
        for rows in [
            uob + ["£ From"], uob + ["20.00 SGD"],
            ["Successful", "Amount in", "SGD", "PayNow Transfer"],
            ["Successful", "Transaction Summary", "Transfer Method DuitNow to Account", "Payment Type Fund Transfer"],
            ["Payment completed", "38.00 MYR", "Recipient reference QR PAYMENT", "Make another transfer"],
            ["Payment successful", "RM 10.00", "THB 90.00", "Share Receipt"],
            ["Payment successful", "Balance", "RM 10.00", "Share Receipt"],
            ["Payment successful", "RM 10.00", "Service fee RM 0.10", "Share Receipt"],
            ["Payment successful", "RM 10.00", "Nasi Lemak"],
            ["Successful", "SGD 12.34", "PayNow"],
            ["You have sent money to", "Amount (SGD)", "MYR 9.00", "PayNow name: Example"]
        ] {
            XCTAssertThrowsError(try readPublicSample(rows))
        }
    }
}
