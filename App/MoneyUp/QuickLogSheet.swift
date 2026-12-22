import Combine
import Foundation
import MoneyUpCore
import OSLog
import PhotosUI
import SwiftUI
import UIKit

enum QuickLogKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case expense
    case income
    case transfer
    case refund

    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .expense: "transaction.expense"
        case .income: "transaction.income"
        case .transfer: "transaction.transfer"
        case .refund: "transaction.refund"
        }
    }
}

/// A snapshot of the device civil-time context used by user-facing timestamp
/// controls. `Date` remains the stored absolute instant; this context controls
/// only how that instant is displayed and edited. Refresh it when iOS reports a
/// clock or time-zone change so automatic time-zone updates follow the user.
struct UserActionTimeContext: Equatable, Sendable {
    let timeZone: TimeZone

    init(timeZone: TimeZone = .autoupdatingCurrent) {
        self.timeZone = timeZone
    }

    var calendar: Calendar {
        FinancialPeriodBoundary.gregorianCalendar(
            timeZoneIdentifier: timeZone.identifier
        )
    }

    func displayName(at date: Date) -> String {
        let offsetSeconds = timeZone.secondsFromGMT(for: date)
        let sign = offsetSeconds < 0 ? "-" : "+"
        let totalMinutes = abs(offsetSeconds) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        let offset = if offsetSeconds == 0 {
            "GMT"
        } else if minutes == 0 {
            "GMT\(sign)\(hours)"
        } else {
            String(format: "GMT%@%d:%02d", sign, hours, minutes)
        }
        guard let abbreviation = timeZone.abbreviation(for: date),
              abbreviation != offset else { return offset }
        return "\(abbreviation) · \(offset)"
    }
}

/// A clock or time-zone change, delivered on the main queue. NotificationCenter
/// delivers on the posting thread, and `onReceive` runs its action there; the
/// refresh is main-actor code, which Swift 6 traps anywhere else.
enum UserActionTimeChange {
    typealias Notifications = Publishers.ReceiveOn<
        Publishers.Merge<NotificationCenter.Publisher, NotificationCenter.Publisher>,
        DispatchQueue
    >

    @MainActor
    static func notifications(
        from center: NotificationCenter = .default
    ) -> Notifications {
        center.publisher(for: UIApplication.significantTimeChangeNotification)
            .merge(with: center.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main)
    }
}

private struct UserActionTimeChangeModifier: ViewModifier {
    let perform: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.onReceive(UserActionTimeChange.notifications()) { _ in perform() }
    }
}

extension View {
    func onUserActionTimeChange(
        perform: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(UserActionTimeChangeModifier(perform: perform))
    }
}

/// Destinations exposed beside the keyboard while the permanent Log tab has
/// focus. The system tab bar sits behind the iPhone keyboard, so this compact
/// route keeps all four sibling tabs reachable without abandoning the draft.
enum QuickLogNavigationDestination: Hashable, Sendable {
    case today
    case history(Date?)
    case plan
    case assets
}

/// The permanent, center transaction-entry destination.
///
/// `kind` lives in the tab container so a widget/deep link can both select the
/// Log tab and switch this form to the requested transaction type.
struct LogView: View {
    @Binding var kind: QuickLogKind
    let isActive: Bool
    let launchRequest: QuickLogRouteRequest?
    let onRequestHandled: @MainActor (QuickLogRouteRequest) -> Void
    let onNavigate: @MainActor (QuickLogNavigationDestination) -> Void

    var body: some View {
        QuickLogEntryView(
            kind: $kind,
            dismissAfterSave: false,
            isActive: isActive,
            launchRequest: launchRequest,
            onRequestHandled: onRequestHandled,
            onNavigate: onNavigate
        )
    }
}

/// Kept as a compatibility wrapper for any feature that still needs to present
/// transaction entry modally. The Log tab and sheet share exactly one form and
/// validation path.
struct QuickLogSheet: View {
    @State private var kind: QuickLogKind

    init(initialKind: QuickLogKind = .expense) {
        _kind = State(initialValue: initialKind)
    }

    var body: some View {
        QuickLogEntryView(
            kind: $kind,
            dismissAfterSave: true,
            isActive: true,
            launchRequest: nil,
            onRequestHandled: { _ in },
            onNavigate: { _ in }
        )
    }
}

/// Keeps the optional retention copy behind the user-visible recognition
/// result. The callbacks stay main-actor isolated so a generation check and
/// suggestion publication are one atomic UI decision before ImageIO work
/// begins.
@MainActor
enum QuickLogReceiptPipeline {
    static func run<Suggestion: Sendable>(
        recognize: () async throws -> Suggestion?,
        handleSuggestions: (Suggestion) -> Bool,
        handleNoSuggestions: () -> Bool,
        handleRecognitionFailure: (Error) -> Bool,
        prepareRetention: () async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        do {
            let suggestion = try await recognize()
            try Task.checkCancellation()
            if let suggestion {
                guard handleSuggestions(suggestion) else { return }
            } else {
                guard handleNoSuggestions() else { return }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard handleRecognitionFailure(error) else { return }
        }
        try Task.checkCancellation()
        try await prepareRetention()
    }
}

/// Serializes the two optional Quick Log input paths. A receipt selection may
/// invalidate model assistance only when it can actually begin, while Smart
/// Fill always retires receipt work before starting a new assistance request.
@MainActor
enum QuickLogInputAuthority {
    static func receiptItemThatMayBegin<Item>(
        _ item: Item?,
        isActive: Bool,
        cancelAssistance: () -> Void
    ) -> Item? {
        guard let item, isActive else { return nil }
        cancelAssistance()
        return item
    }

    static func beginSmartFill(
        cancelReceipt: () -> Void,
        cancelAssistance: () -> Void,
        start: () -> Void
    ) {
        cancelReceipt()
        cancelAssistance()
        start()
    }

    static func applyReceiptCategory(
        invalidateAssistance: () -> Void,
        mutation: () -> Void
    ) {
        invalidateAssistance()
        mutation()
    }
}

enum QuickLogOccurrencePolicy {
    static func shouldRefresh(
        hasTransactionContent: Bool,
        dateWasEdited: Bool,
        sourceCaptureID: UUID?
    ) -> Bool {
        !hasTransactionContent && !dateWasEdited && sourceCaptureID == nil
    }
}

/// Keeps the Quick Log presentation aligned with the ledger authorization
/// boundary. A restricted account is never an ordinary expense source: its
/// full debit must be governed by the one prepaid plan that owns it.
enum QuickLogAllowanceSourcePolicy {
    static func planIsEligible(
        _ plan: AllowancePlan,
        for sourceAccount: LedgerAccount
    ) -> Bool {
        guard sourceAccount.accountType == .restrictedAllowance else {
            return true
        }
        return plan.fundingMode == .prepaidAsset
            && plan.linkedAccountID == sourceAccount.id
    }

    static func canCommitExpense(
        sourceAccount: LedgerAccount,
        hasAllowanceSelection: Bool,
        selectedPlan: AllowancePlan?,
        total: Money,
        application: Money?
    ) -> Bool {
        guard hasAllowanceSelection else {
            return sourceAccount.accountType != .restrictedAllowance
        }
        guard let selectedPlan,
              planIsEligible(selectedPlan, for: sourceAccount),
              let application,
              application.amount > .zero,
              application.currency == total.currency else {
            return false
        }
        guard sourceAccount.accountType == .restrictedAllowance else {
            return true
        }
        return application == total
    }
}

/// Identity of one asynchronous prepaid funding read. Including the exact plan
/// and projection revisions prevents an older account/date result from being
/// reused after any financial context changes.
struct QuickLogPrepaidFundingRequest: Equatable, Sendable {
    let plan: AllowancePlan
    let sourceAccountID: UUID
    let occurredAt: Date
    let journalProjectionRevision: UInt64
    let logicalBookRevision: UInt64
}

struct QuickLogPrepaidFundingLoad: Equatable, Sendable {
    let request: QuickLogPrepaidFundingRequest
    let remaining: AllowanceRemainingAvailability
}

enum QuickLogSuggestionPolicy {
    static func shouldPrefillReceiptCandidate(
        confidence: CaptureConfidence?,
        fieldIsUnchanged: Bool
    ) -> Bool {
        fieldIsUnchanged && confidence != nil && confidence != .low
    }

    static func shouldPrefillHistorySuggestion(
        confidence: CaptureConfidence,
        fieldWasEdited: Bool,
        parserSuppliedValue: Bool,
        hasFixedDefault: Bool = false,
        usedPayeeHistory: Bool = true
    ) -> Bool {
        confidence == .high
            && !fieldWasEdited
            && !parserSuppliedValue
            && !hasFixedDefault
            && usedPayeeHistory
    }

    static func receiptContextIsCurrent(
        scannedKind: QuickLogKind,
        currentKind: QuickLogKind
    ) -> Bool {
        scannedKind == currentKind
    }

    static func receiptCategoryIsCompatible(
        _ category: LedgerAccount,
        with kind: QuickLogKind
    ) -> Bool {
        guard !category.isArchived, category.systemRole == nil else {
            return false
        }
        switch kind {
        case .expense, .refund:
            return category.kind == .expense
        case .income:
            return category.kind == .income
        case .transfer:
            return false
        }
    }
}

enum QuickLogDuplicateReviewPolicy {
    static func historyDate(
        for entry: JournalEntry,
        calendar: Calendar
    ) -> Date {
        entry.originContext.attributedDate(in: calendar) ?? entry.occurredAt
    }
}

enum QuickLogFieldFocus: Hashable {
    case amount
    case destinationAmount
    case smartEntry
    case payee
    case note
    case splitAmount(UUID)
    case splitMemo(UUID)

    var splitLineID: UUID? {
        switch self {
        case let .splitAmount(id), let .splitMemo(id):
            return id
        case .amount, .destinationAmount, .smartEntry, .payee, .note:
            return nil
        }
    }
}

enum QuickLogFocusScrollPolicy {
    /// SwiftUI publishes focus before the keyboard's final safe-area inset is
    /// stable. Repeating the scroll after the animation keeps the last row and
    /// split memo above the keyboard on compact devices.
    static let layoutSettlingNanoseconds: UInt64 = 360_000_000

    /// Where a focused field lands. The list's centre is measured as if the
    /// keypad were absent, which left lower fields (Smart Entry, its Fill
    /// button) behind the keypad and the pinned Save bar; the upper third is
    /// visible above every keypad.
    static let anchor = UnitPoint(x: 0.5, y: 0.3)

    /// The row id to scroll to. A Form resolves `scrollTo` by row, so a
    /// split line's amount and memo both scroll to that line's row.
    static func target(for focus: QuickLogFieldFocus?) -> QuickLogFieldFocus? {
        if case .splitMemo(let lineID) = focus { return .splitAmount(lineID) }
        return focus
    }
}

struct QuickLogEntryView: View {
    static let receiptSignposter = OSSignposter(
        subsystem: "com.laiwenkang.MoneyUp",
        category: "QuickLogReceipt"
    )

    struct ReceiptScanBaseline: Equatable {
        let kind: QuickLogKind
        let amountText: String
        let occurredAt: Date
        let dateWasEdited: Bool
        let payee: String
        let note: String
        let accountID: UUID?
        let categoryID: UUID?
    }

    struct PendingDuplicateReview {
        let queryFingerprint: String
        let match: CaptureDuplicateMatch
        let historyDate: Date?
        let projectionRevision: UInt64
        let draft: QuickLogDraft
    }

    @Environment(\.bankEntrySeed) var bankEntrySeed
    @Environment(\.dismiss) var dismiss
    @Environment(\.moneyUpReduceMotion) var accessibilityReduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) var isVoiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) var isSwitchControlEnabled
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(AppModel.self) var model
    @AppStorage(MoneyAmountPrivacy.storageKey)
    var hidesAmounts = MoneyAmountPrivacy.defaultHidesAmounts
    @FocusState var focusedField: QuickLogFieldFocus?

    @Binding var kind: QuickLogKind
    let dismissAfterSave: Bool
    let isActive: Bool
    let launchRequest: QuickLogRouteRequest?
    let onRequestHandled: @MainActor (QuickLogRouteRequest) -> Void
    let onNavigate: @MainActor (QuickLogNavigationDestination) -> Void

    @State var batch: QuickLogBatch?
    @State var pendingBatchRemoval: QuickLogDraft?
    @State var smartState = QuickLogSmartState()
    @State var clearRecovery: QuickLogClearRecovery?
    @State var smartParseCoordinator = QuickLogParseCoordinator()
    @State var smartParseTask: Task<Void, Never>?
    @State var smartParseRequestID = UUID()
    @State var isParsingSmartEntry = false
    @State var evidencePreparationGeneration: UInt64 = 0
    @State var clearedEvidence: QuickLogClearedEvidence?
    @State var amountText = ""
    @State var destinationAmountText = ""
    @State var accountID: UUID?
    @State var destinationAccountID: UUID?
    @State var categoryID: UUID?
    @State var accountWasEdited = false
    @State var categoryWasEdited = false
    @State var occurredAt = Date()
    @State var userActionTimeContext = UserActionTimeContext()
    @State var dateWasEdited = false
    @State var payee = ""
    @State var note = ""
    @State var isAddingAccount = false
    @State var isCheckingDuplicates = false
    @State var isSaving = false
    @State var isClearingDraft = false
    @State var pendingDraftClear: QuickLogDraft?
    @State var errorMessage: String?
    @State var smartText = ""
    @State var photoItem: PhotosPickerItem?
    @State var isScanning = false
    @State var smartMessage: String?
    @State var lastSavedEntryID: UUID?
    @State var savedEntryForEditing: JournalEntry?
    @State var openingSavedEntryID: UUID?
    @State var isUndoing = false
    @State var successFeedback = 0
    /// Undo succeeded; the banner says so briefly before it leaves.
    @State var showsUndoneConfirmation = false
    /// The last saved form, while its Undo is offered (see `undo(entryID:)`).
    @State var savedForm: QuickLogSavedForm?
    @State var hasRestoredDraft = false
    @State var handledRequestID: UInt64 = 0
    @State var isPresentingReceiptPicker = false
    @State var isPresentingReceiptFilePicker = false
    @State var isPresentingEvidencePhotoPicker = false
    @State var isPresentingEvidencePDFPicker = false
    @State var isHandlingFocusedLaunch = false
    @State var isConfirmingDraftSwitch = false
    @State var pendingLaunchRequest: QuickLogRouteRequest?
    @State var isShowingOptionalDetails = false
    /// Log's "More details" row, folded until the person opens it.
    @State var isShowingEntryDetails = false
    @State var isAddingCategory = false
    @State var isManagingCategories = false
    @State var receiptScanTask: Task<Void, Never>?
    @State var receiptScanGeneration = 0
    @State var receiptScanBaseline: ReceiptScanBaseline?
    @State var receiptProtectedFields = Set<PartialKeyPath<QuickLogDraft>>()
    @State var receiptResult: ReceiptParseResult?
    @State var historyPreloadBookRevision: UInt64?
    @State var historyPreloads: [HistoryPreloadSuggestion] = []
    @State var isEnteringManualRate = false
    @State var isConvertingCurrency = false
    @State var lastSavedAmountLabel: String?
    @State var lastSavedCategoryID: UUID?
    @State var lastSavedFavouriteCandidate: QuickLogFavourite?
    @State var isNamingFavourite = false
    @State var expandedSaveID: UUID?
    @State var captureSuggestionResult: CaptureSuggestionResult?
    @State var captureSuggestionTask: Task<Void, Never>?
    @State var captureSuggestionGeneration = 0
    @State var onDeviceAssistanceCoordinator = QuickLogAssistanceCoordinator()
    @State var onDeviceAssistanceTask: Task<Void, Never>?
    @State var onDeviceAssistance: QuickLogAssistancePresentation?
    @State var pendingDuplicateReview: PendingDuplicateReview?
    @State var preservesCaptureSuggestionsAcrossNextKindChange = false
    @State var autoAppliedAccountSuggestionID: UUID?
    @State var autoAppliedCategorySuggestionID: UUID?
    @State var splitLines: [QuickLogSplitDraftLine] = []
    @State var selectedAllowanceID: UUID?
    @State var prepaidFundingLoad: QuickLogPrepaidFundingLoad?
    /// Provenance for a draft promoted from the lock-safe capture inbox. This
    /// must survive every edit so AppModel can complete the cross-store
    /// exact-once handoff instead of treating the edited draft as unrelated.
    @State var sourceCaptureID: UUID?
    /// Transient image bytes. They are intentionally absent from QuickLogDraft
    /// and reach persistence only when the user turns on receipt retention.
    @State var receiptAttachmentData: Data?
    @State var retainReceiptAttachment = false
    @State var receiptRetentionMessage: String?
    @State var evidencePhotoItems: [PhotosPickerItem] = []
    @State var attachmentDrafts: [ReceiptAttachmentDraft] = []
    @State var isPreparingEvidence = false
    @State var evidenceMessage: String?
    @State var evidencePreparationTask: Task<Void, Never>?

    var amount: Decimal? {
        guard let value = moneyAmount(from: amountText, currency: selectedAccountCurrency),
              value > .zero else { return nil }
        if let currency = selectedAccountCurrency,
           !MonetaryInputPolicy.accepts(value, currency: currency) {
            return nil
        }
        return value
    }

    var masksPrimaryAmount: Bool {
        hidesAmounts && focusedField != .amount && !amountText.isEmpty
    }

    var masksDestinationAmount: Bool {
        hidesAmounts
            && focusedField != .destinationAmount
            && !destinationAmountText.isEmpty
    }

    var retainedEntryChoiceIDs: Set<UUID> {
        guard draftSnapshot.hasUserEdits else { return [] }
        return Set(([accountID, destinationAccountID, categoryID]
            + splitLines.map(\.categoryID)).compactMap { $0 })
    }

    var recordingInputAccounts: [LedgerAccount] {
        LedgerEntryChoices.visible(model.accounts, preserving: retainedEntryChoiceIDs)
    }

    var recordingAccounts: [LedgerAccount] {
        LedgerEntryChoices.visible(model.userAccounts, preserving: retainedEntryChoiceIDs)
    }

    var recordingExpenseCategories: [LedgerAccount] {
        LedgerEntryChoices.visible(model.expenseCategories, preserving: retainedEntryChoiceIDs)
    }

    var recordingIncomeCategories: [LedgerAccount] {
        LedgerEntryChoices.visible(model.incomeCategories, preserving: retainedEntryChoiceIDs)
    }

    var categories: [LedgerAccount] {
        kind == .income ? recordingIncomeCategories : recordingExpenseCategories
    }

    /// The chosen account's words, as the account picker lists them.
    func accountChoiceLabel(for id: UUID?, in choices: [LedgerAccount]) -> String {
        choices.first { $0.id == id }.map(accountCurrencyLabel) ?? AppLocalization.string("quick_log.choose_account")
    }

    /// The chosen category's words, as the category picker lists them.
    func categoryChoiceLabel(for id: UUID?) -> String {
        categories.first { $0.id == id }.map { model.categoryPathName(for: $0.id) }
            ?? AppLocalization.string("quick_log.choose_category")
    }

    /// A restricted allowance account may receive a top-up, but it is never a
    /// generic transfer source. Allowance expenses authorize their own debit
    /// later in the model layer, so non-transfer entry keeps the full list.
    var sourceAccounts: [LedgerAccount] {
        // A reviewed amount is denominated in the source currency. Changing
        // its account must not silently re-label MYR as SGD or vice versa.
        if let bankEntrySeed {
            return recordingAccounts.filter {
                $0.currency == bankEntrySeed.account.currency && $0.accountType != .restrictedAllowance
            }
        }
        guard kind == .transfer else { return recordingAccounts }
        return recordingAccounts.filter { $0.accountType != .restrictedAllowance }
    }

    var categoryKind: LedgerAccountKind {
        kind == .income ? .income : .expense
    }

    var captureCalendar: Calendar {
        userActionTimeContext.calendar
    }

    var selectedAccountCurrency: CurrencyCode? {
        selectedSourceAccount?.currency
    }

    var selectedSourceAccount: LedgerAccount? {
        sourceAccounts.first(where: { $0.id == accountID })
    }

    var selectedDestinationCurrency: CurrencyCode? {
        model.userAccounts.first(where: { $0.id == destinationAccountID })?.currency
    }

    var isForeignCurrencyTransfer: Bool {
        kind == .transfer
            && selectedAccountCurrency != nil
            && selectedDestinationCurrency != nil
            && selectedAccountCurrency != selectedDestinationCurrency
    }

    var destinationAmount: Decimal? {
        guard let value = moneyAmount(from: destinationAmountText, currency: selectedDestinationCurrency),
              value > .zero else {
            return nil
        }
        if let currency = selectedDestinationCurrency,
           !MonetaryInputPolicy.accepts(value, currency: currency) {
            return nil
        }
        return value
    }

    func monetaryInputError(
        text: String,
        currency: CurrencyCode?,
        isEditing: Bool = false
    ) -> String? {
        // The transaction editor applies the same rule and wording.
        MoneyInputIssue.of(text, currency: currency, isEditing: isEditing)?.message
    }

    var splitRemainder: Decimal? {
        guard let amount,
              let currency = selectedAccountCurrency,
              let total = try? Money(amount, currency: currency),
              let lines = try? transactionSplitLines(currency: currency),
              let remainder = try? TransactionSplitCalculator.remainder(
                total: total,
                lines: lines
              ) else { return nil }
        return remainder.amount
    }

    var splitLinesAreValid: Bool {
        guard let amount,
              let currency = selectedAccountCurrency,
              let total = try? Money(amount, currency: currency),
              let lines = try? transactionSplitLines(currency: currency),
              lines.allSatisfy({ line in
                  categories.contains(where: {
                      $0.id == line.categoryAccountID
                  }) && currency.supports(line.amount.amount)
              }) else { return false }
        do {
            try TransactionSplitCalculator.validate(total: total, lines: lines)
            return true
        } catch {
            return false
        }
    }

    var historicalFXConversion: DerivedValue<HistoricalCurrencyConversion?> {
        guard isForeignCurrencyTransfer,
              let amount,
              let source = selectedAccountCurrency,
              let destination = selectedDestinationCurrency else {
            return .available(nil)
        }
        do {
            return .available(
                try model.historicalConversion(
                    amount: amount,
                    from: source,
                    to: destination,
                    occurredAt: occurredAt
                )
            )
        } catch {
            DerivedValueDiagnostics.record(
                .amountCalculationFailed,
                operation: "quick-log-historical-conversion",
                error: error
            )
            return .unavailable(.amountCalculationFailed)
        }
    }

    var canSave: Bool { saveBlocker == nil }

    /// What still stands between this entry and Save, in the order the form
    /// is filled. Save is enabled exactly when there is nothing, and a dimmed
    /// Save tells VoiceOver which one it is.
    var saveBlocker: QuickLogSaveBlocker? {
        guard !isScanning, !isCheckingDuplicates, !isClearingDraft, !isParsingSmartEntry else {
            return .busy
        }
        guard !smartState.blocksSave else { return .smartEntry }
        guard let amount else { return .amount }
        guard let accountID, let sourceAccount = selectedSourceAccount else { return .account }
        switch kind {
        case .expense, .income, .refund:
            if splitLines.isEmpty {
                guard categories.contains(where: { $0.id == categoryID }) else { return .category }
            } else {
                guard splitLinesAreValid else { return .split }
            }
            guard kind == .expense else { return nil }
            guard let currency = sourceAccount.currency,
                  let total = try? Money(
                amount,
                currency: currency
            ) else { return .amount }
            return QuickLogAllowanceSourcePolicy.canCommitExpense(
                sourceAccount: sourceAccount,
                hasAllowanceSelection: selectedAllowanceID != nil,
                selectedPlan: selectedAllowancePlan,
                total: total,
                application: selectedAllowanceApplication
            ) ? nil : .allowance
        case .transfer:
            guard let destinationAccountID, destinationAccountID != accountID else { return .destination }
            return !isForeignCurrencyTransfer || destinationAmount != nil ? nil : .receivedAmount
        }
    }

    var title: LocalizedStringKey {
        dismissAfterSave ? "quick_log.title" : "tab.log"
    }
}
