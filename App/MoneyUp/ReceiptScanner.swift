import CoreGraphics
import Foundation
import ImageIO
import MoneyUpCore
import Vision

enum ReceiptScannerError: Error, LocalizedError {
    case unreadable
    case lockedDocument
    case noTextFound

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return AppLocalization.string("scan.error_unreadable")
        case .lockedDocument:
            return AppLocalization.string("scan.error_locked")
        case .noTextFound:
            return AppLocalization.string("scan.error_no_text")
        }
    }
}

/// Reads text from a receipt photo or payment screenshot with Vision.
///
/// Decode, bounded downsampling, and OCR all run off the caller's executor.
/// This keeps the form responsive even when receiptDraft was entered on the
/// main actor. Work is cancellable, the image is never persisted or uploaded,
/// and only recognized strings survive the operation.
enum ReceiptRecognitionStage: String, Sendable {
    case decode, imageSourceOpened, imagePropertiesRead, imageDecoded, fastStarted, fastFinished, fastAccepted, accurateStarted, accurateFinished, timedOut
}

enum ReceiptScanner {
    // The app hosts extension tests on iOS 18 and 26. Payment images and
    // rendered PDF pages must use the exact same budget in both targets.
    static let paymentPixelLimit = 1_600

    /// Leaves roughly half a second inside the Golden <8 s capture budget for
    /// PhotosPicker transfer and main-actor form population.
    private static let timeoutNanoseconds: UInt64 = 7_500_000_000

    static func recognize(
        inImageData data: Data,
        payment: Bool = false,
        trace: @escaping @Sendable (ReceiptRecognitionStage) -> Void = { _ in }
    ) async throws
        -> ReceiptRecognitionResult {
        try Task.checkCancellation()
        let operation = ReceiptRecognitionOperation(imageData: data, payment: payment, trace: trace)
        let race = ReceiptRecognitionRace()
        let recognitionTask = Task.detached(priority: .userInitiated) {
            let result: Result<ReceiptRecognitionResult, Error>
            do {
                result = .success(try operation.run())
            } catch {
                result = .failure(error)
            }
            _ = race.resolve(with: result)
        }
        let timeoutTask = Task.detached(priority: .utility) {
            do {
                try await Task<Never, Never>.sleep(
                    nanoseconds: Self.timeoutNanoseconds
                )
                // Retain any bounded fast candidates for explicit review. A
                // timeout must not promote them or discard useful preparation.
                trace(.timedOut)
                let fallback = operation.fastReviewResult()
                let result: Result<ReceiptRecognitionResult, Error> = fallback.map { .success($0) }
                    ?? .failure(ReceiptScannerError.noTextFound)
                if race.resolve(with: result) {
                    operation.cancel()
                    recognitionTask.cancel()
                }
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
        defer { timeoutTask.cancel() }

        let result = try await withTaskCancellationHandler {
            try await race.value()
        } onCancel: {
            if race.resolve(with: .failure(CancellationError())) {
                operation.cancel()
                recognitionTask.cancel()
            }
            timeoutTask.cancel()
        }

        try Task.checkCancellation()
        guard !result.lines.isEmpty else { throw ReceiptScannerError.noTextFound }
        return result
    }

    /// Compatibility helper for narrow callers that do not need OCR quality.
    static func recognizeLines(inImageData data: Data) async throws -> [String] {
        try await recognize(inImageData: data).lines
    }
}

/// First-result-wins bridge for OCR, timeout, and caller cancellation. Unlike a
/// structured task group it does not wait for a losing synchronous ImageIO or
/// Vision call before returning to the UI. Late results are ignored safely.
private final class ReceiptRecognitionRace: @unchecked Sendable {
    private enum State {
        case pending
        case waiting(CheckedContinuation<ReceiptRecognitionResult, Error>)
        case completed(Result<ReceiptRecognitionResult, Error>)
    }

    private let lock = NSLock()
    private var state: State = .pending

    func value() async throws -> ReceiptRecognitionResult {
        try await withCheckedThrowingContinuation { continuation in
            var completedResult: Result<ReceiptRecognitionResult, Error>?
            lock.lock()
            switch state {
            case .pending:
                state = .waiting(continuation)
            case .waiting:
                // ReceiptScanner awaits each race exactly once.
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            case let .completed(result):
                completedResult = result
            }
            lock.unlock()
            if let completedResult {
                continuation.resume(with: completedResult)
            }
        }
    }

    /// Returns true only to the winner, which owns cancellation of losing work.
    @discardableResult
    func resolve(with result: Result<ReceiptRecognitionResult, Error>) -> Bool {
        var continuation: CheckedContinuation<ReceiptRecognitionResult, Error>?
        lock.lock()
        switch state {
        case .pending:
            state = .completed(result)
        case let .waiting(waiter):
            continuation = waiter
            state = .completed(result)
        case .completed:
            lock.unlock()
            return false
        }
        lock.unlock()
        continuation?.resume(with: result)
        return true
    }
}

/// One short-lived scanner operation. VNRequest.cancel() is safe to call from
/// another thread; the lock only protects request registration and cancellation
/// state, never the expensive Vision work itself.
private final class ReceiptRecognitionOperation: @unchecked Sendable {
    private struct OCRResult {
        var lines: [String]
        let meanConfidence: Float
        var lineConfidences: [Float]
        let lineBounds: [CGRect]
    }

    private struct Fragment {
        let text: String
        let confidence: Float
        let box: CGRect
    }

    private struct TextRow {
        var fragments: [Fragment]
        var minimumY: CGFloat
        var maximumY: CGFloat
        var averageMidY: CGFloat
        var midYSum: CGFloat

        init(_ fragment: Fragment) {
            fragments = [fragment]
            minimumY = fragment.box.minY
            maximumY = fragment.box.maxY
            averageMidY = fragment.box.midY
            midYSum = fragment.box.midY
        }

        mutating func append(_ fragment: Fragment) {
            fragments.append(fragment)
            minimumY = min(minimumY, fragment.box.minY)
            maximumY = max(maximumY, fragment.box.maxY)
            midYSum += fragment.box.midY
            averageMidY = midYSum / CGFloat(fragments.count)
        }

        func matches(_ fragment: Fragment) -> Bool {
            let overlap = min(maximumY, fragment.box.maxY)
                - max(minimumY, fragment.box.minY)
            let shortestHeight = min(maximumY - minimumY, fragment.box.height)
            let overlapsEnough = shortestHeight > 0 && overlap / shortestHeight >= 0.35
            let centersAlign = abs(averageMidY - fragment.box.midY)
                <= max(0.006, min(shortestHeight, fragment.box.height) * 0.48)
            return overlapsEnough || centersAlign
        }
    }

    /// Around 5 MP is ample for Vision receipt text while avoiding the decode
    /// and OCR cost of modern 12/24/48 MP camera originals.
    #if MONEYUP_SHARE
    private static let maximumPixelDimension = ReceiptScanner.paymentPixelLimit
    #else
    private static let maximumPixelDimension = 2_600
    #endif

    private static let accurateRecognitionLanguages = ["en-US", "zh-Hans", "zh-Hant"]

    private static let customWords = [
        "TOTAL", "SUBTOTAL", "GRAND TOTAL", "AMOUNT DUE", "AMOUNT PAID",
        "SGD", "MYR", "RM", "S$", "GST", "SST", "NETS", "PayNow",
        "合计", "合計", "总计", "總計", "应付", "應付", "实付", "實付"
    ]

    private let imageData: Data
    private let payment: Bool
    private let trace: @Sendable (ReceiptRecognitionStage) -> Void
    private let lock = NSLock()
    private var activeRequest: VNRecognizeTextRequest?
    private var wasCancelled = false
    private var cachedFastResult: ReceiptRecognitionResult?

    init(imageData: Data, payment: Bool, trace: @escaping @Sendable (ReceiptRecognitionStage) -> Void) {
        self.imageData = imageData
        self.payment = payment
        self.trace = trace
    }

    func cancel() {
        lock.lock()
        wasCancelled = true
        let request = activeRequest
        lock.unlock()
        request?.cancel()
    }

    func run() throws -> ReceiptRecognitionResult {
        try checkCancellation()
        trace(.decode)
        guard let image = Self.preparedImage(from: imageData, payment: payment, trace: trace) else {
            throw ReceiptScannerError.unreadable
        }
        try checkCancellation()

        // Most clear receipts/screenshots finish on the fast path. An accurate
        // pass is paid for only when the fast text is not trustworthy enough to
        // populate an amount.
        let fast: OCRResult?
        do {
            trace(.fastStarted)
            fast = try recognize(in: image, level: .fast)
            trace(.fastFinished)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Fast-language/model availability can vary by device. The
            // accurate pass is the authoritative fallback for those cases.
            fast = nil
        }
        if let fast {
            cacheFastResult(fast)
        }
        if let fast, Self.isActionable(fast) {
            trace(.fastAccepted)
            return ReceiptRecognitionResult(
                lines: fast.lines,
                meanConfidence: fast.meanConfidence,
                lineConfidences: fast.lineConfidences
            )
        }

        try checkCancellation()
        trace(.accurateStarted)
        var accurate = try recognize(in: image, level: .accurate)
        if payment { accurate = try recheckPaymentAmount(in: image, result: accurate) }
        trace(.accurateFinished)
        return ReceiptRecognitionResult(
            lines: accurate.lines,
            meanConfidence: accurate.meanConfidence,
            lineConfidences: accurate.lineConfidences
        )
    }

    /// A timed-out accurate pass can still provide explicit-review candidates.
    /// Keep the observed confidence intact and carry separate preparation authority.
    func fastReviewResult() -> ReceiptRecognitionResult? {
        lock.lock()
        defer { lock.unlock() }
        return cachedFastResult
    }

    private func cacheFastResult(_ result: OCRResult) {
        guard !result.lines.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        cachedFastResult = ReceiptRecognitionResult(
            lines: result.lines, meanConfidence: result.meanConfidence,
            lineConfidences: result.lineConfidences, requiresExplicitReview: true
        )
    }

    private func recognize(
        in image: CGImage,
        level: VNRequestTextRecognitionLevel
    ) throws -> OCRResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = level == .accurate
        // Fast recognition has a narrower language matrix on some devices.
        // English covers SG/MY currency/total labels on the latency path;
        // Chinese receipts naturally fall through to the multilingual pass.
        request.recognitionLanguages = level == .fast
            ? ["en-US"]
            : Self.accurateRecognitionLanguages
        request.automaticallyDetectsLanguage = true
        request.customWords = Self.customWords
        request.minimumTextHeight = level == .fast ? 0.007 : 0.004

        try register(request)
        defer { unregister(request) }

        do {
            let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
            try handler.perform([request])
        } catch {
            if isCancelled || Task.isCancelled { throw CancellationError() }
            throw error
        }
        try checkCancellation()

        let observations = request.results ?? []
        return try readingOrderText(from: observations)
    }

    private func register(_ request: VNRecognizeTextRequest) throws {
        lock.lock()
        if wasCancelled {
            lock.unlock()
            request.cancel()
            throw CancellationError()
        }
        activeRequest = request
        lock.unlock()
    }

    private func unregister(_ request: VNRecognizeTextRequest) {
        lock.lock()
        if activeRequest === request {
            activeRequest = nil
        }
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return wasCancelled
    }

    private func checkCancellation() throws {
        if isCancelled || Task.isCancelled { throw CancellationError() }
    }

    private static func preparedImage(
        from data: Data, payment: Bool, trace: @Sendable (ReceiptRecognitionStage) -> Void
    ) -> CGImage? {
        let limit = payment ? ReceiptScanner.paymentPixelLimit : maximumPixelDimension
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            sourceOptions as CFDictionary
        ) else {
            return nil
        }
        trace(.imageSourceOpened)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions as CFDictionary)
            as? [CFString: Any]
        trace(.imagePropertiesRead)
        // Upright, already-bounded screenshots need decoding, not thumbnail
        // rendering. Other inputs retain ImageIO's bounded orientation transform.
        if let width = properties?[kCGImagePropertyPixelWidth] as? Int,
           let height = properties?[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0,
           max(width, height) <= limit,
           (properties?[kCGImagePropertyOrientation] as? Int ?? 1) == 1 {
            let image = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
            trace(.imageDecoded)
            if payment, let image, (100...400).contains(width), (200...800).contains(height), height > width {
                return enlargedScreenshot(image) ?? image
            }
            return image
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0, thumbnailOptions as CFDictionary
        )
        trace(.imageDecoded)
        return image
    }

    // Small portrait previews can contain text only a few pixels tall.
    // Interpolate before recognition, keeping the same extension memory
    // bound and all confidence, amount and completion checks.
    private static func enlargedScreenshot(_ image: CGImage) -> CGImage? {
        let scale = min(3, ReceiptScanner.paymentPixelLimit / max(image.width, image.height))
        guard scale >= 2 else { return nil }
        let width = image.width * scale
        let height = image.height * scale
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        return context.makeImage()
    }

    /// Vision observations can split a single visual row into label and amount
    /// fragments. Group aligned fragments first, then sort rows top-to-bottom
    /// and fragments left-to-right so the parser receives actual reading order.
    private func readingOrderText(
        from observations: [VNRecognizedTextObservation]
    ) throws -> OCRResult {
        let fragments = try recognizedFragments(from: observations)
        let rows = try groupedRows(from: fragments)
        return try recognizedText(from: rows)
    }

    private func recognizedFragments(
        from observations: [VNRecognizedTextObservation]
    ) throws -> [Fragment] {
        var fragments: [Fragment] = []
        fragments.reserveCapacity(min(observations.count, 512))
        for (index, observation) in observations.enumerated() {
            if index.isMultiple(of: 32) { try checkCancellation() }
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = Self.boundedUTF8(candidate.string, maximumByteCount: 512)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, candidate.confidence >= 0.12 else { continue }
            fragments.append(Fragment(
                text: text,
                confidence: candidate.confidence,
                box: observation.boundingBox
            ))
        }
        fragments.sort { lhs, rhs in
            if lhs.box.midY != rhs.box.midY { return lhs.box.midY > rhs.box.midY }
            return lhs.box.minX < rhs.box.minX
        }
        if fragments.count > 512 {
            fragments = Array(fragments.prefix(256))
                + Array(fragments.suffix(256))
        }
        return fragments
    }

    private func groupedRows(from fragments: [Fragment]) throws -> [TextRow] {
        var rows: [TextRow] = []
        for (fragmentIndex, fragment) in fragments.enumerated() {
            if fragmentIndex.isMultiple(of: 32) { try checkCancellation() }
            var matchingIndex: Int?
            var closestDistance = CGFloat.greatestFiniteMagnitude
            for rowIndex in rows.indices where rows[rowIndex].matches(fragment) {
                let distance = abs(rows[rowIndex].averageMidY - fragment.box.midY)
                if distance < closestDistance {
                    closestDistance = distance
                    matchingIndex = rowIndex
                }
            }
            if let matchingIndex {
                rows[matchingIndex].append(fragment)
            } else {
                rows.append(TextRow(fragment))
            }
        }
        return rows.sorted { lhs, rhs in
            if lhs.averageMidY != rhs.averageMidY { return lhs.averageMidY > rhs.averageMidY }
            return (lhs.fragments.map { $0.box.minX }.min() ?? 0)
                < (rhs.fragments.map { $0.box.minX }.min() ?? 0)
        }
    }

    private func recognizedText(from orderedRows: [TextRow]) throws -> OCRResult {
        var lines: [String] = []
        var confidences: [Float] = []
        var lineConfidences: [Float] = []
        var lineBounds: [CGRect] = []
        for (rowIndex, row) in orderedRows.enumerated() {
            if rowIndex.isMultiple(of: 32) { try checkCancellation() }
            let orderedFragments = row.fragments.sorted { lhs, rhs in
                if lhs.box.minX != rhs.box.minX { return lhs.box.minX < rhs.box.minX }
                return lhs.text < rhs.text
            }
            let joinedLine = orderedFragments
                .map(\.text)
                .joined(separator: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let line = Self.boundedUTF8(joinedLine, maximumByteCount: 512)
            guard !line.isEmpty else { continue }
            if lines.last != line {
                lines.append(line)
                lineBounds.append(orderedFragments.reduce(CGRect.null) { $0.union($1.box) })
                confidences.append(contentsOf: orderedFragments.map(\.confidence))
                // A row can contain a high-confidence label and a weak amount
                // fragment. Use the weakest fragment so the amount cannot be
                // promoted by unrelated text on the same visual row.
                lineConfidences.append(
                    orderedFragments.map(\.confidence).min() ?? 0
                )
            }
        }

        let meanConfidence = confidences.isEmpty
            ? 0
            : confidences.reduce(0, +) / Float(confidences.count)
        return OCRResult(
            lines: lines,
            meanConfidence: meanConfidence,
            lineConfidences: lineConfidences,
            lineBounds: lineBounds
        )
    }

    private static func boundedUTF8(
        _ value: String,
        maximumByteCount: Int
    ) -> String {
        var bytes = Array(value.utf8.prefix(maximumByteCount))
        while !bytes.isEmpty,
              String(bytes: bytes, encoding: .utf8) == nil {
            bytes.removeLast()
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func isActionable(_ result: OCRResult) -> Bool {
        ReceiptRecognitionAcceptancePolicy.accepts(ReceiptRecognitionResult(
            lines: result.lines, meanConfidence: result.meanConfidence,
            lineConfidences: result.lineConfidences
        ))
    }

    /// Recheck the *same* row with an independent, English numeric pass.
    /// No line is dropped. Never select a different row or change its digits.
    private func recheckPaymentAmount(in image: CGImage, result: OCRResult) throws -> OCRResult {
        // When Vision only reported the number on the right, read the full
        // row in both models. Never borrow a currency from a different row.
        if let index = PaymentAmountCheck.separateColumn(lines: result.lines, scores: result.lineConfidences) {
            let amount = result.lineBounds[index]
            let label = result.lineBounds[index - 1]
            guard amount.minX > 0.5, label.maxX < amount.minX else { return result }
            let row = CGRect(x: 0, y: amount.minY, width: 1, height: amount.height)
            guard let strip = Self.amountStrip(image, normalized: row) else { return result }
            let first = try amountReadings(strip, level: .accurate)
            let second = try amountReadings(strip, level: .fast)
            guard let match = PaymentAmountCheck.confirmedColumn(
                digits: result.lines[index], accurate: first, fast: second
            ) else { return result }
            var checked = result
            checked.lines[index] = match.line
            checked.lineConfidences[index] = min(result.lineConfidences[index], match.score)
            return checked
        }
        guard let index = PaymentAmountCheck.candidate(lines: result.lines, scores: result.lineConfidences),
              let focus = Self.amountStrip(image, normalized: result.lineBounds[index]) else { return result }
        let original = result.lines[index]
        for level in [VNRequestTextRecognitionLevel.accurate, .fast] {
            let readings = try amountReadings(focus, level: level)
            // A conflicting reading ends the check. A second recognition
            // model may help when the first had low confidence or no text.
            if readings.isEmpty { continue }
            guard readings.map(\.0).joined(separator: " ") == original else { return result }
            if let score = PaymentAmountCheck.corroboratedScore(original: original, fragments: readings) {
                var checked = result
                checked.lineConfidences[index] = score
                return checked
            }
        }
        return result
    }

    private func amountReadings(_ focus: CGImage, level: VNRequestTextRecognitionLevel) throws -> [(String, Float)] {
        try checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.customWords = ["SGD", "MYR", "RM"]
        try register(request)
        defer { unregister(request) }
        do {
            try VNImageRequestHandler(cgImage: focus, orientation: .up).perform([request])
        } catch {
            try checkCancellation()
            return []
        }
        try checkCancellation()
        let observations = (request.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        return observations.map { observation in
            guard let candidate = observation.topCandidates(1).first else { return ("", 0) }
            return (candidate.string, candidate.confidence)
        }
    }

    // Vision's bounding boxes use a bottom-left origin. Leave a small
    // border for glyphs and cap the temporary strip at 1,600 x 320 pixels.
    private static func amountStrip(_ image: CGImage, normalized: CGRect) -> CGImage? {
        let box = VNImageRectForNormalizedRect(normalized, image.width, image.height)
        let top = CGFloat(image.height) - box.maxY
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        let padded = CGRect(x: box.minX, y: top, width: box.width, height: box.height)
            .insetBy(dx: -box.height * 0.45, dy: -box.height * 0.30).integral.intersection(bounds)
        guard !padded.isEmpty, let strip = image.cropping(to: padded) else { return nil }
        let scale = min(3, 1_600 / padded.width, 320 / padded.height)
        let width = Int(padded.width * scale)
        let height = Int(padded.height * scale)
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.interpolationQuality = .high
        context.draw(strip, in: rect)
        // Some banks print the currency and amount in white on a dark bar.
        // Invert that strip for the second pass, preserving all glyphs.
        if let pixel = context.data?.assumingMemoryBound(to: UInt8.self),
           Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2]) < 3 * 128 {
            context.setBlendMode(.difference)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
        }
        guard let rendered = context.makeImage(),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return context.makeImage() }
        let pixels = UnsafeBufferPointer(start: bytes, count: height * context.bytesPerRow)
        guard let gap = PaymentAmountCheck.blankGap(
            in: pixels, width: width, height: height, stride: context.bytesPerRow
        ) else { return rendered }

        // Closing a very wide column gap lets the numeric model read the
        // currency and number together, without stretching either field.
        let tail = CGRect(x: CGFloat(gap.upperBound), y: 0,
                          width: CGFloat(width - gap.upperBound), height: CGFloat(height))
        guard let right = rendered.cropping(to: tail) else { return rendered }
        context.setBlendMode(.copy)
        context.draw(right, in: tail.offsetBy(dx: -CGFloat(gap.count), dy: 0))
        let compact = CGRect(x: 0, y: 0, width: CGFloat(width - gap.count), height: CGFloat(height))
        return context.makeImage()?.cropping(to: compact) ?? rendered
    }
}
