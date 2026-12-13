@testable import MoneyUp
import XCTest

/// 0.7.5 Hick's-law pass: Log folds its full pickers into "More details",
/// collapsed by default, but never over a choice still to make or one that
/// changes where the money goes.
final class QuickLogEntryDetailsPolicyTests: XCTestCase {
    private func facts(
        kind: QuickLogKind = .expense,
        hasAccount: Bool = true,
        hasCategory: Bool = true,
        isSplit: Bool = false,
        hasAllowanceSelection: Bool = false,
        needsAllowanceDecision: Bool = false
    ) -> QuickLogEntryDetailsPolicy.Facts {
        QuickLogEntryDetailsPolicy.Facts(
            kind: kind,
            hasAccount: hasAccount,
            hasCategory: hasCategory,
            isSplit: isSplit,
            hasAllowanceSelection: hasAllowanceSelection,
            needsAllowanceDecision: needsAllowanceDecision
        )
    }

    func testRoutedEntryStartsCollapsedAndFollowsThePersonsChoice() {
        for kind in [QuickLogKind.expense, .income, .refund] {
            let routed = facts(kind: kind)
            XCTAssertFalse(QuickLogEntryDetailsPolicy.mustStayOpen(routed), "\(kind)")
            XCTAssertFalse(QuickLogEntryDetailsPolicy.isExpanded(personChoice: false, facts: routed), "\(kind)")
            XCTAssertTrue(QuickLogEntryDetailsPolicy.isExpanded(personChoice: true, facts: routed), "\(kind)")
        }
    }

    func testUnfinishedOrMoneyChangingChoicesHoldTheRowOpen() {
        let held = [
            ("no account", facts(hasAccount: false)),
            ("no category", facts(hasCategory: false)),
            ("split", facts(isSplit: true)),
            ("split without a single category", facts(hasCategory: false, isSplit: true)),
            ("allowance applied", facts(hasAllowanceSelection: true)),
            ("allowance decision needed", facts(needsAllowanceDecision: true)),
            ("income without a category", facts(kind: .income, hasCategory: false)),
            ("refund without an account", facts(kind: .refund, hasAccount: false))
        ]
        for (name, value) in held {
            XCTAssertTrue(QuickLogEntryDetailsPolicy.mustStayOpen(value), name)
            XCTAssertTrue(QuickLogEntryDetailsPolicy.isExpanded(personChoice: false, facts: value), name)
        }
    }

    func testTransfersAreNeverFolded() {
        // The transfer section is not wrapped, so the rule never claims it.
        let transfer = facts(kind: .transfer, hasAccount: false, hasCategory: false)
        XCTAssertFalse(QuickLogEntryDetailsPolicy.mustStayOpen(transfer))
        XCTAssertFalse(QuickLogEntryDetailsPolicy.isExpanded(personChoice: false, facts: transfer))
    }

    func testEndingAHoldLeavesTheRowOpenUntilThePersonFoldsIt() {
        // Resolved (held -> free): stays open as seen.
        XCTAssertTrue(QuickLogEntryDetailsPolicy.personChoice(false, afterHoldChangedFrom: true, to: false))
        // Becoming held, or no change: the person's own choice is kept.
        XCTAssertFalse(QuickLogEntryDetailsPolicy.personChoice(false, afterHoldChangedFrom: false, to: true))
        XCTAssertFalse(QuickLogEntryDetailsPolicy.personChoice(false, afterHoldChangedFrom: false, to: false))
        XCTAssertTrue(QuickLogEntryDetailsPolicy.personChoice(true, afterHoldChangedFrom: false, to: true))
        XCTAssertTrue(QuickLogEntryDetailsPolicy.personChoice(true, afterHoldChangedFrom: true, to: false))
    }
}
