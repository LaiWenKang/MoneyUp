import Foundation

/// A separate read can support one weak amount line. It must never supply
/// missing digits, repair a digit, resolve conflicting currencies or rehabilitate
/// a weak status. The bank parser still validates the full original page.
enum PaymentAmountCheck {
    static func candidate(lines: [String], scores: [Float]) -> Int? {
        guard lines.count == scores.count, lines.count <= 100, scores.allSatisfy(\.isFinite) else { return nil }
        let weak = scores.indices.filter { scores[$0] < 0.5 }
        guard weak.count == 1, let index = weak.first, index > 0,
              ["amount in", "amount", "payment amount", "transaction amount", "transaction summary"]
                .contains(lines[index - 1].lowercased()),
              lines[index].range(
                of: #"^(?:SGD|MYR|RM|S\$) ?(?:[0-9]{1,3}(?:,[0-9]{3}){1,3}|[0-9]{1,12})\.[0-9]{2}$"#,
                options: .regularExpression
              ) != nil else { return nil }
        return index
    }

    static func corroboratedScore(original: String, fragments: [(String, Float)]) -> Float? {
        guard !fragments.isEmpty, fragments.count <= 2,
              fragments.allSatisfy({ !$0.0.isEmpty && (0.5...1).contains($0.1) }),
              original == fragments.map(\.0).joined(separator: " ") else { return nil }
        return fragments.map(\.1).min()
    }

    /// Find uninterrupted, uniform background between two far-apart fields.
    /// The input is the bounded, four-byte RGBA scratch buffer for one row.
    /// Leave a space around each field. Never skip a glyph, sign or separator.
    static func blankGap(
        in pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int, stride: Int
    ) -> Range<Int>? {
        guard (1...1_600).contains(width), (1...320).contains(height), width >= height * 6,
              stride >= 4 * width, stride <= pixels.count / height else { return nil }
        let middle = width / 2
        let reference = middle * 4
        func isBlank(_ x: Int) -> Bool {
            for y in 0..<height {
                let offset = y * stride + 4 * x
                for channel in 0..<4 where abs(Int(pixels[offset + channel]) - Int(pixels[reference + channel])) > 5 {
                    return false
                }
            }
            return true
        }
        guard isBlank(middle) else { return nil }
        var left = middle
        var right = middle
        while left > 0 && isBlank(left - 1) { left -= 1 }
        while right < width && isBlank(right) { right += 1 }
        guard left > 0, right < width, right - left >= width / 3 else { return nil }
        let margin = max(2, height / 4)
        guard right - left > 2 * margin else { return nil }
        return (left + margin)..<(right - margin)
    }

    /// A numeric-only row may have a currency in a distant left column.
    /// Consider only one explicit "Amount in" with strong original digits.
    /// Unknown currency text on that row or a weak status is a veto.
    static func separateColumn(lines: [String], scores: [Float]) -> Int? {
        guard lines.count == scores.count, lines.count <= 100,
              scores.allSatisfy({ (0.5...1).contains($0) }) else { return nil }
        let anchors = lines.indices.filter { lines[$0].lowercased() == "amount in" }
        guard anchors.count == 1, let anchor = anchors.first, anchor + 1 < lines.count,
              lines[anchor + 1].range(
                of: #"^(?:[0-9]{1,3}(?:,[0-9]{3}){1,3}|[0-9]{1,12})\.[0-9]{2}$"#,
                options: .regularExpression
              ) != nil else { return nil }
        return anchor + 1
    }

    static func confirmedColumn(
        digits: String, accurate: [(String, Float)], fast: [(String, Float)]
    ) -> (line: String, score: Float)? {
        let text = accurate.map(\.0).joined(separator: " ")
        guard ["SGD", "MYR", "RM", "S$"].contains(where: { text == $0 + " " + digits }),
              let a = corroboratedScore(original: text, fragments: accurate),
              let b = corroboratedScore(original: text, fragments: fast)
        else { return nil }
        return (text, min(a, b))
    }
}
