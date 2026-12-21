import Foundation
import MoneyUpCore
import OSLog
import PhotosUI
import SwiftUI
import UIKit

private final class ReceiptSuggestionSignpostState {
    var ended = false
}

/// Where a receipt comes from: a chosen photo, a page the document camera
/// scanned on this iPhone, or a photo, screenshot or PDF picked from Files.
enum ReceiptSource {
    case photo(PhotosPickerItem)
    case scanned(Data)
    case file(URL)
    case bankText(String)

    func loadData() async throws -> Data? {
        switch self {
        case let .photo(item): try await item.loadTransferable(type: Data.self)
        case let .scanned(data): data
        case .bankText: nil
        case let .file(url): try await Self.fileData(at: url)
        }
    }

    /// The bounded read is awaited to the end even if the sheet closes, so the
    /// security-scoped access below outlives it.
    private static func fileData(at url: URL) async throws -> Data {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values.fileSize, size > ReceiptAttachment.maximumByteCount {
            throw ReceiptAttachmentError.tooLarge
        }
        return try await EvidenceAttachmentPreparer.localFileData(from: url)
    }
}

extension QuickLogEntryView {
    func scanReceipt(
        _ source: ReceiptSource?,
        generation: Int,
        logicalBookRevision: UInt64
    ) async {
        guard let source else { return }
        let suggestionsSignpostID = Self.receiptSignposter.makeSignpostID()
        let suggestionsInterval = Self.receiptSignposter.beginInterval(
            "Receipt selection to suggestions",
            id: suggestionsSignpostID
        )
        let signpostState = ReceiptSuggestionSignpostState()
        defer {
            if !signpostState.ended {
                Self.receiptSignposter.endInterval(
                    "Receipt selection to suggestions",
                    suggestionsInterval,
                    "outcome=incomplete"
                )
            }
            if receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) {
                isScanning = false
                receiptScanTask = nil
                receiptScanBaseline = nil
                photoItem = nil
            }
        }
        guard !Task.isCancelled,
              receiptScanIsCurrent(
                  generation: generation,
                  logicalBookRevision: logicalBookRevision
              ) else { return }
        isScanning = true
        smartMessage = nil
        receiptResult = nil
        receiptAttachmentData = nil
        retainReceiptAttachment = false
        receiptRetentionMessage = nil

        do {
            try Task.checkCancellation()
            if case let .bankText(words) = source {
                if let parsed = BankShortcut.read(words, now: model.currentDateForUserAction(), calendar: captureCalendar) {
                    _ = applyReceipt(parsed)
                } else {
                    smartMessage = AppLocalization.string("banks.unreadable")
                }
                return
            }
            guard let data = try await source.loadData() else {
                throw ReceiptScannerError.unreadable
            }
            try Task.checkCancellation()
            guard receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) else { return }
            try await ReceiptImageSanitizer.waitForPendingPreparation()
            try Task.checkCancellation()
            guard receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) else { return }
            try await runReceiptPipeline(
                data: data,
                generation: generation,
                logicalBookRevision: logicalBookRevision,
                suggestionsInterval: suggestionsInterval,
                signpostState: signpostState
            )
        } catch is CancellationError {
            return
        } catch {
            guard receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) else { return }
            errorMessage = safeUserMessage(for: error, context: .scan)
        }
    }

    private func runReceiptPipeline(
        data: Data,
        generation: Int,
        logicalBookRevision: UInt64,
        suggestionsInterval: OSSignpostIntervalState,
        signpostState: ReceiptSuggestionSignpostState
    ) async throws {
        try await QuickLogReceiptPipeline.run {
            try await model.receiptAnalysis(
                from: data,
                prefersDayFirst: Self.localePrefersDayFirst
            )
        } handleSuggestions: { result in
            guard receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) else { return false }
            let didApplySuggestions = applyReceipt(result)

            // Saving and editing can resume as soon as the OCR result is
            // handled. The optional attachment remains unavailable until its
            // private copy is ready.
            isScanning = false
            if didApplySuggestions {
                Self.receiptSignposter.endInterval(
                    "Receipt selection to suggestions",
                    suggestionsInterval,
                    "outcome=ready"
                )
            } else {
                Self.receiptSignposter.endInterval(
                    "Receipt selection to suggestions",
                    suggestionsInterval,
                    "outcome=empty"
                )
            }
            signpostState.ended = true
            return true
        } handleNoSuggestions: {
            guard receiptScanIsCurrent(
                      generation: generation,
                      logicalBookRevision: logicalBookRevision
                  ),
                  model.state == .ready else { return false }
            isScanning = false
            Self.receiptSignposter.endInterval(
                "Receipt selection to suggestions",
                suggestionsInterval,
                "outcome=empty"
            )
            signpostState.ended = true
            return true
        } handleRecognitionFailure: { error in
            guard receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) else { return false }
            errorMessage = safeUserMessage(for: error, context: .scan)
            isScanning = false
            Self.receiptSignposter.endInterval(
                "Receipt selection to suggestions",
                suggestionsInterval,
                "outcome=failed"
            )
            signpostState.ended = true
            return true
        } prepareRetention: {
            try await prepareReceiptRetention(
                data,
                generation: generation,
                logicalBookRevision: logicalBookRevision
            )
        }
    }

    private func prepareReceiptRetention(
        _ data: Data,
        generation: Int,
        logicalBookRevision: UInt64
    ) async throws {
        let signpostID = Self.receiptSignposter.makeSignpostID()
        let interval = Self.receiptSignposter.beginInterval(
            "Receipt sanitization",
            id: signpostID
        )
        defer {
            Self.receiptSignposter.endInterval(
                "Receipt sanitization",
                interval
            )
        }

        do {
            let retained: Data
            if ReceiptAttachmentMediaType.detected(from: data) == .pdf {
                // A PDF is kept exactly as chosen, since redrawing it would lose
                // its text. One that cannot be opened was already reported by
                // the reader and is not offered for keeping.
                guard await ReceiptDocumentReader.isReadablePDF(data) else { return }
                retained = data
            } else {
                retained = try await ReceiptImageSanitizer
                    .prepareForEncryptedStorage(data)
            }
            try Task.checkCancellation()
            guard receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) else { return }
            receiptAttachmentData = retained
            receiptRetentionMessage = nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard receiptScanIsCurrent(
                generation: generation,
                logicalBookRevision: logicalBookRevision
            ) else { return }
            receiptAttachmentData = nil
            errorMessage = safeUserMessage(
                for: error,
                context: .scan
            )
        }
    }

    func receiptScanIsCurrent(
        generation: Int,
        logicalBookRevision: UInt64
    ) -> Bool {
        generation == receiptScanGeneration
            && logicalBookRevision == model.logicalBookRevision
            && !model.isBookReplacementInProgress
            && model.state == .ready
    }

    /// Receipt fields are suggestions, not an automatic commit. Populate the
    /// best candidates, reveal any filled optional details, and keep the full
    /// ranked result in transient view state so alternatives remain reviewable.
    @discardableResult
    func applyReceipt(_ result: ReceiptParseResult) -> Bool {
        guard let baseline = receiptScanBaseline else {
            receiptResult = nil
            return false
        }
        guard QuickLogSuggestionPolicy.receiptContextIsCurrent(
            scannedKind: baseline.kind,
            currentKind: kind
        ) else {
            receiptResult = nil
            smartMessage = AppLocalization.string("quick_log.scan_context_changed")
            return false
        }
        // A bank review can explain why no fields were filled. Keep the
        // existing user draft untouched and expose only the allowed choices.
        if result.bankReview != nil, result.requiresExplicitReview || kind != .expense
            || !result.currencyEvidence.permitsAutomaticFill(in: selectedAccountCurrency) {
            receiptResult = result
            smartMessage = nil
            return true
        }
        guard !result.draft.isEmpty else {
            receiptResult = nil
            smartMessage = AppLocalization.string("quick_log.smart_nothing_found")
            return false
        }

        let reviewDraft = receiptReviewDraft(result, baseline: baseline)
        _ = apply(
            reviewDraft,
            preservesKind: true,
            suggestsLearnedCategory: true
        )

        if !result.requiresExplicitReview, !receiptProtectedFields.contains(\.note), note == baseline.note,
           note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let overallConfidence = result.overallConfidence,
           overallConfidence != .low,
           let noteCandidate = result.noteCandidate {
            note = noteCandidate
        }
        if result.draft.occurredAt != nil || result.dateCandidates.isEmpty {
            isShowingOptionalDetails = true
        }

        receiptResult = result
        smartMessage = nil
        if !dismissAfterSave {
            model.updateQuickLogDraft(draftSnapshot)
        }
        return true
    }

    private func receiptReviewDraft(
        _ result: ReceiptParseResult,
        baseline: ReceiptScanBaseline
    ) -> TransactionDraft {
        guard !result.requiresExplicitReview else { return TransactionDraft(source: .receipt) }
        var reviewDraft = result.draft
        if !QuickLogSuggestionPolicy.shouldPrefillReceiptCandidate(
            confidence: result.amountCandidateDetails.first?.confidence,
            fieldIsUnchanged: result.currencyEvidence.permitsAutomaticFill(in: selectedAccountCurrency)
                && !receiptProtectedFields.contains(\.amountText)
                && amountText == baseline.amountText
                && accountID == baseline.accountID
        ) {
            reviewDraft.amount = nil
        }
        if !QuickLogSuggestionPolicy.shouldPrefillReceiptCandidate(
            confidence: result.merchantCandidateDetails.first?.confidence,
            fieldIsUnchanged: !receiptProtectedFields.contains(\.payee)
                && payee == baseline.payee
        ) {
            reviewDraft.payee = nil
        }
        if !QuickLogSuggestionPolicy.shouldPrefillReceiptCandidate(
            confidence: result.dateCandidateDetails.first?.confidence,
            fieldIsUnchanged: !receiptProtectedFields.contains(\.occurredAt)
                && occurredAt == baseline.occurredAt
                && dateWasEdited == baseline.dateWasEdited
        ) {
            reviewDraft.occurredAt = nil
        }
        if !QuickLogSuggestionPolicy.shouldPrefillReceiptCandidate(
            confidence: result.categoryCandidateDetails.first?.confidence,
            fieldIsUnchanged: !receiptProtectedFields.contains(\.categoryID)
                && !categoryWasEdited && splitLines.isEmpty
                && categoryID == baseline.categoryID
        ) {
            reviewDraft.categoryID = nil
        }
        if receiptProtectedFields.contains(\.accountID)
            || accountWasEdited || accountID != baseline.accountID {
            reviewDraft.accountID = nil
        }
        if let parsedCategoryID = reviewDraft.categoryID,
           !categories.contains(where: { $0.id == parsedCategoryID }) {
            reviewDraft.categoryID = nil
        }
        if let parsedCategoryID = reviewDraft.categoryID,
           let category = model.accountsByID[parsedCategoryID],
           !QuickLogSuggestionPolicy.receiptCategoryIsCompatible(
               category,
               with: kind
           ) {
            reviewDraft.categoryID = nil
        }
        return reviewDraft
    }

    /// Applies whatever the reader was sure about and leaves the rest alone.
    /// Returns false when nothing was recognized, so the caller can keep the
    /// user's input instead of clearing it.
    @discardableResult
    func apply(
        _ draft: TransactionDraft,
        preservesKind: Bool = false,
        suggestsLearnedCategory: Bool = true
    ) -> Bool {
        guard !draft.isEmpty else {
            smartMessage = AppLocalization.string("quick_log.smart_nothing_found")
            return false
        }

        invalidateCaptureSuggestions()

        if !preservesKind {
            let parsedKind: QuickLogKind
            switch draft.kind {
            case .expense: parsedKind = .expense
            case .income: parsedKind = .income
            case .refund: parsedKind = .refund
            }
            if parsedKind != kind {
                preservesCaptureSuggestionsAcrossNextKindChange = true
                kind = parsedKind
            }
        }
        if let amount = draft.amount {
            amountText = editableAmount(amount)
        }
        if let parsedDate = draft.occurredAt {
            occurredAt = parsedDate
            dateWasEdited = true
        }
        if let parsedPayee = draft.payee { payee = parsedPayee }
        if let parsedAccount = draft.accountID,
           sourceAccounts.contains(where: { $0.id == parsedAccount }) {
            accountID = parsedAccount
            accountWasEdited = true
        }

        if let parsedCategory = draft.categoryID,
           categories.contains(where: { $0.id == parsedCategory }) {
            categoryID = parsedCategory
            categoryWasEdited = true
        }

        if suggestsLearnedCategory {
            refreshCaptureSuggestions(for: draft)
        }

        if draft.source == .naturalLanguage {
            smartMessage = AppLocalization.string("quick_log.smart_review")
        } else {
            smartMessage = nil
        }
        dismissKeyboard()
        if !dismissAfterSave { model.updateQuickLogDraft(draftSnapshot) }
        return true
    }

    /// Fills what is still unset. It must not overwrite a value the user or a
    /// parsed draft already chose, because it also runs when the kind changes.
    func selectDefaults() {
        if !smartState.issues.contains(.account), !sourceAccounts.contains(where: { $0.id == accountID }) {
            accountWasEdited = false
            accountID = validPreferred(
                model.profile?.preferredAccountID,
                in: sourceAccounts
            ) ?? validPreferred(recentAccountID(), in: sourceAccounts)
                ?? sourceAccounts.first?.id
        }
        switch kind {
        case .expense:
            if !smartState.issues.contains(.category), !recordingExpenseCategories.contains(where: { $0.id == categoryID }) {
                categoryWasEdited = false
                categoryID = validPreferred(
                    model.profile?.preferredExpenseCategoryID,
                    in: recordingExpenseCategories
                ) ?? recentCategoryID(kind: .expense)
                    ?? smartFallbackCategory(in: recordingExpenseCategories)
            }
        case .income:
            if !smartState.issues.contains(.category), !recordingIncomeCategories.contains(where: { $0.id == categoryID }) {
                categoryWasEdited = false
                categoryID = validPreferred(
                    model.profile?.preferredIncomeCategoryID,
                    in: recordingIncomeCategories
                ) ?? recentCategoryID(kind: .income)
                    ?? smartFallbackCategory(in: recordingIncomeCategories)
            }
        case .refund:
            if !smartState.issues.contains(.category), !recordingExpenseCategories.contains(where: { $0.id == categoryID }) {
                categoryWasEdited = false
                categoryID = validPreferred(
                    model.profile?.preferredExpenseCategoryID,
                    in: recordingExpenseCategories
                ) ?? recentCategoryID(kind: .expense)
                    ?? smartFallbackCategory(in: recordingExpenseCategories)
            }
        case .transfer:
            if !smartState.issues.contains(.destination), !recordingAccounts.contains(where: {
                $0.id == destinationAccountID && $0.id != accountID
            }) {
                destinationAccountID = recordingAccounts.first { $0.id != accountID }?.id
            }
        }
        if hasRestoredDraft, !dismissAfterSave {
            model.updateQuickLogDraft(draftSnapshot)
        }
    }

    func validPreferred(
        _ id: UUID?,
        in choices: [LedgerAccount]
    ) -> UUID? {
        guard let id, choices.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    func recentAccountID() -> UUID? {
        // AppModel intentionally retains only the 80 newest valid entries.
        // Defaults favor recent behavior and never trigger a historical scan.
        let validIDs = Set(recordingAccounts.map(\.id))
        return model.entries.lazy
            .filter { entry in
                switch kind {
                case .expense: entry.kind == .expense
                case .income: entry.kind == .income
                case .transfer: entry.kind == .transfer
                case .refund: entry.kind == .expense
                }
            }
            .flatMap(\.postings)
            .first { validIDs.contains($0.accountID) }?
            .accountID
    }

    func recentCategoryID(kind: LedgerAccountKind) -> UUID? {
        let choices = kind == .income ? recordingIncomeCategories : recordingExpenseCategories
        let validIDs = Set(choices.map(\.id))
        let cutoff = model.reportingCalendar.date(
            byAdding: .day,
            value: -30,
            to: model.currentDateForUserAction()
        ) ?? .distantPast
        var counts: [UUID: Int] = [:]
        var firstSeenOrder: [UUID: Int] = [:]

        for (index, entry) in model.entries.enumerated() where entry.occurredAt >= cutoff {
            guard accountID == nil || entry.postings.contains(where: { $0.accountID == accountID })
            else { continue }
            for posting in entry.postings where validIDs.contains(posting.accountID) {
                counts[posting.accountID, default: 0] += 1
                firstSeenOrder[posting.accountID] = firstSeenOrder[posting.accountID] ?? index
            }
        }
        return counts.keys.max { first, second in
            let firstCount = counts[first, default: 0]
            let secondCount = counts[second, default: 0]
            if firstCount == secondCount {
                return firstSeenOrder[first, default: .max]
                    > firstSeenOrder[second, default: .max]
            }
            return firstCount < secondCount
        }
    }

    func smartFallbackCategory(in choices: [LedgerAccount]) -> UUID? {
        let parentIDs = Set(choices.compactMap(\.parentID))
        return choices
            .filter { !parentIDs.contains($0.id) }
            .sorted {
                model.categoryPathName(for: $0.id)
                    .localizedCaseInsensitiveCompare(
                        model.categoryPathName(for: $1.id)
                    ) == .orderedAscending
            }
            .first?.id ?? choices.first?.id
    }
}
