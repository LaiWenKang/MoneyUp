import Foundation
import MoneyUpCore
@testable import MoneyUp
import XCTest

/// The transaction editor shows a stored amount with `editableAmount` and saves
/// what `TransactionEditAmountPolicy` reads back. An edit that changes only the
/// note must store the amount it opened with, at every significant digit.
/// Before 0.7.5 the editor showed 99999999999999.99 as "100000000000000"
/// and saving a note change rewrote the amount. Fictional data only.
final class TransactionEditAmountRoundTripTests: XCTestCase {
    private let posix = Locale(identifier: "en_US_POSIX")

    @MainActor
    func testEditorShowsAndReadsBackAMaximumSignificanceAmountInEveryLocale() throws {
        let fixture = try AppModelFixture()
        defer { fixture.removeFiles() }
        let stored = try XCTUnwrap(Decimal(string: "99999999999999.99", locale: posix))
        let original = try fixture.expense(amount: stored)
        let model = fixture.model(entries: [original])
        let values = try XCTUnwrap(EditableEntryValues(entry: original, accounts: model.accounts))
        let preserved = original.postings.map { abs($0.money.amount) }
        for identifier in ["en_US", "en_GB", "de_DE", "fr_FR", "ja_JP", "zh_Hans_SG", "ar_SA", "bn_BD"] {
            let locale = Locale(identifier: identifier)
            let shown = editableAmount(values.amount, locale: locale)
            let context = "\(identifier) shown as \(shown)"
            XCTAssertEqual(
                TransactionEditAmountPolicy.amount(
                    from: shown, currency: fixture.sgd, preservedAmounts: [], locale: locale
                ),
                stored,
                "reads back on its own, not only through the legacy fallback: \(context)"
            )
            XCTAssertEqual(
                TransactionEditAmountPolicy.amount(
                    from: shown, currency: fixture.sgd, preservedAmounts: preserved, locale: locale
                ),
                stored,
                context
            )
            XCTAssertNil(
                MoneyInputIssue.of(shown, currency: fixture.sgd, preservedAmounts: preserved, locale: locale),
                "Save stays enabled: \(context)"
            )
        }
    }

    @MainActor
    func testSavingANoteChangeKeepsTheStoredAmount() async throws {
        let fixture = try AppModelFixture()
        defer { fixture.removeFiles() }
        let stored = try XCTUnwrap(Decimal(string: "99999999999999.99", locale: posix))
        let original = try fixture.expense(amount: stored)
        let model = fixture.model(entries: [original])

        // The editor's load -> show -> save path, without a view.
        let values = try XCTUnwrap(EditableEntryValues(entry: original, accounts: model.accounts))
        let shown = editableAmount(values.amount)
        let amount = try XCTUnwrap(TransactionEditAmountPolicy.amount(
            from: shown,
            currency: fixture.sgd,
            preservedAmounts: original.postings.map { abs($0.money.amount) }
        ))
        XCTAssertEqual(amount, stored, "shown as \(shown)")

        try await model.replaceEntry(
            id: original.id,
            kind: values.kind,
            amount: amount,
            destinationAmount: nil,
            accountID: values.accountID,
            destinationAccountID: nil,
            categoryID: values.categoryID,
            occurredAt: original.occurredAt,
            payee: original.payee,
            note: "Only the note changed"
        )

        let live = try XCTUnwrap(model.entries.first)
        XCTAssertEqual(live.supersedesID, original.id)
        XCTAssertEqual(live.note, "Only the note changed")
        XCTAssertEqual(Set(live.postings.map { abs($0.money.amount) }), [stored])
        XCTAssertEqual(model.displayBalanceResult(for: fixture.wallet).value?.amount, -stored)
        await fixture.store.close()
    }
}
