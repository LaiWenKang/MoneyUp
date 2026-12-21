import Foundation
import MoneyUpCore

/// Reserve an explicit first line for Shortcuts. The ordinary words path
/// must never receive a rejected bank message or a truncated status.
enum BankShortcut {
    static func isBankInput(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).first?
            .trimmingCharacters(in: .whitespaces).uppercased() == "BANK"
    }

    @MainActor
    static func read(_ text: String, now: Date, calendar: Calendar) -> ReceiptParseResult? {
        guard isBankInput(text), text.count < QuickLogTextPrefill.maximumCharacterCount else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).dropFirst().map(String.init)
        let result = ReceiptTextParser.analyze(fromLines: lines, now: now, calendar: calendar, prefersDayFirst: true)
        return result.bankReview == nil ? nil : result
    }
}

extension QuickLogEntryView {
    func applyBankEntryIfNeeded() {
        guard dismissAfterSave, model.canReviewSpending, let seed = bankEntrySeed, seed.kind == kind,
              sourceAccounts.contains(seed.account), let day = seed.row.captureDate(in: captureCalendar) else { return }
        // A bank description may include a private reference. Only a short
        // merchant-like name is eligible for learning or prefill.
        let name = seed.row.detail
        let safe = name.count <= 64 && name.contains(where: \.isLetter)
            && name.range(of: #"\d|[@:/#*]|(?i:\b(?:account|reference|otp|tac|balance|phone|id|uen)\b)"#,
                          options: .regularExpression) == nil
        let draft = TransactionDraft(
            kind: kind == .income ? .income : kind == .refund ? .refund : .expense,
            amount: abs(seed.row.amount), occurredAt: day,
            payee: safe && kind != .transfer ? name : nil, accountID: seed.account.id, source: .receipt
        )
        _ = apply(draft, preservesKind: true, suggestsLearnedCategory: kind != .transfer)
        selectDefaults()
        isShowingOptionalDetails = true
    }
}
