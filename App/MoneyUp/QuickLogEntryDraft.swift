import Foundation
import MoneyUpCore
import OSLog
import PhotosUI
import SwiftUI
import UIKit

extension QuickLogEntryView {
    var draftSnapshot: QuickLogDraft {
        var snapshot = QuickLogDraft(
            kind: kind,
            amountText: amountText,
            destinationAmountText: destinationAmountText,
            accountID: accountID,
            destinationAccountID: destinationAccountID,
            categoryID: categoryID,
            occurredAt: occurredAt,
            dateWasEdited: dateWasEdited,
            payee: payee,
            note: note,
            smartText: smartText,
            splitLines: splitLines,
            selectedAllowanceID: selectedAllowanceID,
            sourceCaptureID: sourceCaptureID,
            accountWasEdited: accountWasEdited,
            categoryWasEdited: categoryWasEdited
        )
        snapshot.batch = batch
        snapshot.smartState = smartState
        snapshot.clearRecovery = clearRecovery
        return snapshot
    }

    /// Writes direct control edits to the model in the same setter that updates
    /// SwiftUI state. The app-level background callback can therefore flush the
    /// final keystroke even if SwiftUI has not delivered `onChange` yet.
    func trackedBinding<Value>(
        _ binding: Binding<Value>,
        _ keyPath: WritableKeyPath<QuickLogDraft, Value>,
        refreshesOccurrenceDate: Bool = false,
        onUserEdit: @escaping () -> Void = {}
    ) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                if let field = QuickLogSmartField.field(for: keyPath) { smartState.edited(field) }
                cancelOnDeviceAssistance()
                receiptProtectedFields.insert(keyPath)
                if refreshesOccurrenceDate {
                    refreshUntouchedOccurrenceDate(persist: false)
                }
                binding.wrappedValue = newValue
                onUserEdit()
                persistUserDraftChange { snapshot in
                    snapshot[keyPath: keyPath] = newValue
                }
            }
        )
    }

    func refreshUntouchedOccurrenceDate(persist: Bool = true) {
        guard hasRestoredDraft,
              QuickLogOccurrencePolicy.shouldRefresh(
                  hasTransactionContent: draftSnapshot.hasTransactionContent,
                  dateWasEdited: dateWasEdited,
                  sourceCaptureID: sourceCaptureID
              ) else { return }
        occurredAt = model.currentDateForUserAction()
        if persist, !dismissAfterSave {
            model.updateQuickLogDraft(draftSnapshot)
        }
    }

    func refreshUserActionTimeContext() {
        userActionTimeContext = UserActionTimeContext(timeZone: .autoupdatingCurrent)
        refreshUntouchedOccurrenceDate()
    }

    func handleActiveStateChange(_ isActive: Bool) {
        guard isActive else {
            cancelSmartParsing()
            clearedEvidence = nil
            pendingDraftClear = nil
            cancelReceiptProcessing()
            cancelOnDeviceAssistance()
            pendingDuplicateReview = nil
            receiptAttachmentData = nil
            retainReceiptAttachment = false
            receiptRetentionMessage = nil
            isPresentingReceiptPicker = false
            isPresentingReceiptFilePicker = false
            dismissKeyboard()
            isHandlingFocusedLaunch = false
            return
        }
        refreshUserActionTimeContext()
        refreshTypedPayeeSuggestion()
        if amountText.isEmpty { focusedField = .amount }
    }

    func persistUserDraftChange(
        _ update: (inout QuickLogDraft) -> Void
    ) {
        cancelSmartParsing()
        guard hasRestoredDraft, !dismissAfterSave else { return }
        var snapshot = draftSnapshot
        update(&snapshot)
        model.updateQuickLogDraft(snapshot)
    }

    func restoreDraftIfAvailable() {
        guard !dismissAfterSave, let draft = model.quickLogDraft else { return }
        if hasRestoredDraft, draft == draftSnapshot { return }
        if hasRestoredDraft {
            clearPerTransactionReviewState()
        }
        // Restore first. A conflicting widget request is resolved explicitly
        // below instead of silently reinterpreting or discarding this content.
        applyDraft(draft)
    }

    /// Revokes the persistent form's authority while a book is being
    /// replaced, then adopts only the candidate book's draft after publication.
    /// This prevents an old visible form from writing itself into the restored
    /// book through `draftSnapshot` observation.
    func reloadDraftForLogicalBookReplacement() {
        hasRestoredDraft = false
        batch = nil
        pendingBatchRemoval = nil
        clearedEvidence = nil
        cancelSmartParsing()
        cancelReceiptProcessing()
        cancelCaptureSuggestionLookup()
        clearPerTransactionReviewState()
        amountText = ""
        destinationAmountText = ""
        accountID = nil
        destinationAccountID = nil
        categoryID = nil
        accountWasEdited = false
        categoryWasEdited = false
        occurredAt = model.currentDateForUserAction()
        dateWasEdited = false
        payee = ""
        note = ""
        smartText = ""
        splitLines = []
        selectedAllowanceID = nil
        sourceCaptureID = nil
        lastSavedEntryID = nil
        isUndoing = false
        isShowingOptionalDetails = false
        pendingLaunchRequest = nil
        isConfirmingDraftSwitch = false
        pendingDraftClear = nil
        guard !model.isBookReplacementInProgress,
              model.state == .ready else { return }
        if !dismissAfterSave, let draft = model.quickLogDraft {
            applyDraft(draft)
        }
        selectDefaults()
        hasRestoredDraft = true
    }

    func applyDraft(_ draft: QuickLogDraft) {
        batch = draft.batch
        smartState = draft.smartState
        clearRecovery = draft.clearRecovery
        kind = draft.kind
        amountText = draft.amountText
        destinationAmountText = draft.destinationAmountText
        accountID = draft.accountID
        destinationAccountID = draft.destinationAccountID
        categoryID = draft.categoryID
        accountWasEdited = draft.accountWasEdited
        categoryWasEdited = draft.categoryWasEdited
        occurredAt = draft.hasTransactionContent
            ? draft.occurredAt : model.currentDateForUserAction()
        dateWasEdited = draft.dateWasEdited
        payee = draft.payee
        note = draft.note
        smartText = draft.smartText
        splitLines = draft.splitLines
        selectedAllowanceID = draft.selectedAllowanceID
        sourceCaptureID = draft.sourceCaptureID
        isShowingOptionalDetails = draft.dateWasEdited
    }

    func handleRequestedLaunch() {
        guard !dismissAfterSave,
              !isSaving,
              !isCheckingDuplicates,
              !isScanning,
              let launchRequest,
              launchRequest.id != handledRequestID else { return }
        handledRequestID = launchRequest.id
        if sourceCaptureID != nil {
            // Unlock promotion itself routes to Log. It is the same durable
            // draft, not a request to discard it and start another entry.
            QuickLogTextPrefill.shared.discard(for: launchRequest.ingressToken)
            onRequestHandled(launchRequest)
            focusedField = .amount
            return
        }
        if draftSnapshot.isUnfinishedEntry {
            // Every external action means “start or focus an entry.” Protect
            // even same-kind drafts: Smart Entry and receipt parsing can
            // otherwise overwrite an unfinished expense in place.
            pendingLaunchRequest = launchRequest
            isConfirmingDraftSwitch = true
            return
        }
        performLaunch(launchRequest.mode, words: QuickLogTextPrefill.shared.take(for: launchRequest.ingressToken))
        onRequestHandled(launchRequest)
    }

    func discardDraftAndLaunch(_ launchRequest: QuickLogRouteRequest) {
        clearPerTransactionReviewState()
        batch = nil
        pendingBatchRemoval = nil
        clearedEvidence = nil
        cancelReceiptProcessing()
        cancelCaptureSuggestionLookup()
        cancelOnDeviceAssistance()
        smartState = .init()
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
        errorMessage = nil
        performLaunch(launchRequest.mode, words: QuickLogTextPrefill.shared.take(for: launchRequest.ingressToken))
        selectDefaults()
        model.updateQuickLogDraft(draftSnapshot)
    }

    /// `words` are what a person said to Siri or typed into a shortcut for this
    /// request. They are only filled in and read; saving is still the person's tap.
    func performLaunch(_ launchMode: QuickLogLaunchMode, words: String? = nil) {
        refreshUntouchedOccurrenceDate()
        kind = launchMode.kind

        switch launchMode {
        case .smartEntry:
            isHandlingFocusedLaunch = true
            focusedField = .smartEntry
            if let words, BankShortcut.isBankInput(words) {
                dismissKeyboard()
                beginReceiptScan(.bankText(words))
            } else if let words {
                trackedBinding($smartText, \.smartText, refreshesOccurrenceDate: true).wrappedValue = words
                readPrefilledWords(words)
            }
        case .scanReceipt:
            isHandlingFocusedLaunch = true
            dismissKeyboard()
            Task { @MainActor in
                await Task.yield()
                isPresentingReceiptPicker = true
            }
        case .expense, .income, .transfer, .refund:
            smartState.edited(.kind)
            isHandlingFocusedLaunch = false
            focusedField = .amount
        }
        if !dismissAfterSave { model.updateQuickLogDraft(draftSnapshot) }
    }

    /// `dd/mm` and `mm/dd` cannot be told apart from the digits alone, so the
    /// reader follows whatever order this locale writes dates in.
    static var localePrefersDayFirst: Bool {
        let format = DateFormatter.dateFormat(
            fromTemplate: "yMd",
            options: 0,
            locale: .current
        ) ?? "d/M/y"
        guard let day = format.firstIndex(of: "d"),
              let month = format.firstIndex(of: "M") else { return true }
        return day < month
    }

    /// Reads words from Siri as a tap on Fill would. The book finishing opening
    /// can replace the draft while the first reading runs, which drops that
    /// reading, so it is tried a few more times while the words are unchanged.
    func readPrefilledWords(_ words: String) {
        Task { @MainActor in
            for _ in 0..<4 {
                guard isActive, smartText == words else { return }
                applyTypedPhrase()
                for _ in 0..<100 where isParsingSmartEntry {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if smartState.hasPreview { return }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func applyTypedPhrase() {
        guard !isSaving, !isUndoing, !isClearingDraft, !isCheckingDuplicates else { return }
        guard !MoneyUpKeyboard.hasMarkedText else {
            smartMessage = AppLocalization.string("quick_log.finish_composition")
            return
        }
        cancelSmartParsing()
        cancelReceiptProcessing()
        cancelOnDeviceAssistance()
        invalidateCaptureSuggestions()
        pendingDuplicateReview = nil
        let baseline = draftSnapshot
        let accountSnapshot = recordingInputAccounts
        let now = baseline.smartState.referenceDate
            ?? (baseline.dateWasEdited ? model.currentDateForUserAction() : baseline.occurredAt)
        let calendar = captureCalendar
        let dayFirst = Self.localePrefersDayFirst
        let locale = Locale.current
        let bookRevision = model.logicalBookRevision
        let request = smartParseRequestID
        isParsingSmartEntry = true
        smartParseTask = Task { @MainActor in
            defer {
                if request == smartParseRequestID { isParsingSmartEntry = false; smartParseTask = nil }
            }
            let interpretation = await smartParseCoordinator.resolve {
                SmartEntryInterpreter.interpret(baseline.smartText, accounts: accountSnapshot,
                    now: now, calendar: calendar, prefersDayFirst: dayFirst, locale: locale,
                    expectsTransfer: baseline.kind == .transfer && !baseline.smartState.automaticFields.contains(.kind))
            }
            guard let interpretation, !Task.isCancelled, isActive,
                  request == smartParseRequestID, model.state == .ready,
                  bookRevision == model.logicalBookRevision, accountSnapshot == recordingInputAccounts,
                  baseline == draftSnapshot else { return }
            let parsed = interpretation.parsed
            let draft = QuickLogUnderstandingFill.fill(interpretation,
                current: baseline, accounts: accountSnapshot, now: now)
            if kind != draft.kind { preservesCaptureSuggestionsAcrossNextKindChange = true }
            applyDraft(draft)
            selectDefaults()
            smartMessage = nil
            if !dismissAfterSave { model.updateQuickLogDraft(draftSnapshot) }
            if smartState.issues.isEmpty, kind != .transfer {
                refreshTypedPayeeSuggestion()
                startOnDeviceAssistance(for: parsed)
            }
        }
    }

    func cancelSmartParsing() {
        smartParseRequestID = UUID()
        smartParseCoordinator.cancel()
        smartParseTask?.cancel()
        smartParseTask = nil
        isParsingSmartEntry = false
    }
}
