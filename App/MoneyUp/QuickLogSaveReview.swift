import MoneyUpCore
import SwiftUI

/// Keep the nested SwiftUI type for Log within its on-device stack budget.
/// The editor is hosted by the form so clearing the banner never removes it.
struct QuickLogFormPresentation: ViewModifier {
    @Environment(AppModel.self) private var model
    let busy: Bool
    @Binding var savedEntryForEditing: JournalEntry?
    @Binding var openingSavedEntryID: UUID?

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Color.moneyUpBackground)
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .sheet(item: $savedEntryForEditing) { entry in
                if model.canReviewSpending {
                    NavigationStack { TransactionEditView(entry: entry) }
                }
            }
            .onChange(of: model.canReviewSpending ? model.logicalBookRevision : nil) { _, _ in
                savedEntryForEditing = nil
                openingSavedEntryID = nil
            }
    }
}

extension QuickLogEntryView {
    func savedEntryActions(id: UUID) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if !hidesAmounts, let savedForm, savedForm.entryID == id {
                SavedSpendingImpact(draft: savedForm.draft)
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if let lastSavedFavouriteCandidate {
                SaveAsFavouriteButton(
                    candidate: lastSavedFavouriteCandidate,
                    isPresenting: $isNamingFavourite
                )
                .disabled(isUndoing || isSaving || openingSavedEntryID != nil)
            }
            Button {
                Task { await openSavedTransaction(id) }
            } label: {
                Label("action.edit", systemImage: "square.and.pencil")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("save_review.edit")
            .disabled(isUndoing || isSaving || openingSavedEntryID != nil)
            .accessibilityIdentifier("log-review-saved")
        }
    }

    // A backdated post may already be outside the in-memory recent window.
    // Resolve only the requested ID and recheck the banner after the await.
    @MainActor
    private func openSavedTransaction(_ id: UUID) async {
        guard model.canReviewSpending, lastSavedEntryID == id, !showsUndoneConfirmation,
              !isUndoing, !isSaving, openingSavedEntryID == nil else { return }
        let revision = model.logicalBookRevision
        openingSavedEntryID = id
        defer { if openingSavedEntryID == id { openingSavedEntryID = nil } }
        do {
            let entry = try await model.intelligenceHistoryEntries(entryIDs: [id]).first
            guard lastSavedEntryID == id, openingSavedEntryID == id,
                  !showsUndoneConfirmation, !isUndoing, !isSaving,
                  model.logicalBookRevision == revision, model.canReviewSpending else { return }
            guard let entry else { throw AppModelError.missingRecord }
            // An edited entry must never inherit Undo from the original post.
            focusedField = nil
            updateSavedEntry(nil)
            savedEntryForEditing = entry
        } catch {
            guard revision == model.logicalBookRevision, lastSavedEntryID == id else { return }
            errorMessage = safeUserMessage(for: error, context: .read)
        }
    }
}

/// Use the published budget, including rollovers. Never subtract the saved
/// amount again or attribute a split or foreign posting to one category.
private struct SavedSpendingImpact: View {
    @Environment(AppModel.self) private var model
    let draft: QuickLogDraft

    var body: some View {
        let now = model.currentDateForUserAction()
        if draft.kind == .expense, draft.splitLines.isEmpty, draft.selectedAllowanceID == nil,
           let category = draft.categoryID, let account = draft.accountID,
           let base = model.profile?.baseCurrency, model.accountsByID[account]?.currency == base,
           model.reportingCalendar.isDate(draft.occurredAt, equalTo: now, toGranularity: .month),
           model.canReviewSpending {
            VStack(alignment: .leading, spacing: 2) {
                if case let .available(rows) = model.budgetProgressThisMonthResult(asOf: now),
                   let row = rows.first(where: { $0.node.id == category }),
                   let remaining = row.remaining {
                    Text(verbatim: row.node.name + " · " + AppLocalization.string(
                        remaining.amount < 0 ? "save_review.over" : "save_review.left"
                    ) + " " + formattedMoney(remaining.amount < 0 ? remaining.negated : remaining))
                }
                if model.displayPreferences.showsDailyGuidance,
                   case let .available(.available(value)) = model.flexibleTodayResult(asOf: now),
                   value.schedulesNeedingReview == 0, value.excludedForeignCommitments.isEmpty,
                   value.excludedForeignSpending.isEmpty {
                    Text(verbatim: AppLocalization.string("save_review.daily") + " " + formattedMoney(value.amountPerDay))
                }
            }
            .font(.footnote)
            .foregroundStyle(.moneyUpSecondary)
            .monospacedDigit()
            .privacySensitive()
        }
    }
}
