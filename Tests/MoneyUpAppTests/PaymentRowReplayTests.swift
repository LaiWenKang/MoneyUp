@testable import MoneyUp
import MoneyUpCore
import UIKit
import UniformTypeIdentifiers
import XCTest

extension SharedPaymentTests {
    private enum Form: String, CaseIterable { case png, scan, pdf }

    // Only original text regions survive in these fixtures. Neither
    // generated PDF represents an actual bank export.
    @MainActor
    func testPaymentRowsThroughImagesAndPDFs() async throws {
        let samples = completions.map { (key: $0.key, lines: $0.lines) } + unfinishedScreens
        let expected = Dictionary(uniqueKeysWithValues: completions.map { ($0.key, $0) })
        XCTAssertEqual(Set(samples.map(\.key)).count, 14)
        for form in Form.allCases {
            var matched = Set<String>()
            var acceptedKeys = Set<String>()
            for sample in samples {
                let title = "Payment rows \(form.rawValue) \(sample.key)"
                let data = try paymentFixture(sample.key, lines: sample.lines, form: form)
                let item = expected[sample.key]
                do {
                    let result = try await readPaymentFile(data, type: form == .png ? .png : .pdf)
                    guard let item else {
                        XCTFail(title + " accepted an unfinished screen")
                        continue
                    }
                    XCTAssertEqual(result.money.currency.value, item.code, title)
                    XCTAssertEqual(result.money.amount, item.amount, title)
                    XCTAssertNil(result.merchant, title)
                    matched.insert(item.code)
                    acceptedKeys.insert(item.key)
                    print(title + " accepted")
                } catch let problem as SharedPayment.Problem {
                    let outcome = item == nil ? "blocked" : "missed"
                    print(title + " " + outcome + " " + String(describing: problem))
                    if item != nil { try await diagnoseRows(data, title: title) }
                    if item != nil && form == .pdf { XCTFail(title + " rejected a text receipt") }
                } catch ReceiptScannerError.noTextFound {
                    print(title + " unreadable")
                    if form == .pdf { XCTFail(title + " lost its text layer") }
                }
            }
            XCTAssertEqual(matched, Set(["MYR", "SGD"]), form.rawValue)
            #if MONEYUP_SHARE
            // Hold each measured bank layout to its own baseline. Report the
            // government teaching simulator separately from banks.
            for example in completions where example.key != "simulator" {
                XCTAssertTrue(acceptedKeys.contains(example.key), form.rawValue + " " + example.key)
            }
            #endif
        }
    }

    @MainActor
    // Only test fixture feature flags are printed, never recognized text.
    private func diagnoseRows(_ data: Data, title: String) async throws {
        let bitmap: Data
        if ReceiptAttachmentMediaType.detected(from: data) == .pdf {
            bitmap = try XCTUnwrap(ReceiptDocumentReader.paymentPage(data)).bitmap
        } else {
            bitmap = data
        }
        let output = try await ReceiptScanner.recognize(inImageData: bitmap, payment: true)
        let evidence = output.lines.map { row -> String in
            let value = row.lowercased()
            for field in ["successful", "transferred", "amount in", "amount", "paynow", "sgd", "transfer"] {
                if value.contains(field) { return field.replacingOccurrences(of: " ", with: "_") }
            }
            return value.contains(".00") ? "digits" : "other"
        }
        let scores = output.lineConfidences?.map { Int($0 * 100) } ?? []
        let eligible = PaymentAmountCheck.candidate(lines: output.lines, scores: output.lineConfidences ?? []) != nil
        print("Receipt diagnostics " + title + " \(evidence) \(scores) eligible=\(eligible)")
    }

    @MainActor
    private func paymentFixture(_ key: String, lines: [String], form: Form) throws -> Data {
        if form == .pdf {
            let page = CGRect(x: 0, y: 0, width: 620, height: 800)
            return UIGraphicsPDFRenderer(bounds: page).pdfData { context in
                context.beginPage()
                for (index, row) in lines.enumerated() {
                    (row as NSString).draw(
                        at: CGPoint(x: 24, y: CGFloat(22 + 35 * index)),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 18), .foregroundColor: UIColor.black]
                    )
                }
            }
        }
        let resource = Bundle(for: SharedPaymentTests.self).url(forResource: "rows-" + key, withExtension: "png")
        let data = try Data(contentsOf: XCTUnwrap(resource, key))
        if form == .png { return data }
        let image = try XCTUnwrap(UIImage(data: data))
        let page = CGRect(origin: .zero, size: image.size)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            image.draw(in: page)
        }
    }

    @MainActor
    private func readPaymentFile(_ data: Data, type: UTType) async throws -> SharedPayment {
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
        return try await PaymentShareReader.read([provider])
    }

    @MainActor
    func testShareRefusesStalePDFTextAndMultiplePages() async throws {
        let page = CGRect(x: 0, y: 0, width: 768, height: 512)
        for (network, code) in [("PayNow", "SGD"), ("DuitNow QR", "MYR")] {
            let approved = [network, "Payment successful", "Amount: \(code) 12.50"]
            func drawRows(_ lines: [String]) {
                for (index, line) in lines.enumerated() {
                    (line as NSString).draw(
                        at: CGPoint(x: 42, y: CGFloat(42 + 82 * index)),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 38), .foregroundColor: UIColor.black]
                    )
                }
            }
            // The old text remains selectable under a newer scanned page.
            // The two sources must agree before a payment can be reviewed.
            for (name, visible) in [
                ("same", approved),
                ("different", [network, "Payment successful", "Amount: \(code) 85.00"]),
                ("pending", [network, "Pending", "Amount: \(code) 12.50"]),
                ("multipage", approved)
            ] {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.opaque = true
                let scan = UIGraphicsImageRenderer(bounds: page, format: format).image { _ in
                    UIColor.white.setFill()
                    UIRectFill(page)
                    drawRows(visible)
                }
                let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
                    context.beginPage()
                    drawRows(approved)
                    scan.draw(in: page)
                    if name == "multipage" {
                        context.beginPage()
                        drawRows([network, "Pending"])
                    }
                }
                if name != "multipage" {
                    let layer = try XCTUnwrap(ReceiptDocumentReader.paymentPage(data)?.embeddedRows)
                    XCTAssertTrue(layer.contains { $0.contains("12.50") })
                }
                do {
                    let result = try await readPaymentFile(data, type: .pdf)
                    XCTAssertEqual(name, "same", network)
                    XCTAssertEqual(result.money.currency.value, code)
                    XCTAssertEqual(result.money.amount, 12.50)
                } catch let problem as SharedPayment.Problem {
                    switch name {
                    case "pending": XCTAssertEqual(problem, .status)
                    case "different": XCTAssertEqual(problem, .amount)
                    case "multipage": XCTAssertEqual(problem, .unsupported)
                    default: XCTFail("Matching \(network) PDF rejected")
                    }
                }
            }
        }
    }
}
