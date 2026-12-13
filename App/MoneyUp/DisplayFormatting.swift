import Foundation
import MoneyUpCore
import SwiftUI

let maximumMoneyAmountTextByteCount = 128

@MainActor
final class MoneyFormatterCache {
    static let shared = MoneyFormatterCache()
    private var formatters: [String: NumberFormatter] = [:]

    /// - Parameter notation: `.code` renders the ISO code in the locale's own
    ///   currency position, which is how an ambiguous symbol is disambiguated
    ///   without hand-assembling a string the locale would place differently.
    func currencyFormatter(
        for currency: CurrencyCode,
        locale: Locale,
        notation: MoneyCurrencyNotation
    ) -> NumberFormatter {
        let key = "\(locale.identifier)|\(currency.value)|\(notation)"
        if let formatter = formatters[key] { return formatter }

        let formatter = NumberFormatter()
        formatter.numberStyle = notation == .code ? .currencyISOCode : .currency
        formatter.currencyCode = currency.value
        formatter.locale = locale
        formatter.minimumFractionDigits = currency.minorUnits <= 3
            ? currency.minorUnits
            : 0
        formatter.maximumFractionDigits = currency.minorUnits
        formatters[key] = formatter
        return formatter
    }
}

@MainActor
func formattedMoney(_ money: Money) -> String {
    MoneyAmountPrivacy.protected(
        unprotectedFormattedMoney(
            money,
            notation: MoneyDisplayPolicy.notation(for: money.currency)
        )
    )
}

/// VoiceOver should announce the privacy state instead of reading five star
/// characters. Call sites that provide a custom accessibility value use this
/// alongside the visually masked `formattedMoney(_:)` result.
@MainActor
func accessibleFormattedMoney(_ money: Money) -> String {
    guard !MoneyAmountPrivacy.hidesAmounts else {
        return AppLocalization.string("privacy.hidden_amount")
    }
    return unprotectedFormattedMoney(
        money,
        notation: MoneyDisplayPolicy.notation(for: money.currency)
    )
}

@MainActor
private func unprotectedFormattedMoney(
    _ money: Money,
    notation: MoneyCurrencyNotation
) -> String {
    let formatter = MoneyFormatterCache.shared.currencyFormatter(
        for: money.currency,
        locale: .current,
        notation: notation
    )
    return formatter.string(from: NSDecimalNumber(decimal: money.amount))
        ?? "\(money.currency.value) \(NSDecimalNumber(decimal: money.amount).stringValue)"
}

/// An amount written with its ISO code regardless of the book-wide rule.
///
/// Used where an amount is read outside the surface that establishes its
/// currency — a foreign-currency line, an exchange-rate row, or an input field
/// whose value is about to be committed to a specific account.
/// The exact amount for a notification the user chose to show details in.
/// Reminders are generic by default, so this bypasses the in-app mask only
/// after that explicit choice, and names the currency by code on the Lock Screen.
@MainActor
func formattedMoneyForNotification(_ money: Money) -> String {
    unprotectedFormattedMoney(money, notation: .code)
}

@MainActor
func formattedMoneyWithCurrencyCode(_ money: Money) -> String {
    MoneyAmountPrivacy.protected(
        unprotectedFormattedMoney(money, notation: .code)
    )
}

/// Formats a fraction such as `0.32` as a locale-aware percentage.
func formattedPercent(_ value: Decimal, fractionDigits: Int = 0) -> String {
    let number = NSDecimalNumber(decimal: value).doubleValue
    return number.formatted(
        .percent.precision(.fractionLength(0...max(0, fractionDigits)))
    )
}

func decimalAmount(from text: String, locale: Locale = .current) -> Decimal? {
    writtenAmount(from: text, locale: locale)?.value
}

/// An amount for a field that posts in `currency`. Text written past the
/// currency's minor units is refused rather than read at a smaller scale:
/// "25.000" in an IDR, JPY or VND account means twenty-five thousand, and
/// reading it as 25 silently saved a thousandth of the amount.
func moneyAmount(
    from text: String,
    currency: CurrencyCode?,
    locale: Locale = .current
) -> Decimal? {
    guard let written = writtenAmount(from: text, locale: locale) else { return nil }
    guard let currency else { return written.value }
    return written.fractionDigits <= currency.minorUnits ? written.value : nil
}

/// A typed amount and the number of fraction digits it was written with.
struct WrittenAmount: Equatable {
    let value: Decimal
    let fractionDigits: Int
}

func writtenAmount(from text: String, locale: Locale = .current) -> WrittenAmount? {
    // Decimal has 38 significant digits. The larger byte allowance leaves
    // room for a sign, separator, and pasted whitespace while keeping regex
    // and Foundation parsing work bounded on every amount field.
    guard text.utf8.count <= maximumMoneyAmountTextByteCount else {
        return nil
    }
    let written = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !written.isEmpty else { return nil }
    let trimmed = ungroupedAmountText(written, locale: locale) ?? written

    let localSeparator = locale.decimalSeparator ?? "."
    let escapedLocal = NSRegularExpression.escapedPattern(for: localSeparator)
    let separatorPattern = localSeparator == "." ? "\\." : "(?:\(escapedLocal)|\\.)"
    // A leading separator (".5", ",5") is a fraction of one: nothing else reads it.
    let pattern = "^[+-]?(?:[0-9]+(?:\(separatorPattern)[0-9]+)?|\(separatorPattern)[0-9]+)$"
    guard trimmed.range(of: pattern, options: .regularExpression) != nil else {
        return nil
    }
    let unsigned = trimmed.drop { $0 == "+" || $0 == "-" }
    let trailingDigits = unsigned.reversed().prefix { $0.isASCII && $0.isNumber }.count
    let fractionDigits = trailingDigits == unsigned.count ? 0 : trailingDigits
    // Where "." groups thousands, "1.000" may be one or a thousand; never guess.
    if fractionDigits == 3, trimmed.contains("."),
       localSeparator != ".", locale.groupingSeparator == "." {
        return nil
    }
    var normalized = localSeparator == "."
        ? trimmed
        : trimmed.replacingOccurrences(of: localSeparator, with: ".")
    let sign = normalized.first.map { "+-".contains($0) } == true ? String(normalized.prefix(1)) : ""
    if normalized.dropFirst(sign.count).hasPrefix(".") {
        normalized = sign + "0" + String(normalized.dropFirst(sign.count))
    }
    return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
        .map { WrittenAmount(value: $0, fractionDigits: fractionDigits) }
}

/// The amount without its thousands separators, when it is written with them
/// and has only one reading in `locale`: a decimal part ("1,234.50" in
/// English, "1.234,50" in German) or two or more groups ("1,234,567"). One
/// group alone ("1,234", "1.000") could be a decimal elsewhere and is left as
/// written, which the caller refuses. Groups are of three digits; a space
/// stands for the narrow or no-break space a locale groups with.
func ungroupedAmountText(_ text: String, locale: Locale) -> String? {
    let decimal = locale.decimalSeparator ?? "."
    guard let grouping = locale.groupingSeparator, !grouping.isEmpty, grouping != decimal else {
        return nil
    }
    let groupPattern = [" ", "\u{00A0}", "\u{202F}"].contains(grouping)
        ? "[ \\u00A0\\u202F]"
        : NSRegularExpression.escapedPattern(for: grouping)
    let decimalPattern = NSRegularExpression.escapedPattern(for: decimal)
    let pattern = "^[+-]?[0-9]{1,3}(?:\(groupPattern)[0-9]{3})+(?:\(decimalPattern)[0-9]+)?$"
    guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
    let ungrouped = text.replacingOccurrences(of: groupPattern, with: "", options: .regularExpression)
    let groupCount = text.count - ungrouped.count
    guard ungrouped.contains(decimal) || groupCount >= 2 else { return nil }
    return ungrouped
}

/// True while `text` is a prefix of an amount rather than an amount:
/// "12." before its cents, or "0.0" on the way to "0.05". A field being
/// typed into shows no error for these; leaving it or saving still does.
func isIncompleteAmount(_ text: String, locale: Locale = .current) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let last = trimmed.last else { return false }
    if Set((locale.decimalSeparator ?? ".") + ".").contains(last) {
        let head = String(trimmed.dropLast())
        // "." alone, or after a sign, is the start of ".5".
        if head.isEmpty || head == "+" || head == "-" { return true }
        return writtenAmount(from: head, locale: locale) != nil
    }
    return writtenAmount(from: trimmed, locale: locale)?.value == .zero
}

/// Why typed text cannot be saved as an amount yet. Every field that posts
/// money (Log and the transaction editor) refuses the same text for the same
/// reason, worded by the matching `MoneyError`, so a dimmed Save always has a
/// visible cause beside the field.
enum MoneyInputIssue: Equatable {
    case invalid
    case precision(CurrencyCode)
    case tooLarge

    /// - Parameters:
    ///   - isEditing: the field has focus, so a prefix such as "12." or "0.0"
    ///     is still being typed and is not an error yet.
    ///   - preservedAmounts: amounts already stored on the entry being edited.
    ///     An untouched legacy value is kept as it is, even past today's limits.
    static func of(
        _ text: String,
        currency: CurrencyCode?,
        isEditing: Bool = false,
        preservedAmounts: [Decimal] = [],
        locale: Locale = .current
    ) -> MoneyInputIssue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isEditing, isIncompleteAmount(trimmed, locale: locale) { return nil }
        guard let written = writtenAmount(from: trimmed, locale: locale), written.value > .zero else {
            return .invalid
        }
        guard !preservedAmounts.contains(written.value), let currency else { return nil }
        // "25.000" in a JPY or IDR account is never read as 25.
        guard written.fractionDigits <= currency.minorUnits else { return .precision(currency) }
        do {
            try MonetaryInputPolicy.validate(written.value, currency: currency)
            return nil
        } catch let error as MoneyError {
            switch error {
            case .exceedsNewWriteMaximum: return .tooLarge
            case .unsupportedPrecision: return .precision(currency)
            case .notANumber, .currencyMismatch: return .invalid
            }
        } catch {
            return .invalid
        }
    }

    var message: String {
        let error: MoneyError = switch self {
        case .invalid: .notANumber
        case let .precision(currency): .unsupportedPrecision(currency: currency)
        case .tooLarge: .exceedsNewWriteMaximum(maximum: MonetaryInputPolicy.maximumAbsoluteNewWrite)
        }
        return error.errorDescription ?? AppLocalization.string("error.invalid_amount")
    }
}

/// The amount as a field shows it for editing: every significant digit,
/// ASCII digits, no grouping, the locale's decimal separator, and no trailing
/// fraction zeros. `writtenAmount` reads it back to exactly `value`.
///
/// Never routed through `NumberFormatter`: it formats through `Double` and
/// kept about 15 significant digits, so an untouched "99999999999999.99"
/// came back as "100000000000000" and an edit with only a new note saved a
/// different amount. Native-digit locales (ar_SA, fa_IR) also came back in
/// digits the amount fields never read.
func editableAmount(_ value: Decimal, locale: Locale = .current) -> String {
    let plain = plainDecimalText(value)
    let separator = locale.decimalSeparator ?? "."
    return separator == "." ? plain : plain.replacingOccurrences(of: ".", with: separator)
}

/// `value` in fixed notation with "." as the separator, e.g. "-1234.5".
/// `Decimal.description` is exact (no binary floating point) and fixed-point
/// on Apple and swift-corelibs Foundation; this normalizes it so the result
/// never depends on how the Decimal was built: no trailing fraction zeros,
/// no "-0", and "" for NaN rather than text a field would misread.
func plainDecimalText(_ value: Decimal) -> String {
    guard value.isFinite else { return "" }
    if value.isZero { return "0" }
    var text = value.description
    if text.contains(".") {
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
    }
    return text == "-0" ? "0" : text
}

func displayMoney(
    for entry: JournalEntry,
    accountsByID: [UUID: LedgerAccount]
) -> Money? {
    try? categoryDisplayMoney(for: entry, accountsByID: accountsByID)
}

private enum TransactionDisplayError: Error {
    case mixedCategoryCurrencies
}

/// Split transactions are one consumer event. Sum every category leg with
/// checked decimal arithmetic instead of displaying whichever posting happens
/// to appear first.
private func categoryDisplayMoney(
    for entry: JournalEntry,
    accountsByID: [UUID: LedgerAccount]
) throws -> Money? {
    let categoryKind: LedgerAccountKind
    switch entry.kind {
    case .expense: categoryKind = .expense
    case .income: categoryKind = .income
    case .transfer, .adjustment, .investment: return nil
    }

    var currency: CurrencyCode?
    var total = Decimal.zero
    for posting in entry.postings where accountsByID[posting.accountID]?.kind == categoryKind {
        if let currency, currency != posting.money.currency {
            throw TransactionDisplayError.mixedCategoryCurrencies
        }
        currency = posting.money.currency
        total = try CheckedDecimal.adding(total, posting.money.amount)
    }
    guard let currency else { return nil }
    let signedTotal = entry.kind == .income
        ? try CheckedDecimal.subtracting(.zero, total)
        : total
    return try Money(signedTotal, currency: currency)
}

enum TransactionDisplayAmountRole: Equatable {
    case expense
    case income
    case refund
    case outgoing
    case incoming
    case change
}

struct TransactionDisplayAmount: Equatable {
    let money: Money
    let role: TransactionDisplayAmountRole
}

/// Produces only user-facing financial legs. System trading, equity, and
/// gain/loss postings remain available in transaction details but never crowd
/// a compact row or make a cross-currency transfer look like one invented sum.
func transactionDisplayAmountsResult(
    for entry: JournalEntry,
    accountsByID: [UUID: LedgerAccount],
    isRefund: Bool = false
) -> DerivedValue<[TransactionDisplayAmount]> {
    do {
        switch entry.kind {
        case .expense:
            guard let money = try categoryDisplayMoney(
                for: entry,
                accountsByID: accountsByID
            ) else { return unavailableTransactionAmounts() }
            return .available([
                TransactionDisplayAmount(
                    money: isRefund ? money.negated : money,
                    role: isRefund ? .refund : .expense
                )
            ])
        case .income:
            guard let money = try categoryDisplayMoney(
                for: entry,
                accountsByID: accountsByID
            ) else { return unavailableTransactionAmounts() }
            return .available([
                TransactionDisplayAmount(money: money, role: .income)
            ])
        case .transfer:
            let amounts: [TransactionDisplayAmount] = entry.postings.compactMap {
                posting -> TransactionDisplayAmount? in
                guard let account = accountsByID[posting.accountID],
                      account.systemRole == nil,
                      account.kind == .asset || account.kind == .liability else {
                    return nil
                }
                return TransactionDisplayAmount(
                    money: posting.money.amount < .zero
                        ? posting.money.negated
                        : posting.money,
                    role: posting.money.amount < .zero ? .outgoing : .incoming
                )
            }
            guard amounts.count >= 2 else {
                return unavailableTransactionAmounts()
            }
            return .available(amounts)
        case .adjustment:
            guard let posting = entry.postings.first(where: { posting in
                guard let account = accountsByID[posting.accountID] else { return false }
                return account.systemRole == nil
                    && (account.kind == .asset || account.kind == .liability)
            }), let account = accountsByID[posting.accountID] else {
                return unavailableTransactionAmounts()
            }
            return .available([
                TransactionDisplayAmount(
                    money: account.kind == .liability
                        ? posting.money.negated
                        : posting.money,
                    role: .change
                )
            ])
        case .investment:
            let amounts: [TransactionDisplayAmount] = entry.postings.compactMap {
                posting -> TransactionDisplayAmount? in
                guard let account = accountsByID[posting.accountID],
                      account.systemRole == nil,
                      account.kind == .asset || account.kind == .liability else {
                    return nil
                }
                return TransactionDisplayAmount(money: posting.money, role: .change)
            }
            guard !amounts.isEmpty else {
                return unavailableTransactionAmounts()
            }
            return .available(amounts)
        }
    } catch {
        DerivedValueDiagnostics.record(
            .amountCalculationFailed,
            operation: "transaction-row-amounts",
            error: error
        )
        return .unavailable(.amountCalculationFailed)
    }
}

private func unavailableTransactionAmounts() -> DerivedValue<[TransactionDisplayAmount]> {
    DerivedValueDiagnostics.record(
        .amountCalculationFailed,
        operation: "transaction-row-amounts"
    )
    return .unavailable(.amountCalculationFailed)
}

@MainActor
func formattedTransactionAmount(_ amount: TransactionDisplayAmount) -> String {
    guard !MoneyAmountPrivacy.hidesAmounts else {
        return MoneyAmountPrivacy.placeholder
    }
    let absoluteMoney = amount.money.amount < .zero ? amount.money.negated : amount.money
    let value = formattedMoney(absoluteMoney)
    switch amount.role {
    case .outgoing:
        return "−\(value)"
    case .incoming:
        return "+\(value)"
    case .change:
        return amount.money.amount < .zero ? "−\(value)" : "+\(value)"
    case .expense, .income, .refund:
        return value
    }
}

@MainActor
func accessibleFormattedTransactionAmount(
    _ amount: TransactionDisplayAmount
) -> String {
    guard !MoneyAmountPrivacy.hidesAmounts else {
        return AppLocalization.string("privacy.hidden_amount")
    }
    return formattedTransactionAmount(amount)
}

extension FinancialAccountType {
    var localizedTitle: LocalizedStringKey {
        switch self {
        case .cash: "account.type.cash"
        case .bank: "account.type.bank"
        case .eWallet: "account.type.e_wallet"
        case .restrictedAllowance: "account.type.restricted_allowance"
        case .creditCard: "account.type.credit_card"
        case .loan: "account.type.loan"
        case .brokerage: "account.type.brokerage"
        case .investment: "account.type.investment"
        case .other: "account.type.other"
        }
    }

    var systemImage: String {
        switch self {
        case .cash: "banknote"
        case .bank: "building.columns"
        case .eWallet: "iphone"
        case .restrictedAllowance: "giftcard.fill"
        case .creditCard: "creditcard"
        case .loan: "calendar.badge.exclamationmark"
        case .brokerage, .investment: "chart.line.uptrend.xyaxis"
        case .other: "wallet.bifold"
        }
    }
}

extension ReportPeriod {
    var localizedTitle: LocalizedStringKey {
        switch self {
        case .thisMonth: "period.this_month"
        case .lastMonth: "period.last_month"
        case .threeMonths: "period.three_months"
        case .sixMonths: "period.six_months"
        case .twelveMonths: "period.twelve_months"
        case .yearToDate: "period.year_to_date"
        }
    }
}
