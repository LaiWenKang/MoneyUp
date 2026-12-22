/// Ephemeral output from the on-device Vision pass.
///
/// OCR text and confidence are never persisted. Keeping the aggregate quality
/// beside the lines lets the pure receipt parser lower the confidence of every
/// proposed field when Vision itself was uncertain.
struct ReceiptRecognitionResult: Equatable, Sendable,
    ExpressibleByArrayLiteral {
    let lines: [String]
    let meanConfidence: Float?
    /// Conservative Vision confidence for each line in `lines`.
    ///
    /// A field candidate must use its own line's quality instead of allowing
    /// unrelated high-confidence header text to raise a weak amount or date.
    /// `nil` preserves compatibility with injected recognizers that only
    /// provide document-wide quality.
    let lineConfidences: [Float]?
    let requiresExplicitReview: Bool

    init(
        lines: [String],
        meanConfidence: Float? = nil,
        lineConfidences: [Float]? = nil,
        requiresExplicitReview: Bool = false
    ) {
        self.lines = lines
        self.requiresExplicitReview = requiresExplicitReview
        self.meanConfidence = meanConfidence
        self.lineConfidences = lineConfidences?.count == lines.count
            ? lineConfidences : nil
    }

    init(arrayLiteral elements: String...) {
        self.init(lines: elements)
    }
}
