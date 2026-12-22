import Foundation
import MoneyUpCore

/// A failed read is not an empty inbox. If removing a saved or discarded
/// draft fails, keep it out of every review until the deletion is retried.
struct PaymentInboxState {
    private(set) var items: [SharedPayment] = []
    private(set) var failed = false
    private(set) var pendingRemovals = Set<UUID>()

    mutating func loaded(_ payments: [SharedPayment]) {
        items = payments.filter { !pendingRemovals.contains($0.id) }
        failed = false
    }

    mutating func unavailable() {
        items = []
        failed = true
    }

    mutating func beginRemoval(_ id: UUID) {
        items.removeAll { $0.id == id }
        pendingRemovals.insert(id)
    }

    mutating func removed(_ id: UUID) {
        pendingRemovals.remove(id)
    }

    mutating func cover() {
        // Retain only opaque cleanup tokens across lock and background.
        items = []
        failed = false
    }
}

/// Advisory only. Never choose between accounts, change the currency,
/// learn from personal transfers, or turn a match into a posted expense.
struct PaymentHistoryHint: Equatable {
    let suggestedAccount: UUID?
    let possibleRepeat: Bool
    static let none = Self(suggestedAccount: nil, possibleRepeat: false)

    static func read(
        payment: SharedPayment, eligible: Set<UUID>, entries: [JournalEntry],
        calendar: Calendar, now: Date, allowsSuggestions: Bool
    ) -> Self {
        guard payment.canReview(at: now), let merchant = payment.merchant,
              !eligible.isEmpty else { return .none }
        let name = normalized(merchant)
        guard !name.isEmpty else { return .none }
        let paymentDay = payment.dayKey ?? FinancialPeriodBoundary.dayKey(for: payment.created, calendar: calendar)
        var history = Set<UUID>()
        var matches = Set<UUID>()
        var repeatFound = false
        for entry in entries.prefix(200) {
            guard entry.kind == .expense, entry.postings.count == 2,
                  let payee = entry.payee, normalized(payee) == name,
                  let debit = entry.postings.first(where: { $0.money.amount < 0 }),
                  debit.money.currency == payment.money.currency,
                  eligible.contains(debit.accountID) else { continue }
            let date = entry.originContext.attributedDate(in: calendar) ?? entry.occurredAt
            let day = FinancialPeriodBoundary.dayKey(for: date, calendar: calendar)
            if day == paymentDay, debit.money == payment.money.negated { repeatFound = true }
            if allowsSuggestions, day <= paymentDay, now.timeIntervalSince(date) < 90 * 86_400 {
                history.insert(debit.accountID)
                matches.insert(entry.id)
            }
        }
        let recommendation = !repeatFound && matches.count >= 2 && history.count == 1 ? history.first : nil
        return Self(suggestedAccount: recommendation, possibleRepeat: repeatFound)
    }

    private static func normalized(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }
}
