import Foundation
import MoneyUpCore
import SwiftUI

/// Log's "More details" row holds the full account and category pickers,
/// the split switch, category management and allowances. The quick route bar
/// above it already offers the account and the likeliest categories as
/// one-tap chips, so the row starts collapsed (Hick's law: fewer choices on
/// the hot path).
///
/// It is never allowed to hide something the person still has to act on, or
/// a choice already made that changes where the money goes: while either is
/// true the row stays open and cannot be folded away.
enum QuickLogEntryDetailsPolicy {
    /// The facts the decision reads, gathered so the rule stays a pure
    /// function that tests can call without a view.
    struct Facts: Equatable, Sendable {
        var kind: QuickLogKind
        /// A paying account that still exists is selected.
        var hasAccount: Bool
        /// A category that still exists is selected (ignored while split).
        var hasCategory: Bool
        var isSplit: Bool
        /// An allowance plan is applied to this expense.
        var hasAllowanceSelection: Bool
        /// Save is waiting on an allowance decision, or the paying account
        /// only spends through an allowance.
        var needsAllowanceDecision: Bool
    }

    /// True while the row must stay open. Transfers never fold their
    /// routing: the receiving account and any received amount are the
    /// transfer itself, so the transfer section is not wrapped at all.
    static func mustStayOpen(_ facts: Facts) -> Bool {
        guard facts.kind != .transfer else { return false }
        if !facts.hasAccount { return true }
        if facts.isSplit { return true }
        if !facts.hasCategory { return true }
        return facts.hasAllowanceSelection || facts.needsAllowanceDecision
    }

    /// The row's open state: the person's own choice, unless the rule above
    /// holds it open.
    static func isExpanded(personChoice: Bool, facts: Facts) -> Bool {
        personChoice || mustStayOpen(facts)
    }

    /// When the hold ends the row stays open as the person sees it, instead
    /// of collapsing under their finger; their own choice is otherwise kept.
    static func personChoice(
        _ personChoice: Bool,
        afterHoldChangedFrom wasHeld: Bool,
        to isHeld: Bool
    ) -> Bool {
        personChoice || (wasHeld && !isHeld)
    }
}

/// Log's "More details" row: the account picker it shares with transfers,
/// and the facts and open state the policy above decides from.
extension QuickLogEntryView {
    /// The paying account's full picker. A transfer names it "From account";
    /// every other kind keeps it inside "More details".
    func sourceAccountPicker(title: LocalizedStringKey) -> some View {
        QuickLogValuePicker(
            title: title,
            selection: trackedBinding(
                $accountID,
                \.accountID,
                onUserEdit: {
                    accountWasEdited = true
                    autoAppliedAccountSuggestionID = nil
                    invalidateCaptureSuggestions(preservingAccount: true)
                }
            ),
            value: accountChoiceLabel(for: accountID, in: sourceAccounts)
        ) {
            Text("quick_log.choose_account").tag(UUID?.none)
            ForEach(sourceAccounts) { account in
                Text(accountCurrencyLabel(account)).tag(Optional(account.id))
            }
        }
    }

    /// What decides whether "More details" may fold; see
    /// QuickLogEntryDetailsPolicy.
    var entryDetailsFacts: QuickLogEntryDetailsPolicy.Facts {
        QuickLogEntryDetailsPolicy.Facts(
            kind: kind,
            hasAccount: selectedSourceAccount != nil,
            hasCategory: categories.contains { $0.id == categoryID },
            isSplit: !splitLines.isEmpty,
            hasAllowanceSelection: selectedAllowanceID != nil,
            needsAllowanceDecision: saveBlocker == .allowance
                || (kind == .expense && selectedSourceAccount?.accountType == .restrictedAllowance)
        )
    }

    /// "More details" open state: the person's choice, held open by the
    /// policy. Folding while held is ignored rather than hiding the choice.
    var entryDetailsExpansion: Binding<Bool> {
        Binding(
            get: {
                QuickLogEntryDetailsPolicy.isExpanded(
                    personChoice: isShowingEntryDetails,
                    facts: entryDetailsFacts
                )
            },
            set: { isShowingEntryDetails = $0 }
        )
        .animation(MoneyUpMotion.animation(for: .disclosure, reduceMotion: accessibilityReduceMotion))
    }
}
