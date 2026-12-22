import Foundation
import MoneyUpCore

/// Intentionally no image, PDF, raw text, reference, account, balance or note.
struct SharedPayment: Identifiable, Codable, Equatable, Sendable {
    enum Problem: Error { case unsupported, status, amount, tooLarge, setup, unavailable, full }
    let id: UUID
    let money: Money
    let merchant: String?
    let dayKey: Int?
    let created: Date

    init(recognition: ReceiptRecognitionResult, now: Date, calendar: Calendar) throws {
        guard !recognition.requiresExplicitReview, recognition.lines.count <= 100,
              recognition.lines.reduce(0, { $0 + $1.utf8.count }) <= 12_000 else { throw Problem.tooLarge }
        guard let result = ReceiptTextParser.analyzeSharedPayment(
            fromLines: recognition.lines, now: now, calendar: calendar,
            ocrConfidence: recognition.meanConfidence, ocrLineConfidences: recognition.lineConfidences
        ) else { throw Problem.unsupported }
        switch result.bankReview {
        case .unconfirmed: throw Problem.status
        case .unclearAmount: throw Problem.amount
        case .merchantPayment, .checkTransfer: break
        case nil: throw Problem.unsupported
        }
        guard let currency = result.currencyEvidence.identifiedCurrency,
              result.currencyEvidence.permitsExplicitUse(in: currency),
              result.amountCandidates.count == 1, let amount = result.amountCandidates.first,
              amount > 0, let value = try? Money(amount, currency: currency) else { throw Problem.amount }
        money = value
        merchant = result.bankReview == .merchantPayment ? result.draft.payee : nil
        dayKey = result.dateCandidates.count == 1 ? result.dateCandidates.first.map {
            FinancialPeriodBoundary.dayKey(for: $0, calendar: calendar)
        } : nil
        created = now
        id = UUID()
    }

    func date(in calendar: Calendar) -> Date? {
        guard let dayKey else { return nil }
        let parts = DateComponents(year: dayKey / 10000, month: dayKey / 100 % 100, day: dayKey % 100, hour: 12)
        guard let date = calendar.date(from: parts),
              FinancialPeriodBoundary.dayKey(for: date, calendar: calendar) == dayKey else { return nil }
        return date
    }

    func canReview(at now: Date) -> Bool {
        guard ["MYR", "SGD"].contains(money.currency.value), money.amount > 0,
              (0..<(24 * 3600)).contains(now.timeIntervalSince(created)),
              (merchant?.count ?? 0) <= 64 else { return false }
        return true
    }

    func resembles(_ other: Self) -> Bool {
        id != other.id && merchant == other.merchant && money == other.money && dayKey == other.dayKey
    }
}
