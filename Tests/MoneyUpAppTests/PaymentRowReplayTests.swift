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
                    print(title + " accepted")
                } catch let problem as SharedPayment.Problem {
                    let outcome = item == nil ? "blocked" : "missed"
                    print(title + " " + outcome + " " + String(describing: problem))
                    if item != nil && form == .pdf { XCTFail(title + " rejected a text receipt") }
                } catch ReceiptScannerError.noTextFound {
                    print(title + " unreadable")
                    if form == .pdf { XCTFail(title + " lost its text layer") }
                }
            }
            XCTAssertEqual(matched, Set(["MYR", "SGD"]), form.rawValue)
        }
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
}
