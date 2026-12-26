import Foundation
import MoneyUpCore
import OSLog
import PhotosUI
import SwiftUI
import UIKit

/// The form as it was when the entry now offered for Undo was saved, with its
/// evidence. Undo hands it back for correction; it is dropped as soon as that
/// Undo is no longer offered.
struct QuickLogSavedForm {
    let entryID: UUID
    let draft: QuickLogDraft
    let evidence: [ReceiptAttachmentDraft]
}

extension QuickLogDraft {
    /// The same transaction as a plain manual entry: the saved entry already
    /// used up its batch, capture and recovery ties.
    var forCorrection: QuickLogDraft {
        var draft = self
        draft.batch = nil
        draft.sourceCaptureID = nil
        draft.clearRecovery = nil
        return draft
    }
}

private enum QuickLogSaveOutcome {
    case skipped
    case saved(UUID?)
}

extension QuickLogEntryView {
    func commitSave() async {
        guard !isUndoing else { return }
        guard !isSaving, canSave else { return }
        guard let amount, let accountID else { return }
        if let seed = bankEntrySeed, let payment = seed.payment {
            guard model.canReviewSpending, seed.paymentBookRevision == model.logicalBookRevision,
                  payment.canReview(at: Date()), sourceAccounts.contains(where: {
                      $0.id == accountID && $0.currency == payment.money.currency
                  }) else {
                errorMessage = AppLocalization.string("shared.expired")
                return
            }
        }
        var performanceInterval = MoneyUpPerformanceSignposts.begin(
            .transactionSaveToPublication
        )
        func finishPerformanceMeasurement(
            outcome: MoneyUpPerformanceOutcome
        ) {
            MoneyUpPerformanceSignposts.end(
                performanceInterval,
                outcome: outcome
            )
            performanceInterval = nil
        }
        defer { finishPerformanceMeasurement(outcome: .cancelled) }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            var evidence = attachmentDrafts
            if let scannedReceipt = try retainedReceiptEvidence() {
                evidence.append(scannedReceipt)
            }
            try ReceiptAttachment.validateEntryLimits(adding: evidence)
            let outcome = try await saveEntry(
                amount: amount,
                accountID: accountID,
                attachmentDrafts: evidence
            )
            guard case let .saved(savedEntryID) = outcome else {
                finishPerformanceMeasurement(outcome: .failure)
                return
            }

            completeSuccessfulSave(entryID: savedEntryID)
            if dismissAfterSave {
                bankEntrySeed?.onSaved?()
                dismiss()
            }
            // This is the exact SwiftUI state-publication/dismissal-request
            // boundary. It intentionally makes no pixel-presentation claim.
            finishPerformanceMeasurement(outcome: .success)
        } catch is CancellationError {
            finishPerformanceMeasurement(outcome: .cancelled)
        } catch {
            errorMessage = safeUserMessage(for: error, context: .save)
            // The failure endpoint is publication of the safe error state.
            finishPerformanceMeasurement(outcome: .failure)
        }
    }

    /// The scanned receipt as evidence, when the user chose to keep it.
    func retainedReceiptEvidence() throws -> ReceiptAttachmentDraft? {
        guard retainReceiptAttachment, let receiptAttachmentData else { return nil }
        let mediaType = ReceiptAttachmentMediaType.detected(from: receiptAttachmentData)
        return try ReceiptAttachmentDraft(
            mediaType: mediaType,
            data: receiptAttachmentData,
            displayName: AppLocalization.string(
                mediaType == .pdf ? "evidence.receipt_pdf" : "evidence.scanned_receipt"
            ),
            searchText: receiptResult?.recognizedText
        )
    }

    private func saveEntry(
        amount: Decimal,
        accountID: UUID,
        attachmentDrafts: [ReceiptAttachmentDraft]
    ) async throws -> QuickLogSaveOutcome {
        if !splitLines.isEmpty, kind != .transfer {
            return .saved(try await saveSplit(
                kind: kind,
                amount: amount,
                accountID: accountID,
                attachmentDrafts: attachmentDrafts
            ))
        }

        switch kind {
        case .expense:
            guard let categoryID else { return .skipped }
            return .saved(try await model.logExpense(
                amount: amount,
                accountID: accountID,
                categoryID: categoryID,
                occurredAt: occurredAt,
                payee: payee,
                note: note,
                attachmentDrafts: attachmentDrafts,
                allowancePlanID: selectedAllowanceID,
                batchToken: dismissAfterSave ? nil : batch?.token
            ))
        case .income:
            guard let categoryID else { return .skipped }
            return .saved(try await model.logIncome(
                amount: amount,
                accountID: accountID,
                categoryID: categoryID,
                occurredAt: occurredAt,
                payee: payee,
                note: note,
                attachmentDrafts: attachmentDrafts,
                batchToken: dismissAfterSave ? nil : batch?.token
            ))
        case .refund:
            guard let categoryID else { return .skipped }
            return .saved(try await model.logRefund(
                amount: amount,
                accountID: accountID,
                categoryID: categoryID,
                occurredAt: occurredAt,
                payee: payee,
                note: note,
                attachmentDrafts: attachmentDrafts,
                batchToken: dismissAfterSave ? nil : batch?.token
            ))
        case .transfer:
            guard let destinationAccountID else { return .skipped }
            return .saved(try await model.logTransfer(
                amount: amount,
                destinationAmount: isForeignCurrencyTransfer
                    ? destinationAmount
                    : nil,
                sourceAccountID: accountID,
                destinationAccountID: destinationAccountID,
                occurredAt: occurredAt,
                payee: payee,
                note: note,
                attachmentDrafts: attachmentDrafts,
                batchToken: dismissAfterSave ? nil : batch?.token
            ))
        }
    }

    func saveSplit(
        kind: QuickLogKind,
        amount: Decimal,
        accountID: UUID,
        attachmentDrafts: [ReceiptAttachmentDraft]
    ) async throws -> UUID? {
        guard let currency = selectedAccountCurrency else {
            throw AppModelError.accountHasNoCurrency
        }
        let lines = try transactionSplitLines(currency: currency)
        let total = try Money(amount, currency: currency)
        try TransactionSplitCalculator.validate(total: total, lines: lines)
        return try await model.logSplitTransaction(
            kind: kind,
            amount: amount,
            accountID: accountID,
            lines: lines,
            occurredAt: occurredAt,
            payee: payee,
            note: note,
            attachmentDrafts: attachmentDrafts,
            allowancePlanID: kind == .expense ? selectedAllowanceID : nil,
            batchToken: dismissAfterSave ? nil : batch?.token
        )
    }

    func transactionSplitLines(
        currency: CurrencyCode
    ) throws -> [TransactionSplitLine] {
        try splitLines.map { line -> TransactionSplitLine in
            guard let categoryID = line.categoryID,
                  let splitAmount = moneyAmount(from: line.amountText, currency: currency) else {
                throw AppModelError.missingRecord
            }
            return TransactionSplitLine(
                id: line.id,
                categoryAccountID: categoryID,
                amount: try Money(splitAmount, currency: currency),
                memo: line.memo
            )
        }
    }

    /// Clears only fields that belong to the transaction just saved. Account,
    /// category, transaction kind, and transfer destination remain selected so
    /// the next routine entry takes only an amount and a tap on Save.
    func completeSuccessfulSave(entryID: UUID?) {
        // Kept while this entry's Undo is offered, so Undo can hand it back.
        let formForUndo = draftSnapshot.forCorrection
        let evidenceForUndo = attachmentDrafts + [try? retainedReceiptEvidence()].compactMap { $0 }
        // Before a queued capture can change the kind.
        QuickLogSiriSuggestions.donate(kind)
        // Name the money as posted, not as typed, so a misread can't hide
        // behind the user's own text. Masked when exact amounts are hidden.
        lastSavedAmountLabel = amount.flatMap { value in
            selectedAccountCurrency.flatMap { try? Money(value, currency: $0) }
        }.map(formattedMoneyWithCurrencyCode)
        // One category is shown beside the amount; a transfer or a split has
        // no single category, so the banner keeps to the amount.
        lastSavedCategoryID = kind != .transfer && splitLines.isEmpty ? categoryID : nil
        lastSavedFavouriteCandidate = favouriteCandidateForSavedEntry()
        batch = nil
        pendingBatchRemoval = nil
        cancelSmartParsing()
        smartState = .init()
        clearRecovery = nil
        clearedEvidence = nil
        cancelReceiptProcessing()
        cancelCaptureSuggestionLookup()
        cancelOnDeviceAssistance()
        if let nextCapture = model.quickLogDraft,
           (nextCapture.sourceCaptureID != nil || nextCapture.batch != nil),
           !dismissAfterSave {
            clearPerTransactionReviewState()
            applyDraft(nextCapture)
            selectDefaults()
        } else {
            clearSavedEntryFields()
        }
        successFeedback += 1
        focusedField = isActive && batch == nil ? .amount : nil

        guard !dismissAfterSave, let entryID else { return }
        savedForm = QuickLogSavedForm(entryID: entryID, draft: formForUndo, evidence: evidenceForUndo)
        updateSavedEntry(entryID)
        if isVoiceOverEnabled {
            UIAccessibility.post(
                notification: .announcement,
                argument: "\(AppLocalization.string("quick_log.saved")). \(AppLocalization.string("action.undo"))"
            )
        }
    }

    /// The clock restarts after collapsing More. Never dismiss while the user
    /// is interacting with a saved entry, or while assistive controls need it.
    func dismissSavedBannerIfIdle(_ id: UUID) async {
        guard expandedSaveID == nil, !isNamingFavourite, openingSavedEntryID == nil,
              !showsUndoneConfirmation, !isSaving, !isUndoing else { return }
        do {
            try await Task.sleep(for: .seconds(6))
            // Allow one more interval when the keypad is active or the next
            // draft has begun. Avoid removing Undo while entering an amount.
            // The banner task still cancels on a new save or an expanded menu.
            if focusedField != nil || draftSnapshot.isUnfinishedEntry {
                try await Task.sleep(for: .seconds(6))
            }
        } catch { return }
        guard !Task.isCancelled, lastSavedEntryID == id, expandedSaveID == nil, !isNamingFavourite,
              openingSavedEntryID == nil, !isSaving, !isUndoing, !showsUndoneConfirmation,
              !isVoiceOverEnabled, !isSwitchControlEnabled else { return }
        updateSavedEntry(nil)
    }

    /// Clears the fields that belonged to the transaction just saved.
    private func clearSavedEntryFields() {
        accountWasEdited = false
        categoryWasEdited = false
        amountText = ""
        destinationAmountText = ""
        occurredAt = model.currentDateForUserAction()
        dateWasEdited = false
        payee = ""
        note = ""
        smartText = ""
        smartMessage = nil
        receiptResult = nil
        captureSuggestionResult = nil
        autoAppliedAccountSuggestionID = nil
        autoAppliedCategorySuggestionID = nil
        pendingDuplicateReview = nil
        splitLines = []
        selectedAllowanceID = nil
        sourceCaptureID = nil
        receiptAttachmentData = nil
        retainReceiptAttachment = false
        receiptRetentionMessage = nil
        attachmentDrafts = []
        evidencePhotoItems = []
        evidenceMessage = nil
        photoItem = nil
        errorMessage = nil
        isShowingOptionalDetails = false
        if !dismissAfterSave { model.updateQuickLogDraft(draftSnapshot) }
    }

    func undo(entryID: UUID) async {
        guard !isUndoing, !isSaving, lastSavedEntryID == entryID else { return }
        isUndoing = true
        errorMessage = nil
        defer { isUndoing = false }

        do {
            try await model.deleteEntry(id: entryID)
            // Hand the entry back as it was typed, so fixing a mistake is one
            // edit away; unless the next entry has already begun.
            let form = savedForm?.entryID == entryID && !draftSnapshot.isUnfinishedEntry ? savedForm : nil
            savedForm = nil
            if let form {
                applyDraft(form.draft)
                attachmentDrafts = form.evidence
                focusedField = .amount
            }
            // Confirm the removal where the entry was confirmed, then leave.
            showsUndoneConfirmation = true
            successFeedback += 1
            if isVoiceOverEnabled {
                UIAccessibility.post(
                    notification: .announcement,
                    argument: AppLocalization.string(form == nil ? "quick_log.removed" : "quick_log.removed_to_edit")
                )
            }
            // Log stays usable meanwhile: Undo has already finished.
            Task {
                do { try await Task.sleep(for: .milliseconds(2_500)) } catch { return }
                guard showsUndoneConfirmation, lastSavedEntryID == entryID else { return }
                updateSavedEntry(nil)
            }
        } catch {
            errorMessage = safeUserMessage(for: error, context: .save)
        }
    }

    func updateSavedEntry(_ entryID: UUID?) {
        expandedSaveID = nil
        showsUndoneConfirmation = false
        if entryID == nil { savedForm = nil }
        if let animation = MoneyUpMotion.animation(
            for: .confirmation,
            reduceMotion: accessibilityReduceMotion
        ) {
            withAnimation(animation) {
                lastSavedEntryID = entryID
            }
        } else {
            lastSavedEntryID = entryID
        }
    }

    /// Invalidates every late receipt callback before clearing UI state. The
    /// sanitizer's shared serial actor owns the no-overlap boundary even after
    /// this view releases its task handle.
    func cancelReceiptProcessing() {
        receiptScanGeneration &+= 1
        receiptScanTask?.cancel()
        receiptScanTask = nil
        receiptScanBaseline = nil
        isScanning = false
        photoItem = nil
    }

    func clearSplitFocus(for lineID: UUID? = nil) {
        guard let focusedLineID = focusedField?.splitLineID,
              lineID == nil || lineID == focusedLineID else { return }
        focusedField = nil
    }

    /// Decimal pads have no return key. Every Quick Log text field, including
    /// stable split-line identities, participates in this one focus boundary.
    /// Leaving Log remains a pure UI action: no transaction is saved and the
    /// unfinished draft is neither cleared nor reinterpreted as completed.
    func dismissKeyboard() {
        focusedField = nil
    }

    /// A tab change is a navigation action only. Persist the exact current
    /// draft, resign focus, then let the parent select the requested tab.
    func navigate(to destination: QuickLogNavigationDestination) {
        dismissKeyboard()
        if !dismissAfterSave {
            model.updateQuickLogDraft(draftSnapshot)
        }
        onNavigate(destination)
    }
}
