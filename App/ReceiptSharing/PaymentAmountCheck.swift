import Foundation

/// A separate read can support one weak amount line. It must never supply
/// missing text, repair a digit, resolve conflicting currencies or rehabilitate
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
}
