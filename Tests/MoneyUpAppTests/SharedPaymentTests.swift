import Foundation
@testable import MoneyUp
import MoneyUpCore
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
            ("Bank transfer", "MYR 12.50", "MYR")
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
        }
        XCTAssertEqual(try parse(my).merchant, "Kopi Corner")
        XCTAssertEqual(try parse(sg).merchant, "Orchid Cafe")
        XCTAssertThrowsError(try parse(["SGQR", "Successful", "Amount: MYR 5.00"]))
        XCTAssertThrowsError(try parse(["DuitNow QR", "Successful", "Amount: SGD 5.00"]))
        XCTAssertThrowsError(try parse(["PayNow", "Successful", "Amount: $5.00"]))
    }

    func testBothMarketsRejectConflictsAndKeepNoPrivateMetadata() throws {
        for rows in [my, sg] {
            for extra in ["Pending", "Refunded", "Transfer failed", "Reversed", "Payment received",
                          "Tidak berjaya", "转账失败", "Amount: RM 42.00"] {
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
