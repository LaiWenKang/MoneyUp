import Foundation
@testable import MoneyUp
import MoneyUpCore
import XCTest

final class BankShortcutTests: XCTestCase {
    @MainActor
    func testBankShortcutRequiresPrefixAndDoesNotReuseTruncatedStatus() {
        let text = "SGQR\nPayment successful\nAmount S$5.30\nMerchant: Sample Tea"
        let input = "BANK\n" + text
        XCTAssertFalse(BankShortcut.isBankInput("Bank transfer 30"))
        XCTAssertNil(BankShortcut.read(text, now: Date(), calendar: .current))
        XCTAssertEqual(BankShortcut.read(input, now: Date(), calendar: .current)?.draft.amount, 5.30)
        XCTAssertNil(BankShortcut.read(input + String(repeating: " ", count: 500), now: Date(), calendar: .current))
        XCTAssertNil(BankShortcut.read("BANK\nTotal SGD 50", now: Date(), calendar: .current))
        let pending = BankShortcut.read(input + "\nPending", now: Date(), calendar: .current)
        XCTAssertEqual(pending?.bankReview, .unconfirmed)
        XCTAssertNil(pending?.recognizedText)
    }
}
