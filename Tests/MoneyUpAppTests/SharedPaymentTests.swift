import Foundation
@testable import MoneyUp
import MoneyUpCore
import MoneyUpIntelligence
import Security
import UIKit
import UniformTypeIdentifiers
import XCTest

final class SharedPaymentTests: XCTestCase {
    private let sg = ["PayNow QR", "Payment successful", "Merchant: Orchid Cafe", "Amount: SGD 12.50"]
    private let my = ["DuitNow QR", "Payment successful", "Merchant: Kopi Corner", "Amount: MYR 18.50"]

    private func parse(_ lines: [String], now: Date = Date()) throws -> SharedPayment {
        try SharedPayment(recognition: ReceiptRecognitionResult(lines: lines), now: now,
                          calendar: FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "Asia/Singapore"))
    }

    func testBothMarketsAndPersonalTransferNeedExplicitReview() throws {
        for (rail, amount, code) in [
            ("PayNow", "S$ 12.50", "SGD"), ("SGQR", "SGD 12.50", "SGD"),
            ("FAST transfer", "SGD 12.50", "SGD"), ("DuitNow Transfer", "RM 12.50", "MYR"),
            ("Bank transfer", "MYR 12.50", "MYR"), ("Bank transfer", "S$ 12.50", "SGD"),
            ("FAST", "SGD 12.50", "SGD"), ("DuitNow", "MYR 12.50", "MYR")
        ] {
            let item = try parse([rail, "Status: Successful", "Recipient: Example", "Amount: " + amount])
            XCTAssertNil(item.merchant)
            XCTAssertEqual(item.money.currency.value, code)
            XCTAssertEqual(item.money.amount, 12.50)
        }
        for (code, shop) in [("SGD", "Orchid Cafe"), ("MYR", "Kopi Corner")] {
            let generic = try parse(["Payment successful", "Merchant: " + shop, "Amount: " + code + " 7.20"])
            XCTAssertEqual(generic.merchant, shop)
            XCTAssertEqual(generic.money.currency.value, code)
            for label in ["实付 ", "實付金額：", "实付"] {
                let rows = ["支付成功", label + code + " 23.45", "商户：星河餐厅",
                            "账户余额 " + code + " 9876.54", "交易编号：4829103756"]
                let item = try parse(rows)
                XCTAssertEqual(item.money.amount, 23.45)
                XCTAssertEqual(item.money.currency.value, code)
                XCTAssertEqual(item.merchant, "星河餐厅")
                XCTAssertThrowsError(try parse(rows + ["冲正"]))
            }
        }
        XCTAssertThrowsError(try parse(["Cafe", "Receipt", "Total SGD 12.50"]))
        XCTAssertEqual(try parse(my).merchant, "Kopi Corner")
        XCTAssertEqual(try parse(sg).merchant, "Orchid Cafe")
        XCTAssertThrowsError(try parse(["SGQR", "Successful", "Amount: MYR 5.00"]))
        XCTAssertThrowsError(try parse(["DuitNow QR", "Successful", "Amount: SGD 5.00"]))
        XCTAssertThrowsError(try parse(["PayNow", "Successful", "Amount: $5.00"]))
        XCTAssertThrowsError(try parse(["FAST", "Successful", "Amount: MYR 5.00"]))
    }

    func testBothMarketsRejectConflictsAndKeepNoPrivateMetadata() throws {
        for rows in [my, sg] {
            for extra in ["Pending", "Refunded", "Transfer failed", "Reversed", "Payment received",
                          "Tidak berjaya", "转账失败", "Amount: RM 42.00", "Transfer received", "Incoming payment",
                          "You received", "已到账", "未成功", "未完成", "已退回", "冲正", "交易关闭"] {
                XCTAssertThrowsError(try parse(rows + [extra]))
            }
            let value = try parse(rows + ["Account: 44441111111", "Reference: example-secret", "OTP: 778899"])
            let encoded = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            for text in ["44441111111", "example-secret", "778899", "Payment successful"] {
                XCTAssertFalse(encoded.contains(text))
            }
            let another = try parse(rows)
            XCTAssertNotEqual(value.id, another.id)
            XCTAssertTrue(value.resembles(another))
            XCTAssertFalse(value.resembles(value))
        }
        XCTAssertFalse(try parse(my).resembles(parse(sg)))
    }

    @MainActor
    func testProviderTextAndSingleFileBoundary() async throws {
        for rows in [sg, my] {
            let provider = NSItemProvider()
            let data = Data(rows.joined(separator: "\n").utf8)
            provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) {
                completion in
                completion(data, nil)
                return nil
            }
            let value = try await PaymentShareReader.read([provider])
            XCTAssertEqual(value.money, try parse(rows).money)
            do {
                _ = try await PaymentShareReader.read([provider, provider])
                XCTFail("Only one receipt is allowed")
            } catch SharedPayment.Problem.unsupported {}
        }
    }

    @MainActor
    func testSingaporeAndMalaysiaImageAndPDFProviders() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 1040, height: 680)
        for rows in [sg, my] {
            let expected = try parse(rows)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let png = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in draw(rows, in: bounds) }
            let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                context.beginPage()
                draw(rows, in: bounds)
            }
            for (data, type) in [(png, UTType.png), (pdf, UTType.pdf)] {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(try XCTUnwrap(type.preferredFilenameExtension))
                try data.write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                let provider = NSItemProvider()
                provider.registerFileRepresentation(
                    forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all
                ) { completion in
                    completion(url, false, nil)
                    return nil
                }
                let payment = try await PaymentShareReader.read([provider])
                XCTAssertEqual(payment.money, expected.money)
                XCTAssertEqual(payment.merchant, expected.merchant)
            }
        }
    }

    @MainActor
    private func draw(_ rows: [String], in bounds: CGRect) {
        UIColor.white.setFill()
        UIRectFill(bounds)
        for (n, value) in rows.enumerated() {
            (value as NSString).draw(at: CGPoint(x: 54, y: 68 + n * 130), withAttributes: [
                .font: UIFont.systemFont(ofSize: 52, weight: .medium), .foregroundColor: UIColor.black
            ])
        }
    }

    func testEncryptedQueueRoundTripExpiryAndIdempotentRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drop = PaymentDrop(directory: root)
        let options: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(options as CFDictionary, nil))
        let now = Date()
        let first = try parse(sg, now: now)
        let second = try parse(my, now: now.addingTimeInterval(2))
        XCTAssertThrowsError(try drop.submit(first))
        XCTAssertTrue(try SharedPaymentInbox.prepare(drop, key: key, now: now).isEmpty)
        try drop.submit(first)
        try drop.submit(first)
        try drop.submit(second)
        let sealed = try PaymentDrop.read(drop.file(first.id))
        XCTAssertNil(sealed.range(of: Data("Orchid Cafe".utf8)))
        XCTAssertEqual(try drop.files().count, 2)
        try Data("damaged".utf8).write(to: drop.file(UUID()))
        try Data(repeating: 0, count: 4097).write(to: drop.file(UUID()))
        let rows = try SharedPaymentInbox.prepare(drop, key: key, now: now.addingTimeInterval(12))
        XCTAssertEqual(rows, [second, first])
        XCTAssertEqual(try SharedPaymentInbox.prepare(drop, key: key, now: now.addingTimeInterval(86400)), [second])
        XCTAssertEqual(try drop.files().count, 1)
        let another = try XCTUnwrap(SecKeyCreateRandomKey(options as CFDictionary, nil))
        XCTAssertTrue(try SharedPaymentInbox.prepare(drop, key: another, now: now.addingTimeInterval(86400)).isEmpty)
    }

    func testInboxCapacityCannotOverwriteUnreviewedDrafts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drop = PaymentDrop(directory: root)
        let options: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(options as CFDictionary, nil))
        _ = try SharedPaymentInbox.prepare(drop, key: key, now: Date())
        for _ in 0..<PaymentDrop.capacity { try drop.submit(parse(my)) }
        XCTAssertThrowsError(try drop.submit(parse(sg)))
        XCTAssertEqual(try drop.files().count, PaymentDrop.capacity)
    }

    func testAppEmbedsSingleInputShareExtensionWithBothLanguages() throws {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let share = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("MoneyUpShare.appex")))
        XCTAssertEqual(share.bundleIdentifier, "com.laiwenkang.MoneyUp.Share")
        let values = try XCTUnwrap(share.infoDictionary?["NSExtension"] as? [String: Any])
        XCTAssertEqual(values["NSExtensionPointIdentifier"] as? String, "com.apple.share-services")
        XCTAssertEqual(values["NSExtensionPrincipalClass"] as? String, "MoneyUpShare.ShareViewController")
        let attributes = try XCTUnwrap(values["NSExtensionAttributes"] as? [String: Any])
        let predicate = try XCTUnwrap(attributes["NSExtensionActivationRule"] as? String)
        for type in ["public.image", "com.adobe.pdf", "public.plain-text", "$item.attachments.@count == 1"] {
            XCTAssertTrue(predicate.contains(type))
        }
        for locale in ["en", "zh-Hans"] {
            XCTAssertTrue(share.localizations.contains(locale))
        }
    }
}

#if DEBUG
/// Run in the signed app test host, using its own temporary folder and
/// key tag. Neither fixture can ever reach the user's real inbox.
final class SharedPaymentKeychainTests: XCTestCase {
    @MainActor
    func testUnlockReusesDeviceKeyAndDifferentBookInvalidatesDrafts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = SharedPaymentInbox(testDirectory: root)
        let drop = PaymentDrop(directory: root)
        let firstBook = Date()
        let otherBook = firstBook.addingTimeInterval(3600)
        do {
            let initial = try await service.open(bookCreated: firstBook)
            XCTAssertTrue(initial.isEmpty)
            let recipient = try PaymentDrop.read(drop.recipient)
            let item = try SharedPayment(
                recognition: ["DuitNow QR", "Payment successful", "Merchant: Kopi Corner", "Amount: RM 15.20"],
                now: firstBook, calendar: .current
            )
            try drop.submit(item)
            let reopened = try await service.open(bookCreated: firstBook)
            XCTAssertEqual(reopened, [item])
            XCTAssertEqual(try PaymentDrop.read(drop.recipient), recipient)
            try await service.remove(item.id)
            XCTAssertEqual(try drop.files().count, 0)
            try drop.submit(item)
            let nextBook = try await service.open(bookCreated: otherBook)
            XCTAssertTrue(nextBook.isEmpty)
            XCTAssertNotEqual(try PaymentDrop.read(drop.recipient), recipient)
            XCTAssertTrue(try drop.files().isEmpty)
            try await service.erase()
            XCTAssertFalse(FileManager.default.fileExists(atPath: drop.recipient.path))
            XCTAssertThrowsError(try drop.submit(item))
        } catch {
            try? await service.erase()
            throw error
        }
    }
}
#endif

extension SharedPaymentTests {
    /// Each market has four rail labels with 19 supported and 44 blocked
    /// synthetic inputs per label. These are format checks, not bank certification.
    func testMarketFormatsAcrossEnglishMalayAndChinese() throws {
        for (currency, zone, rails, aliases) in [
            ("SGD", "Asia/Singapore", ["PayNow", "SGQR", "FAST transfer", "FAST"], ["S$", "SGD"]),
            ("MYR", "Asia/Kuala_Lumpur", ["DuitNow QR", "DuitNow Transfer", "DUIT NOW QR", "DuitNow"], ["RM", "MYR"])
        ] {
            for rail in rails {
                try checkFormats(currency: currency, zone: zone, rail: rail, aliases: aliases)
            }
        }
    }

    private func checkFormats(currency: String, zone: String, rail: String, aliases: [String]) throws {
        let calendar = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: zone)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T16:05:00Z"))
        let transfer = rail == "FAST" || rail == "DuitNow" || rail.lowercased().contains("transfer")
        let success = ["Status: Successful", "Merchant: Example Cafe"]
        let valid = success + ["Amount: " + currency + " 12.50"]
        func read(_ rows: [String], score: Float = 1) throws -> SharedPayment {
            let recognition = ReceiptRecognitionResult(lines: [rail] + rows, meanConfidence: score)
            return try SharedPayment(recognition: recognition, now: now, calendar: calendar)
        }
        for prefix in aliases {
            for (amount, expected) in [("0.01", "0.01"), ("12.50", "12.50"), ("1,208.90", "1208.90")] {
                for (rows, merchant) in [
                    (success + ["Amount: " + prefix + " " + amount, "Available balance: " + currency + " 3020.00",
                                "Fee: " + currency + " 1.00"], "Example Cafe"),
                    (["付款成功", "商户：小白咖啡", "支付金额", prefix + amount], "小白咖啡"),
                    (["Pembayaran berjaya", "Nama peniaga: Kedai Kopi", "Jumlah bayaran: " + prefix + amount], "Kedai Kopi")
                ] {
                    let result = try read(rows)
                    XCTAssertEqual(result.money.currency.value, currency, rail)
                    XCTAssertEqual(result.money.amount, Decimal(string: expected, locale: Locale(identifier: "en_US_POSIX")), rail)
                    XCTAssertEqual(result.merchant, transfer ? nil : merchant, rail)
                }
            }
        }
        let personal = try read(["Transaction successful", "Recipient: Person", "Amount " + currency + " 9.00"])
        XCTAssertEqual(personal.money.currency.value, currency)
        XCTAssertEqual(personal.money.amount, 9)
        XCTAssertNil(personal.merchant)
        for status in [
            "Pending", "Not successful", "Failed", "Scheduled", "Refunded", "Processing", "Reversed", "Cancelled",
            "Declined", "Payment received", "Transfer received", "Incoming payment", "You received", "Unsuccessful",
            "Reversal", "Pembayaran gagal", "Tidak berjaya", "Diterima", "Dalam proses", "已退款", "转入", "交易失败",
            "待处理", "已收款", "收款成功", "已到账", "未成功", "未完成", "已退回", "冲正", "交易关闭"
        ] {
            XCTAssertThrowsError(try read(valid + [status]), rail + " " + status)
        }
        for unsafe in [
            "$ 12.50", "USD 12.50", currency == "SGD" ? "RM 12.50" : "S$ 12.50", currency + " -12.50",
            currency + " 0.00", currency + " 0.009", currency + " 12.O0", "12.50"
        ] {
            XCTAssertThrowsError(try read(success + ["Amount: " + unsafe]), rail + " " + unsafe)
        }
        let other = currency == "SGD" ? "MYR" : "SGD"
        XCTAssertThrowsError(try read(valid + ["Amount: " + currency + " 14.50"]))
        XCTAssertThrowsError(try read(valid + ["Original amount: " + other + " 42.10"]))
        XCTAssertThrowsError(try read(valid, score: 0.4))
        XCTAssertThrowsError(try read(success + ["Balance: " + currency + " 400.00"]))
        XCTAssertThrowsError(try read(Array(valid.dropFirst())))
    }
}

extension SharedPaymentTests {
    func testRetryDoesNotResurrectAnUnremovedDraftOrKeepFinancialDataWhileCovered() throws {
        let first = try parse(sg)
        let second = try parse(my)
        var inbox = PaymentInboxState()
        inbox.loaded([first, second])
        inbox.beginRemoval(first.id)
        XCTAssertEqual(inbox.items, [second])
        inbox.unavailable()
        XCTAssertTrue(inbox.failed)
        XCTAssertTrue(inbox.items.isEmpty)
        inbox.cover()
        XCTAssertFalse(inbox.failed)
        XCTAssertEqual(inbox.pendingRemovals, [first.id])
        inbox.loaded([first, second])
        XCTAssertEqual(inbox.items, [second])
        inbox.removed(first.id)
        inbox.cover()
        XCTAssertTrue(inbox.items.isEmpty)
        XCTAssertTrue(inbox.pendingRemovals.isEmpty)
        inbox.unavailable()
        inbox.loaded([])
        XCTAssertFalse(inbox.failed)
    }

    func testAccountHintRequiresConsistentLocalHistoryInTheReceiptCurrency() throws {
        for rows in [sg, my] {
            let now = Date()
            let payment = try parse(rows, now: now)
            let account = UUID(), alternate = UUID()
            let calendar = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: "Asia/Singapore")
            let otherMoney = try Money(payment.money.amount,
                                       currency: CurrencyCode(payment.money.currency.value == "SGD" ? "MYR" : "SGD"))
            func entry(_ id: UUID, days: Int, value: Money? = nil, name: String? = nil) throws -> JournalEntry {
                let amount = value ?? payment.money
                let date = now.addingTimeInterval(-Double(days) * 86_400)
                return try JournalEntry(
                    kind: .expense, occurredAt: date,
                    payee: name ?? payment.merchant, postings: [
                        Posting(accountID: id, money: amount.negated),
                        Posting(accountID: UUID(), money: amount)
                    ], originContext: .capture(for: date, timeZone: calendar.timeZone)
                )
            }
            func hint(_ entries: [JournalEntry], enabled: Bool = true) -> PaymentHistoryHint {
                PaymentHistoryHint.read(payment: payment, eligible: [account, alternate], entries: entries,
                                        calendar: calendar, now: now, allowsSuggestions: enabled)
            }
            let first = try entry(account, days: 3)
            let second = try entry(account, days: 4, name: "  " + (payment.merchant ?? "").uppercased())
            XCTAssertEqual(hint([first, first]), .none)
            XCTAssertEqual(hint([first, second]).suggestedAccount, account)
            XCTAssertEqual(hint([first, second], enabled: false), .none)
            XCTAssertEqual(hint([first, try entry(account, days: 1, value: otherMoney)]), .none)
            XCTAssertEqual(hint([first, try entry(account, days: 100)]), .none)
            XCTAssertEqual(hint([first, try entry(account, days: 2, name: "Other shop")]), .none)
            XCTAssertEqual(hint([first, try entry(UUID(), days: 2)]), .none)
            XCTAssertEqual(hint([first, second, try entry(alternate, days: 2)]), .none)
            let duplicate = try entry(account, days: 0)
            let review = hint([first, second, duplicate])
            XCTAssertTrue(review.possibleRepeat)
            XCTAssertNil(review.suggestedAccount)
            XCTAssertTrue(hint([duplicate], enabled: false).possibleRepeat)
            XCTAssertFalse(hint([try entry(account, days: 0, value: otherMoney)]).possibleRepeat)
        }
    }

    @MainActor
    func testTodayPrioritizesUnreviewedRisksAndSuppressesRoutineBudgetNoise() {
        XCTAssertEqual(IntelligenceSummaryLink.attentionKind([.categoryAnomaly, .priceIncrease, .possibleDuplicate]),
                       .possibleDuplicate)
        XCTAssertEqual(IntelligenceSummaryLink.attentionKind([.categoryAnomaly, .priceIncrease]), .priceIncrease)
        XCTAssertEqual(IntelligenceSummaryLink.attentionKind([.categoryAnomaly]), .categoryAnomaly)
        XCTAssertNil(IntelligenceSummaryLink.attentionKind([.recurrence, .budgetSuggestion]))
        XCTAssertTrue(PinnedBudgetRow.shouldWarn(used: 0.90, elapsed: 0.50, purpose: .flexible))
        XCTAssertFalse(PinnedBudgetRow.shouldWarn(used: 0.89, elapsed: 0.50, purpose: .flexible))
        XCTAssertFalse(PinnedBudgetRow.shouldWarn(used: 0.90, elapsed: 0.90, purpose: .flexible))
        XCTAssertFalse(PinnedBudgetRow.shouldWarn(used: 1.2, elapsed: 0.50, purpose: .flexible))
        XCTAssertFalse(PinnedBudgetRow.shouldWarn(used: 0.91, elapsed: 0.20, purpose: .commitment))
    }
}
