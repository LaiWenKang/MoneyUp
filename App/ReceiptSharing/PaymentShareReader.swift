import Foundation
import MoneyUpCore
import PDFKit
import UniformTypeIdentifiers

/// The provider's temporary URL is only valid inside the completion handler.
/// Read one bounded local representation there, without making a file copy.
enum PaymentShareReader {
    typealias Problem = SharedPayment.Problem
    static let maximumBytes = 8 * 1024 * 1024

    @MainActor
    static func read(_ providers: [NSItemProvider]) async throws -> SharedPayment {
        guard providers.count == 1, let provider = providers.first else { throw Problem.unsupported }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let type = types.first(where: { $0.conforms(to: .pdf) })
            ?? types.first(where: { $0.conforms(to: .image) })
            ?? types.first(where: { $0.conforms(to: .plainText) }) else { throw Problem.unsupported }
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            if type.conforms(to: .plainText) {
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { value, _ in
                    guard let value else {
                        continuation.resume(throwing: Problem.unsupported)
                        return
                    }
                    continuation.resume(returning: value)
                }
            } else {
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    continuation.resume(with: Result {
                        guard let url, url.isFileURL else { throw Problem.unsupported }
                        return try readFile(url)
                    })
                }
            }
        }
        try Task.checkCancellation()
        return try await analyze(data, isText: type.conforms(to: .plainText))
    }

    static func readFile(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Problem.unsupported }
        guard let size = values.fileSize, size > 0, size <= maximumBytes else { throw Problem.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while data.count <= maximumBytes {
            try Task.checkCancellation()
            let limit = min(65_536, maximumBytes + 1 - data.count)
            guard let chunk = try file.read(upToCount: limit), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count == size else { throw Problem.unsupported }
        return data
    }

    static func analyze(_ data: Data, isText: Bool) async throws -> SharedPayment {
        guard !data.isEmpty, data.count <= maximumBytes else { throw Problem.tooLarge }
        let result: ReceiptRecognitionResult
        if isText {
            guard data.count <= 12_000, let string = String(data: data, encoding: .utf8) else { throw Problem.tooLarge }
            let lines = string.split(whereSeparator: \.isNewline).map(String.init)
            result = ReceiptRecognitionResult(lines: lines)
        } else {
            if ReceiptAttachmentMediaType.detected(from: data) == .pdf {
                guard let document = PDFDocument(data: data), !document.isEncrypted, document.pageCount == 1
                else { throw Problem.unsupported }
            }
            result = try await ReceiptDocumentReader.recognize(data)
        }
        try Task.checkCancellation()
        return try SharedPayment(recognition: result, now: Date(), calendar: FinancialPeriodBoundary.gregorianCalendar())
    }
}
