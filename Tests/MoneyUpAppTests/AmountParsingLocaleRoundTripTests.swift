import Foundation
import MoneyUpCore
@testable import MoneyUp
import XCTest

/// 0.7.4 release risk: amount text is written by `editableAmount` and read
/// back by `writtenAmount` in every amount field. Each case injects its
/// Locale explicitly, so the runner's own region and language never matter.
/// Fictional amounts only.
final class AmountParsingLocaleRoundTripTests: XCTestCase {
    /// Locales the release is checked against, with the decimal separator
    /// each one is expected to carry in the OS locale data.
    private let locales: [(identifier: String, decimal: String)] = [
        ("en_US", "."), ("en_GB", "."), ("de_DE", ","), ("fr_FR", ","),
        ("en_IN", "."), ("ja_JP", "."), ("ms_MY", "."), ("zh_Hans_SG", ".")
    ]

    /// Amounts with at most 15 significant digits, up to the new-write
    /// maximum, at the scales MoneyUp posts (0, 2, 3 and 8 minor units).
    private let roundTripAmounts = [
        "0.5", "0.01", "0.99", "1", "1.1", "12.34", "100", "1000", "1234.5",
        "999999.99", "1234567.89", "9999999999999.99", "999999999999999",
        "0.001", "1234.567", "0.00000001", "1.12345678",
        "-0.5", "-0.01", "-1234.56", "-999999999999999"
    ]

    private func exact(_ text: String) throws -> Decimal {
        try XCTUnwrap(Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), text)
    }

    private func written(_ text: String, _ identifier: String) -> Decimal? {
        writtenAmount(from: text, locale: Locale(identifier: identifier))?.value
    }

    func testLocaleDataMatchesTheSeparatorsTheseTestsAssume() {
        for (identifier, decimal) in locales {
            let locale = Locale(identifier: identifier)
            XCTAssertEqual(locale.decimalSeparator, decimal, identifier)
            XCTAssertNotEqual(locale.groupingSeparator, locale.decimalSeparator, identifier)
        }
        let frenchGroup = Locale(identifier: "fr_FR").groupingSeparator ?? ""
        XCTAssertTrue([" ", "\u{00A0}", "\u{202F}"].contains(frenchGroup), "fr_FR groups with a space")
        XCTAssertEqual(Locale(identifier: "de_DE").groupingSeparator, ".")
    }

    /// parse(format(x)) == x for every amount in every locale, at the
    /// fraction-digit count the amount was written with.
    func testEditableAmountReadsBackExactlyInEveryLocale() throws {
        for (identifier, decimal) in locales {
            let locale = Locale(identifier: identifier)
            for text in roundTripAmounts {
                let value = try exact(text)
                let shown = editableAmount(value, locale: locale)
                let context = "\(identifier) \(text) shown as \(shown)"
                XCTAssertEqual(writtenAmount(from: shown, locale: locale)?.value, value, context)
                XCTAssertEqual(decimalAmount(from: shown, locale: locale), value, context)
                XCTAssertFalse(shown.contains(decimal == "." ? "," : "."), "no foreign separator: \(context)")
            }
        }
    }

    /// The field posts in a currency: an amount at that currency's scale reads
    /// back through `moneyAmount` and raises no input issue when positive.
    func testEditableAmountReadsBackAtEachCurrencyScale() throws {
        let cases: [(String, [String])] = [
            ("USD", ["0.01", "0.5", "12.34", "1234567.89", "9999999999999.99", "999999999999999"]),
            ("JPY", ["1", "1000", "999999999999999"]),
            ("KWD", ["0.001", "1234.567"]),
            ("BTC", ["0.00000001", "1.12345678"])
        ]
        for (code, amounts) in cases {
            let currency = try CurrencyCode(code)
            for (identifier, _) in locales {
                let locale = Locale(identifier: identifier)
                for text in amounts {
                    let value = try exact(text)
                    let shown = editableAmount(value, locale: locale)
                    let context = "\(identifier) \(code) \(text) shown as \(shown)"
                    XCTAssertEqual(moneyAmount(from: shown, currency: currency, locale: locale), value, context)
                    XCTAssertNil(MoneyInputIssue.of(shown, currency: currency, locale: locale), context)
                }
            }
        }
    }

    /// Thousands separators with only one reading are read; with the other
    /// convention's separators the text is refused, never misread.
    func testGroupedAmountsReadOnlyInTheirOwnConvention() throws {
        let dotDecimal = ["en_US", "en_GB", "en_IN", "ja_JP", "ms_MY", "zh_Hans_SG"]
        for identifier in dotDecimal {
            XCTAssertEqual(written("1,234.5", identifier), try exact("1234.5"), identifier)
            XCTAssertEqual(written("-1,234.5", identifier), try exact("-1234.5"), identifier)
            XCTAssertEqual(written("1,234,567.89", identifier), try exact("1234567.89"), identifier)
            XCTAssertNil(written("1.234,5", identifier), identifier)
            XCTAssertNil(written("1,234", identifier), "one group alone is ambiguous: \(identifier)")
        }
        XCTAssertEqual(written("1.234,5", "de_DE"), try exact("1234.5"))
        XCTAssertEqual(written("-1.234,5", "de_DE"), try exact("-1234.5"))
        XCTAssertEqual(written("1.234.567,89", "de_DE"), try exact("1234567.89"))
        XCTAssertNil(written("1,234.5", "de_DE"))
        XCTAssertNil(written("1.234", "de_DE"), "a three-digit tail after '.' may be a thousand")

        let frenchGroup = try XCTUnwrap(Locale(identifier: "fr_FR").groupingSeparator)
        XCTAssertEqual(written("1\(frenchGroup)234,5", "fr_FR"), try exact("1234.5"))
        XCTAssertEqual(written("1 234,5", "fr_FR"), try exact("1234.5"), "a typed space groups too")
        XCTAssertNil(written("1.234,5", "fr_FR"))
        XCTAssertNil(written("1,234.5", "fr_FR"))
    }

    /// '.5', ',5' and '0.5' are half of one wherever that is their only
    /// reading; ',5' is refused where ',' only groups thousands.
    func testLeadingSeparatorAndZeroFormsAreAFractionOfOne() throws {
        let half = try exact("0.5")
        for (identifier, decimal) in locales {
            XCTAssertEqual(written(".5", identifier), half, identifier)
            XCTAssertEqual(written("0.5", identifier), half, identifier)
            XCTAssertEqual(written("-.5", identifier), -half, identifier)
            XCTAssertEqual(written("+.5", identifier), half, identifier)
            if decimal == "," {
                XCTAssertEqual(written(",5", identifier), half, identifier)
                XCTAssertEqual(written("0,5", identifier), half, identifier)
                XCTAssertEqual(written("-,5", identifier), -half, identifier)
            } else {
                XCTAssertNil(written(",5", identifier), identifier)
                XCTAssertNil(written("0,5", identifier), identifier)
            }
        }
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(writtenAmount(from: ".5", locale: us), WrittenAmount(value: half, fractionDigits: 1))
        XCTAssertEqual(writtenAmount(from: "0.50", locale: us), WrittenAmount(value: half, fractionDigits: 2))
        XCTAssertNil(written(".500", "de_DE"), "'.500' may be five hundred where '.' groups")
        XCTAssertNil(written(".", "en_US"))
        XCTAssertNil(written("5.", "en_US"))
    }

    /// The exact cents boundary: two decimals post in USD, a third is refused
    /// rather than rounded, and zero-decimal currencies refuse any fraction.
    func testCentsBoundaryIsExact() throws {
        let usd = try CurrencyCode("USD"), jpy = try CurrencyCode("JPY")
        let us = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE")
        XCTAssertEqual(moneyAmount(from: "0.01", currency: usd, locale: us), try exact("0.01"))
        XCTAssertEqual(moneyAmount(from: "0,01", currency: usd, locale: de), try exact("0.01"))
        XCTAssertEqual(moneyAmount(from: "0.10", currency: usd, locale: us), try exact("0.1"))
        XCTAssertNil(moneyAmount(from: "0.001", currency: usd, locale: us))
        XCTAssertNil(moneyAmount(from: "0.005", currency: usd, locale: us))
        XCTAssertNil(moneyAmount(from: "0.019", currency: usd, locale: us))
        XCTAssertNil(moneyAmount(from: "1.5", currency: jpy, locale: us))
        XCTAssertNil(MoneyInputIssue.of("0.01", currency: usd, locale: us))
        XCTAssertEqual(MoneyInputIssue.of("0.001", currency: usd, locale: us), .precision(usd))
        XCTAssertEqual(MoneyInputIssue.of("0.00", currency: usd, locale: us), .invalid)
        XCTAssertEqual(MoneyInputIssue.of("-0.01", currency: usd, locale: us), .invalid)
    }

    /// Large values: the new-write maximum is accepted exactly, one unit or
    /// one cent above it is too large, and long text is refused outright.
    func testLargeValuesStopExactlyAtTheNewWriteMaximum() throws {
        let usd = try CurrencyCode("USD")
        let us = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE")
        XCTAssertEqual(MonetaryInputPolicy.maximumAbsoluteNewWrite, try exact("999999999999999"))
        XCTAssertNil(MoneyInputIssue.of("999999999999999", currency: usd, locale: us))
        XCTAssertNil(MoneyInputIssue.of("999,999,999,999,999.00", currency: usd, locale: us))
        XCTAssertNil(MoneyInputIssue.of("999.999.999.999.999,00", currency: usd, locale: de))
        XCTAssertEqual(MoneyInputIssue.of("999999999999999.01", currency: usd, locale: us), .tooLarge)
        XCTAssertEqual(MoneyInputIssue.of("1000000000000000", currency: usd, locale: us), .tooLarge)
        XCTAssertEqual(written("999,999,999,999,999.99", "en_US"), try exact("999999999999999.99"))
        XCTAssertEqual(written("-999.999.999.999.999,99", "de_DE"), try exact("-999999999999999.99"))
        XCTAssertNil(written(String(repeating: "9", count: maximumMoneyAmountTextByteCount + 1), "en_US"))
    }

    /// Amounts under the new-write maximum may carry 16 to 23 significant
    /// digits at two or eight minor units. Editing must show them exactly,
    /// or an untouched field saves a different amount.
    func testEditableAmountKeepsEverySignificantDigitAllowedByTheMaximum() throws {
        let cases = ["99999999999999.99", "999999999999998.99", "12345678.12345678"]
        for (identifier, _) in locales {
            let locale = Locale(identifier: identifier)
            for text in cases {
                let value = try exact(text)
                let shown = editableAmount(value, locale: locale)
                XCTAssertEqual(writtenAmount(from: shown, locale: locale)?.value, value, "\(identifier) \(text) shown as \(shown)")
            }
        }
    }

    /// Lakh grouping ("1,23,456.50") is refused rather than misread: the
    /// documented rule reads groups of three only. Pinned so a change to
    /// that rule is deliberate.
    func testIndianLakhGroupingIsRefusedNotMisread() throws {
        XCTAssertNil(written("1,23,456.50", "en_IN"))
        XCTAssertNil(written("12,34,567", "en_IN"))
        XCTAssertEqual(written("123,456.50", "en_IN"), try exact("123456.5"))
        XCTAssertEqual(written("123456.50", "en_IN"), try exact("123456.5"))
    }

    // MARK: 0.7.5 editableAmount exactness

    /// The edit text is fixed notation at every bound MonetaryInputPolicy
    /// allows: never "1E+14", never "-0", never a rounded neighbour.
    func testEditableAmountIsPlainFixedNotationAtEveryBound() throws {
        let posix = Locale(identifier: "en_US_POSIX")
        func fixed(_ text: String) -> Decimal { Decimal(string: text, locale: posix) ?? .nan }
        let pattern = "^-?[0-9]+(\\.[0-9]+)?$"
        let cases: [(Decimal, String)] = [
            (.zero, "0"),
            (fixed("-0"), "0"),
            (Decimal(sign: .minus, exponent: 0, significand: 0), "0"),
            (fixed("0.00000001"), "0.00000001"),
            (fixed("12345678.12345678"), "12345678.12345678"),
            (fixed("99999999999999.99"), "99999999999999.99"),
            (fixed("999999999999998.99"), "999999999999998.99"),
            (MonetaryInputPolicy.maximumAbsoluteNewWrite, "999999999999999"),
            (-MonetaryInputPolicy.maximumAbsoluteNewWrite, "-999999999999999"),
            (fixed("-99999999999999.99"), "-99999999999999.99"),
            (fixed("-0.01"), "-0.01"),
            // Trailing fraction zeros are dropped however the Decimal was built.
            (Decimal(sign: .plus, exponent: -2, significand: 150), "1.5"),
            (Decimal(sign: .plus, exponent: -8, significand: 100_000_000), "1"),
            (Decimal(sign: .plus, exponent: 2, significand: 25), "2500"),
            (Decimal(sign: .plus, exponent: -20, significand: 1), "0.00000000000000000001"),
            (Decimal(sign: .plus, exponent: 20, significand: 1), "100000000000000000000")
        ]
        for (value, expected) in cases {
            let shown = editableAmount(value, locale: posix)
            XCTAssertEqual(shown, expected, "\(value)")
            XCTAssertNotNil(shown.range(of: pattern, options: .regularExpression), shown)
            XCTAssertFalse(shown.lowercased().contains("e"), "no scientific notation: \(shown)")
            XCTAssertNotEqual(shown, "-0")
        }
        XCTAssertEqual(editableAmount(.nan, locale: posix), "", "NaN never becomes text a field reads")
    }

    /// The most significant amount each scale allows (0, 2, 3 and 8 minor
    /// units), positive and negative, reads back exactly in every locale.
    func testEditableAmountReadsBackAtZeroTwoThreeAndEightMinorUnits() throws {
        let cases: [(String, [String])] = [
            ("JPY", ["999999999999999", "1"]),
            ("USD", ["99999999999999.99", "999999999999998.99", "0.01"]),
            ("KWD", ["999999999999.999", "0.001"]),
            ("BTC", ["9999999.99999999", "12345678.12345678", "0.00000001"])
        ]
        for (code, amounts) in cases {
            let currency = try CurrencyCode(code)
            for (identifier, _) in locales {
                let locale = Locale(identifier: identifier)
                for text in amounts {
                    for signed in [text, "-" + text] {
                        let value = try exact(signed)
                        let shown = editableAmount(value, locale: locale)
                        let context = "\(identifier) \(code) \(signed) shown as \(shown)"
                        let read = try XCTUnwrap(writtenAmount(from: shown, locale: locale), context)
                        XCTAssertEqual(read.value, value, context)
                        XCTAssertLessThanOrEqual(read.fractionDigits, currency.minorUnits, context)
                        XCTAssertEqual(moneyAmount(from: shown, currency: currency, locale: locale), value, context)
                    }
                }
            }
        }
    }

    /// Locales whose formatters default to native digits (Arabic-Indic,
    /// Bengali) still get ASCII digits and their own decimal separator, which
    /// the amount fields read. The separator is read from the OS, not assumed.
    func testNativeDigitLocalesShowDigitsTheFieldsRead() throws {
        let amounts = ["99999999999999.99", "12345678.12345678", "-1234.56", "0.5", "999999999999999"]
        for identifier in ["ar_SA", "ar_EG", "fa_IR", "bn_BD", "hi_IN"] {
            let locale = Locale(identifier: identifier)
            let separator = locale.decimalSeparator ?? "."
            for text in amounts {
                let value = try exact(text)
                let shown = editableAmount(value, locale: locale)
                let context = "\(identifier) \(text) shown as \(shown)"
                XCTAssertEqual(writtenAmount(from: shown, locale: locale)?.value, value, context)
                let foreign = shown.unicodeScalars.filter {
                    !(("0"..."9").contains($0) || $0 == "-" || separator.unicodeScalars.contains($0))
                }
                XCTAssertTrue(foreign.isEmpty, context)
            }
        }
    }
}
