import Foundation
import MoneyUpCore
import SwiftUI

/// A glance-privacy preference for exact financial amounts.
///
/// This is intentionally a device UI preference in `UserDefaults`, not book
/// content: the key stores one Boolean and can never contain an amount,
/// account, category, or transaction identifier. A missing preference fails
/// private so existing installs upgrading from an older build start masked.
enum MoneyAmountPrivacy {
    static let storageKey = "moneyup.privacy.hide-amounts"
    static let placeholder = "*****"
    static let defaultHidesAmounts = true

    static var hidesAmounts: Bool {
        hidesAmounts(in: .standard)
    }

    static func hidesAmounts(in defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: storageKey) != nil else {
            return defaultHidesAmounts
        }
        return defaults.bool(forKey: storageKey)
    }

    static func protected(_ value: String, hidesAmounts: Bool) -> String {
        hidesAmounts ? placeholder : value
    }

    static func protected(_ value: String) -> String {
        protected(value, hidesAmounts: hidesAmounts)
    }

    static let focusRestoreKey = "moneyup.privacy.hide-amounts.before-focus"
    static let focusAppliedKey = "moneyup.privacy.hide-amounts.set-by-focus"

    /// Applies a Focus filter's choice. The user's own setting is remembered
    /// once, and when the Focus ends (`nil`) it comes back, unless the user
    /// changed amounts by hand meanwhile, in which case that change stays.
    static func applyFocus(hidesAmounts focusChoice: Bool?, in defaults: UserDefaults = .standard) {
        if let focusChoice {
            if defaults.object(forKey: focusRestoreKey) == nil {
                defaults.set(hidesAmounts(in: defaults), forKey: focusRestoreKey)
            }
            defaults.set(focusChoice, forKey: focusAppliedKey)
            defaults.set(focusChoice, forKey: storageKey)
            return
        }
        defer {
            defaults.removeObject(forKey: focusRestoreKey)
            defaults.removeObject(forKey: focusAppliedKey)
        }
        guard let before = defaults.object(forKey: focusRestoreKey) as? Bool,
              let applied = defaults.object(forKey: focusAppliedKey) as? Bool,
              hidesAmounts(in: defaults) == applied else { return }
        defaults.set(before, forKey: storageKey)
    }
}

extension Text {
    /// Text that may show masked amounts. It looks exactly as written, while
    /// VoiceOver says "hidden amount" for each mask instead of reading five
    /// stars aloud. Amounts are hidden by default, so this is what most
    /// VoiceOver users hear first.
    init(maskingAmounts content: String) {
        guard content.contains(MoneyAmountPrivacy.placeholder) else {
            self.init(verbatim: content)
            return
        }
        self = Text(verbatim: content)
            .accessibilityLabel(Text(verbatim: MoneyAmountPrivacy.spoken(content)))
    }
}

extension MoneyAmountPrivacy {
    /// What VoiceOver says for text that may hold masked amounts: each mask
    /// becomes "hidden amount". For an accessibility value or label built
    /// from formatted figures, where `Text(maskingAmounts:)` cannot apply.
    static func spoken(_ content: String) -> String {
        content.replacingOccurrences(of: placeholder, with: AppLocalization.string("privacy.hidden_amount"))
    }
}

/// Splits a formatted amount into currency marks (codes and symbols) and the
/// rest (digits, separators, signs, the privacy mask), in any locale's order:
/// "SGD 1,730.30", "$1,250.00", "1.730,30 €".
enum MoneyUpHeroAmountRuns {
    static func split(_ content: String) -> [(text: String, isCurrencyMark: Bool)] {
        var runs: [(text: String, isCurrencyMark: Bool)] = []
        for character in content {
            let isMark = character.isLetter || character.unicodeScalars.contains {
                $0.properties.generalCategory == .currencySymbol
            }
            if let last = runs.last, last.isCurrencyMark == isMark {
                runs[runs.count - 1].text.append(character)
            } else {
                runs.append((String(character), isMark))
            }
        }
        return runs
    }
}

extension Text {
    /// A headline amount: the digits carry the weight and the currency code or
    /// symbol steps down a size, so the eye reads the number first. Only the
    /// size changes, so an overspent figure keeps its colour, VoiceOver reads
    /// the same words, and a mask still speaks as "hidden amount".
    init(maskingHeroAmount content: String) {
        var styled = AttributedString()
        for run in MoneyUpHeroAmountRuns.split(content) {
            var part = AttributedString(run.text)
            if run.isCurrencyMark {
                part.font = .system(.title2, design: .rounded, weight: .semibold)
            }
            styled += part
        }
        let mask = MoneyAmountPrivacy.placeholder
        guard content.contains(mask) else {
            self.init(styled)
            return
        }
        let spoken = content.replacingOccurrences(
            of: mask,
            with: AppLocalization.string("privacy.hidden_amount")
        )
        self = Text(styled).accessibilityLabel(Text(verbatim: spoken))
    }
}

extension LabeledContent where Label == Text, Content == Text {
    /// A labelled amount whose masked value speaks as "hidden amount".
    /// Only a localized title: a plain-string overload would win for literals
    /// and show the raw key ("goal.balance") instead of its text.
    init(_ titleKey: LocalizedStringKey, maskingAmounts value: String) {
        self.init {
            Text(maskingAmounts: value)
        } label: {
            Text(titleKey)
        }
    }
}

/// The same one-tap privacy control on every amount-heavy top-level screen.
/// Its label describes the action while its value announces the current state.
struct MoneyUpAmountPrivacyButton: View {
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    @State private var blink = false
    @AppStorage(MoneyAmountPrivacy.storageKey)
    private var hidesAmounts = MoneyAmountPrivacy.defaultHidesAmounts

    var body: some View {
        Button {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                hidesAmounts.toggle()
            }
            // Only the tapped eye blinks. Other screens just update the mask.
            if !reduceMotion { blink.toggle() }
        } label: {
            // An icon-only Label, like every toolbar action beside it, so the
            // toolbar tints it and gives it the standard target and press
            // state; a bare Image would be drawn as custom, untinted content.
            Label {
                Text(hidesAmounts ? "privacy.show_amounts" : "privacy.hide_amounts")
            } icon: {
                Image(systemName: hidesAmounts ? "eye.slash" : "eye")
                    .contentTransition(.identity)
                    .phaseAnimator([CGFloat(1), 0.72, 1.04], trigger: blink) { icon, scale in
                        icon.scaleEffect(x: 1, y: reduceMotion ? 1 : scale)
                    } animation: { _ in
                        MoneyUpMotion.animation(for: .press, reduceMotion: reduceMotion)
                    }
            }
            .labelStyle(.iconOnly)
        }
        .accessibilityLabel(
            hidesAmounts
                ? LocalizedStringKey("privacy.show_amounts")
                : LocalizedStringKey("privacy.hide_amounts")
        )
        .accessibilityValue(
            hidesAmounts
                ? LocalizedStringKey("privacy.amounts_hidden")
                : LocalizedStringKey("privacy.amounts_visible")
        )
        .accessibilityHint("privacy.amount_visibility_hint")
    }
}

private struct MoneyUpPrivateAmountInputModifier: ViewModifier {
    let isMasked: Bool
    let accessibilityLabel: Text
    let placeholderFont: Font?
    let reveal: () -> Void

    func body(content: Content) -> some View {
        ZStack(alignment: .leading) {
            // A focused TextField must remain mounted for its entire editing
            // session. Replacing it with the privacy button can make SwiftUI
            // resign first responder between the first and second keystroke
            // (most visibly for `0` and decimal separators).
            content
                .opacity(isMasked ? 0 : 1)
                .allowsHitTesting(!isMasked)
                .accessibilityHidden(isMasked)

            if isMasked {
                Button(action: reveal) {
                    Text(verbatim: MoneyAmountPrivacy.placeholder)
                        .font(placeholderFont)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MoneyUpPressableButtonStyle())
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue("privacy.amounts_hidden")
                .accessibilityHint("privacy.tap_to_edit_amount")
            }
        }
        // Privacy changes replace the exact amount synchronously. In
        // particular, masking never cross-fades a readable value through the
        // placeholder while the rest of the screen transitions.
        .transaction { $0.animation = nil }
    }
}

extension View {
    func moneyUpPrivateAmountInput(
        masked: Bool,
        accessibilityLabel: Text,
        placeholderFont: Font? = nil,
        reveal: @escaping () -> Void
    ) -> some View {
        modifier(
            MoneyUpPrivateAmountInputModifier(
                isMasked: masked,
                accessibilityLabel: accessibilityLabel,
                placeholderFont: placeholderFont,
                reveal: reveal
            )
        )
    }
}

/// The resolved currency-writing rule shared by every money label in the app.
///
/// The rule is book-wide state — it depends on which currencies the user's own
/// accounts, holdings, and rates hold — so it is published once by `AppModel`
/// rather than threaded through the several hundred call sites of
/// `formattedMoney(_:)`. It is `@MainActor`, matching both `AppModel` and the
/// formatter cache, so there is no shared mutable state across isolation
/// domains.
@MainActor
enum MoneyDisplayPolicy {
    private(set) static var preference: MoneyCurrencyDisplay = .automatic
    private(set) static var ambiguousCurrencies: Set<CurrencyCode> = []
    private(set) static var currencyCount = 0

    /// True once a book holds more than one currency, after which naming an
    /// account without naming its currency hides a currency change.
    static var namesAccountCurrency: Bool { currencyCount > 1 }

    /// Recomputes the rule from the currencies a book can actually display.
    ///
    /// - Parameters:
    ///   - preference: The user's stored choice.
    ///   - currenciesInUse: Every currency the book can show an amount in.
    ///   - locale: The locale whose symbols the formatter will use.
    static func update(
        preference: MoneyCurrencyDisplay,
        currenciesInUse: some Sequence<CurrencyCode>,
        locale: Locale = .current
    ) {
        self.preference = preference
        let symbolsByCurrency = Dictionary(
            currenciesInUse.map { ($0, currencySymbol(for: $0, locale: locale)) },
            uniquingKeysWith: { first, _ in first }
        )
        currencyCount = symbolsByCurrency.count
        ambiguousCurrencies = MoneyCurrencyAmbiguity.ambiguousCurrencies(
            symbolsByCurrency: symbolsByCurrency
        )
    }

    static func notation(for currency: CurrencyCode) -> MoneyCurrencyNotation {
        MoneyCurrencyAmbiguity.notation(
            for: currency,
            preference: preference,
            ambiguousCurrencies: ambiguousCurrencies
        )
    }

    /// Resets to the launch rule. Locking or erasing a book must not leave a
    /// previous book's currency set describing the next one.
    static func reset() {
        preference = .automatic
        ambiguousCurrencies = []
        currencyCount = 0
    }

    private static func currencySymbol(
        for currency: CurrencyCode,
        locale: Locale
    ) -> String {
        MoneyFormatterCache.shared.currencyFormatter(
            for: currency,
            locale: locale,
            notation: .symbol
        ).currencySymbol ?? ""
    }
}

extension MoneyCurrencyDisplay {
    var titleKey: LocalizedStringKey {
        switch self {
        case .automatic: "settings.currency_display.automatic"
        case .symbol: "settings.currency_display.symbol"
        case .code: "settings.currency_display.code"
        }
    }

    var detailKey: LocalizedStringKey {
        switch self {
        case .automatic: "settings.currency_display.automatic_detail"
        case .symbol: "settings.currency_display.symbol_detail"
        case .code: "settings.currency_display.code_detail"
        }
    }
}

/// Names an account's currency once a book holds more than one, so choosing an
/// account in a picker is never a silent change to the currency of the money
/// being entered. A single-currency book keeps the plain account name.
@MainActor
func accountCurrencyLabel(_ account: LedgerAccount) -> String {
    guard MoneyDisplayPolicy.namesAccountCurrency,
          let currency = account.currency else { return account.name }
    return "\(account.name) · \(currency.value)"
}
