import MoneyUpCore
import MoneyUpPersistence
import PhotosUI
import SwiftUI
import UIKit

struct EditableEntryValues {
    let kind: QuickLogKind
    let amount: Decimal
    let destinationAmount: Decimal?
    let accountID: UUID
    let destinationAccountID: UUID?
    let categoryID: UUID?
    let splitLines: [QuickLogSplitDraftLine]

    init?(entry: JournalEntry, accounts: [LedgerAccount]) {
        let userIDs = Set(accounts.filter {
            ($0.kind == .asset || $0.kind == .liability)
                && $0.systemRole == nil
        }.map(\.id))
        let expenseIDs = Set(accounts.filter {
            $0.kind == .expense && $0.systemRole == nil
        }.map(\.id))
        let incomeIDs = Set(accounts.filter {
            $0.kind == .income && $0.systemRole == nil
        }.map(\.id))

        switch entry.kind {
        case .expense:
            let categories = entry.postings.filter { expenseIDs.contains($0.accountID) }
            guard let category = categories.first, let account = entry.postings.first(where: {
                userIDs.contains($0.accountID)
            }), let combinedAmount = try? Self.total(of: categories) else { return nil }
            kind = category.money.amount < .zero ? .refund : .expense
            amount = combinedAmount
            destinationAmount = nil
            accountID = account.accountID
            destinationAccountID = nil
            categoryID = category.accountID
            splitLines = categories.count > 1 ? categories.map {
                QuickLogSplitDraftLine(
                    id: $0.id,
                    categoryID: $0.accountID,
                    amountText: editableAmount(abs($0.money.amount)),
                    memo: $0.memo ?? ""
                )
            } : []
        case .income:
            let categories = entry.postings.filter { incomeIDs.contains($0.accountID) }
            guard let category = categories.first, let account = entry.postings.first(where: {
                userIDs.contains($0.accountID)
            }), let combinedAmount = try? Self.total(of: categories) else { return nil }
            kind = .income
            amount = combinedAmount
            destinationAmount = nil
            accountID = account.accountID
            destinationAccountID = nil
            categoryID = category.accountID
            splitLines = categories.count > 1 ? categories.map {
                QuickLogSplitDraftLine(
                    id: $0.id,
                    categoryID: $0.accountID,
                    amountText: editableAmount(abs($0.money.amount)),
                    memo: $0.memo ?? ""
                )
            } : []
        case .transfer:
            let userPostings = entry.postings.filter { userIDs.contains($0.accountID) }
            guard let source = userPostings.first(where: { $0.money.amount < .zero }),
                  let destination = userPostings.first(where: { $0.money.amount > .zero })
            else { return nil }
            kind = .transfer
            amount = abs(source.money.amount)
            destinationAmount = abs(destination.money.amount)
            accountID = source.accountID
            destinationAccountID = destination.accountID
            categoryID = nil
            splitLines = []
        case .adjustment, .investment:
            return nil
        }
    }

    private static func total(of postings: [Posting]) throws -> Decimal {
        var result = Decimal.zero
        for posting in postings {
            result = try CheckedDecimal.adding(
                result,
                abs(posting.money.amount)
            )
        }
        return result
    }
}

struct TransactionEditView: View {
    @Environment(\.moneyUpReduceMotion) var reduceMotion
    enum FieldFocus: Hashable {
        case amount
        case destinationAmount
        case payee
        case note
        case splitAmount(UUID)
        case splitMemo(UUID)

        /// Accessibility-size split notes occupy their own Form row.
        /// At standard sizes the amount and memo share a single row.
        func scrollTarget(separateSplitMemo: Bool) -> Self {
            if !separateSplitMemo, case let .splitMemo(lineID) = self { return .splitAmount(lineID) }
            return self
        }
    }

    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(AppModel.self) var model

    let entry: JournalEntry
    @State var kind: QuickLogKind
    @State var amountText: String
    @State var destinationAmountText: String
    @State var accountID: UUID?
    @State var destinationAccountID: UUID?
    @State var categoryID: UUID?
    @State var splitLines: [QuickLogSplitDraftLine]
    @State var isSplitTransaction: Bool
    @State var occurredAt: Date
    @State var userActionTimeContext = UserActionTimeContext()
    @State var payee: String
    @State var note: String
    @State var initialDraftSignature: [String]?
    @State var isSaving = false
    @State var errorMessage: String?
    @State var isConfirmingDelete = false
    @State var isConfirmingClaimInvalidation = false
    @State var pendingAttachmentDeletionID: UUID?
    @State var isConfirmingAttachmentDelete = false
    @State var attachmentImages: [UUID: UIImage] = [:]
    @State var attachmentLoadFailures = Set<UUID>()
    @State var attachmentLoadTokens: [UUID: UUID] = [:]
    @State var evidencePhotoItems: [PhotosPickerItem] = []
    @State var pendingEvidence: [ReceiptAttachmentDraft] = []
    @State var isPreparingEvidence = false
    @State var isPresentingEvidencePhotoPicker = false
    @State var isPresentingEvidencePDFPicker = false
    @State var evidencePreparationTask: Task<Void, Never>?
    @State var evidenceMessage: String?
    @AppStorage(MoneyAmountPrivacy.storageKey)
    var hidesAmounts = MoneyAmountPrivacy.defaultHidesAmounts
    @FocusState var focusedField: FieldFocus?

    let isEditable: Bool

    var captureCalendar: Calendar {
        userActionTimeContext.calendar
    }

    init(entry: JournalEntry) {
        self.entry = entry
        // The real extraction runs once the environment model is available.
        _kind = State(initialValue: .expense)
        _amountText = State(initialValue: "")
        _destinationAmountText = State(initialValue: "")
        _accountID = State(initialValue: nil)
        _destinationAccountID = State(initialValue: nil)
        _categoryID = State(initialValue: nil)
        _splitLines = State(initialValue: [])
        _isSplitTransaction = State(
            initialValue: (entry.kind == .expense || entry.kind == .income)
                && entry.postings.count > 2
        )
        _occurredAt = State(initialValue: entry.occurredAt)
        _payee = State(initialValue: entry.payee ?? "")
        _note = State(initialValue: entry.note ?? "")
        isEditable = entry.kind == .expense || entry.kind == .income || entry.kind == .transfer
    }

    var originalLedgerItemIDs: Set<UUID> {
        Set(entry.postings.map(\.accountID))
    }

    /// Active choices plus the archived, user-owned choices already present on
    /// this historical entry. System accounts never enter an edit picker.
    private var retainedEntryChoiceIDs: Set<UUID> {
        originalLedgerItemIDs.union(([accountID, destinationAccountID, categoryID]
            + splitLines.map(\.categoryID)).compactMap { $0 })
    }

    var editableUserAccounts: [LedgerAccount] {
        LedgerEntryChoices.visible(model.accounts, preserving: retainedEntryChoiceIDs).filter { account in
            (account.kind == .asset || account.kind == .liability)
                && account.systemRole == nil
                && (!account.isArchived || originalLedgerItemIDs.contains(account.id))
        }
    }

    var editableSourceAccounts: [LedgerAccount] {
        guard kind == .transfer else { return editableUserAccounts }
        return editableUserAccounts.filter {
            $0.accountType != .restrictedAllowance
        }
    }

    var categories: [LedgerAccount] {
        let expectedKind: LedgerAccountKind = kind == .income ? .income : .expense
        return LedgerEntryChoices.visible(model.accounts, preserving: retainedEntryChoiceIDs).filter { category in
            category.kind == expectedKind
                && category.systemRole == nil
                && (!category.isArchived || originalLedgerItemIDs.contains(category.id))
        }
    }

    func editorLabel(for item: LedgerAccount) -> String {
        let named = accountCurrencyLabel(item)
        guard item.isArchived else { return named }
        return "\(named) (\(AppLocalization.string("lifecycle.archived")))"
    }

    /// The chosen account's or category's words, as its picker lists them.
    func editorValue(for id: UUID?, in choices: [LedgerAccount], empty emptyKey: String) -> String {
        choices.first { $0.id == id }.map { editorLabel(for: $0) } ?? AppLocalization.string(emptyKey)
    }

    var sourceCurrency: CurrencyCode? {
        editableSourceAccounts.first(where: { $0.id == accountID })?.currency
    }

    var destinationCurrency: CurrencyCode? {
        editableUserAccounts.first(where: { $0.id == destinationAccountID })?.currency
    }

    var needsDestinationAmount: Bool {
        kind == .transfer && sourceCurrency != destinationCurrency
            && sourceCurrency != nil && destinationCurrency != nil
    }

    var splitRemainder: Decimal? {
        guard let amount = editedAmount(amountText, currency: sourceCurrency),
              amount > .zero,
              let currency = sourceCurrency,
              let total = try? Money(amount, currency: currency),
              let lines = try? transactionSplitLines(currency: currency),
              let remainder = try? TransactionSplitCalculator.remainder(
                total: total,
                lines: lines
              ) else { return nil }
        return remainder.amount
    }

    var splitLinesAreValid: Bool {
        guard isSplitTransaction,
              let amount = editedAmount(amountText, currency: sourceCurrency),
              let currency = sourceCurrency,
              let total = try? Money(amount, currency: currency),
              let lines = try? transactionSplitLines(currency: currency),
              lines.allSatisfy({ line in
                  categories.contains(where: {
                      $0.id == line.categoryAccountID
                  })
              }),
              TransactionEditSplitAmountPolicy.accepts(
                  lines, currency: currency, preserving: entry
              ) else { return false }
        do {
            try TransactionSplitCalculator.validate(total: total, lines: lines)
            return true
        } catch {
            return false
        }
    }

    var canSave: Bool {
        guard isEditable,
              editedAmount(amountText, currency: sourceCurrency).map({ $0 > .zero }) == true,
              MoneyInputIssue.of(amountText, currency: sourceCurrency, preservedAmounts: preservedAmounts) == nil,
              let accountID,
              editableSourceAccounts.contains(where: { $0.id == accountID }) else {
            return false
        }
        if kind == .transfer {
            guard let destinationAccountID,
                  destinationAccountID != accountID,
                  editableUserAccounts.contains(where: {
                      $0.id == destinationAccountID
                  }) else { return false }
            return !needsDestinationAmount
                || (editedAmount(destinationAmountText, currency: destinationCurrency).map { $0 > .zero } == true
                    && MoneyInputIssue.of(
                        destinationAmountText, currency: destinationCurrency, preservedAmounts: preservedAmounts
                    ) == nil)
        }
        if isSplitTransaction { return splitLinesAreValid }
        return categories.contains { $0.id == categoryID }
    }

    var attachmentMetadata: [ReceiptAttachmentMetadata] {
        model.receiptAttachmentMetadata.filter { $0.entryID == entry.id }
    }

    private func splitMemoField(lineID: UUID, index: Int) -> some View {
        TextField(
            "quick_log.split_memo",
            text: Binding(
                get: {
                    splitLines.first(where: { $0.id == lineID })?.memo ?? ""
                },
                set: { value in
                    updateSplitLine(lineID) { $0.memo = value }
                }
            )
        )
        .font(.caption)
        .focused($focusedField, equals: .splitMemo(lineID))
        .accessibilityLabel(
            Text(
                String(
                    format: AppLocalization.string("quick_log.split_memo_numbered"),
                    index + 1
                )
            )
        )
    }

    @ViewBuilder
    var splitEditor: some View {
        Menu {
            Button {
                applyEqualSplit()
            } label: {
                Label("quick_log.split_equal", systemImage: "equal.circle")
            }
            Button {
                rebalanceUnlockedSplits()
            } label: {
                Label("quick_log.split_balance_unlocked", systemImage: "scale.3d")
            }
            if splitLines.count == 2 {
                Button("quick_log.split_50_50") { applyPercentageSplit([50, 50]) }
                Button("quick_log.split_60_40") { applyPercentageSplit([60, 40]) }
                Button("quick_log.split_70_30") { applyPercentageSplit([70, 30]) }
            }
        } label: {
            Label("quick_log.split_assistant", systemImage: "wand.and.stars")
        }
        .disabled(editedAmount(amountText, currency: sourceCurrency) == nil || sourceCurrency == nil)

        ForEach(Array(splitLines.enumerated()), id: \.element.id) { index, line in
            let lineID = line.id
            let lineValidationMessage = amountIssue(
                line.amountText, currency: sourceCurrency, field: .splitAmount(lineID)
            )?.message
            let masksLineAmount = hidesAmounts
                && focusedField != .splitAmount(lineID)
                && !line.amountText.isEmpty
            let amountAccessibilityLabel = String(
                format: AppLocalization.string("quick_log.split_amount_numbered"),
                index + 1
            )
            VStack(alignment: .leading, spacing: 8) {
                Picker(
                    "quick_log.split_category",
                    selection: Binding(
                        get: {
                            splitLines.first(where: { $0.id == lineID })?.categoryID
                        },
                        set: { value in
                            updateSplitLine(lineID) { $0.categoryID = value }
                        }
                    )
                ) {
                    ForEach(categories) { category in
                        Text(verbatim: editorLabel(for: category))
                            .tag(Optional(category.id))
                    }
                }
                .accessibilityLabel(
                    Text(
                        String(
                            format: AppLocalization.string("quick_log.split_category_numbered"),
                            index + 1
                        )
                    )
                )

                HStack {
                    TextField(
                        "quick_log.split_amount",
                        text: Binding(
                            get: {
                                splitLines.first(where: { $0.id == lineID })?.amountText
                                    ?? ""
                            },
                            set: { value in
                                updateSplitLine(lineID) { $0.amountText = value }
                            }
                        )
                    )
                    .moneyAmountKeyboard(currency: sourceCurrency)
                    .focused($focusedField, equals: .splitAmount(lineID))
                    .moneyUpFieldValidation(lineValidationMessage)
                    .accessibilityLabel(Text(amountAccessibilityLabel))
                    .moneyUpPrivateAmountInput(
                        masked: masksLineAmount,
                        accessibilityLabel: Text(amountAccessibilityLabel)
                    ) {
                        focusedField = .splitAmount(lineID)
                    }
                    if let sourceCurrency {
                        Text(sourceCurrency.value).foregroundStyle(.moneyUpSecondary)
                    }
                    Button {
                        updateSplitLine(lineID) { $0.isLocked.toggle() }
                    } label: {
                        Image(systemName: line.isLocked ? "lock.fill" : "lock.open")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(line.isLocked ? Color.accentColor : Color.secondary)
                    .accessibilityLabel(
                        line.isLocked
                            ? Text("quick_log.split_unlock")
                            : Text("quick_log.split_lock")
                    )
                    if splitLines.count > 2 {
                        Button(role: .destructive) {
                            splitLines.removeAll { $0.id == lineID }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(
                            Text(
                                String(
                                    format: AppLocalization.string(
                                        "quick_log.split_remove_numbered"
                                    ),
                                    index + 1
                                )
                            )
                        )
                    }
                }
                if let lineValidationMessage {
                    MoneyUpFieldError(message: lineValidationMessage)
                }

                if !dynamicTypeSize.isAccessibilitySize {
                    splitMemoField(lineID: lineID, index: index)
                }
            }
            .padding(.vertical, 4)
            .id(FieldFocus.splitAmount(lineID))

            // On a short phone the category, amount and note together can
            // exceed the space between the navigation bar and Save. Give
            // the note a real row so focus can scroll to the note itself.
            if dynamicTypeSize.isAccessibilitySize {
                splitMemoField(lineID: lineID, index: index)
                    .id(FieldFocus.splitMemo(lineID))
            }
        }

        Button {
            splitLines.append(
                QuickLogSplitDraftLine(categoryID: categoryID ?? categories.first?.id)
            )
        } label: {
            Label("quick_log.split_add", systemImage: "plus.circle")
        }
        .disabled(splitLines.count >= QuickLogDraft.maximumSplitLineCount)

        if let remainder = splitRemainder, let sourceCurrency {
            LabeledContent("quick_log.split_remainder") {
                Text(
                    "\(MoneyAmountPrivacy.protected(editableAmount(remainder))) "
                        + sourceCurrency.value
                )
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(remainder == .zero ? Color.moneyUpPositive : Color.moneyUpDanger)
            }
            .accessibilityHint(
                remainder == .zero
                    ? Text("quick_log.split_balanced")
                    : Text("quick_log.split_not_balanced")
            )
        }
    }

    func updateSplitLine(
        _ lineID: UUID,
        update: (inout QuickLogSplitDraftLine) -> Void
    ) {
        guard let index = splitLines.firstIndex(where: { $0.id == lineID }) else {
            return
        }
        update(&splitLines[index])
    }

    func applyEqualSplit() {
        guard let value = editedAmount(amountText, currency: sourceCurrency),
              let currency = sourceCurrency,
              let amounts = try? TransactionSplitCalculator.equalAmounts(
                total: Money(value, currency: currency),
                count: splitLines.count
              ) else {
            errorMessage = AppLocalization.string("split.error.allocation")
            return
        }
        applySplitAllocations(amounts)
    }

    func rebalanceUnlockedSplits() {
        guard let value = editedAmount(amountText, currency: sourceCurrency),
              let currency = sourceCurrency else { return }
        let current: [Money?] = splitLines.map { line in
            guard let value = editedAmount(line.amountText, currency: currency) else { return nil }
            return try? Money(value, currency: currency)
        }
        guard let amounts = try? TransactionSplitCalculator.rebalancedAmounts(
            total: Money(value, currency: currency),
            current: current,
            locked: splitLines.map(\.isLocked)
        ) else {
            errorMessage = AppLocalization.string("split.error.allocation")
            return
        }
        applySplitAllocations(amounts)
    }

    func applyPercentageSplit(_ percentages: [Decimal]) {
        guard let value = editedAmount(amountText, currency: sourceCurrency),
              let currency = sourceCurrency,
              let amounts = try? TransactionSplitCalculator.percentageAmounts(
                total: Money(value, currency: currency),
                percentages: percentages
              ) else {
            errorMessage = AppLocalization.string("split.error.allocation")
            return
        }
        applySplitAllocations(amounts)
    }

    func applySplitAllocations(_ amounts: [Money]) {
        guard amounts.count == splitLines.count else { return }
        for index in splitLines.indices {
            splitLines[index].amountText = editableAmount(amounts[index].amount)
        }
        errorMessage = nil
    }
}

extension TransactionEditView {
    var draftSignature: [String] {
        [kind.rawValue, amountText, destinationAmountText,
         accountID?.uuidString ?? "", destinationAccountID?.uuidString ?? "",
         categoryID?.uuidString ?? "", String(isSplitTransaction),
         String(occurredAt.timeIntervalSinceReferenceDate), payee, note]
        + splitLines.flatMap { [$0.id.uuidString, $0.categoryID?.uuidString ?? "", $0.amountText, $0.memo] }
        + pendingEvidence.map { $0.id.uuidString }
    }

    /// An edited amount. Text written past the currency's minor units is a
    /// misread ("25.000" in IDR is twenty-five thousand) unless it is one of
    /// this entry's untouched legacy amounts, which the model preserves.
    func editedAmount(_ text: String, currency: CurrencyCode?) -> Decimal? {
        TransactionEditAmountPolicy.amount(from: text, currency: currency, preservedAmounts: preservedAmounts)
    }

    /// This entry's stored amounts, which save unchanged even if written
    /// under older limits. Compared with `==`, never hashed: "1.50" and "1.5"
    /// are the same amount in different decimal representations.
    var preservedAmounts: [Decimal] {
        entry.postings.map { abs($0.money.amount) }
    }

    /// Why an amount field cannot be saved, by the rule Log uses. A prefix
    /// still being typed in the focused field is not an error yet.
    func amountIssue(_ text: String, currency: CurrencyCode?, field: FieldFocus) -> MoneyInputIssue? {
        MoneyInputIssue.of(
            text, currency: currency, isEditing: focusedField == field, preservedAmounts: preservedAmounts
        )
    }

    var hasUnsavedChanges: Bool {
        initialDraftSignature.map { $0 != draftSignature } ?? false
    }
}

/// The amount the editor saves for the text in an amount field. Pure, so the
/// load -> show -> save round trip is testable without a view.
enum TransactionEditAmountPolicy {
    static func amount(
        from text: String,
        currency: CurrencyCode?,
        preservedAmounts: [Decimal],
        locale: Locale = .current
    ) -> Decimal? {
        if let value = moneyAmount(from: text, currency: currency, locale: locale) { return value }
        return decimalAmount(from: text, locale: locale).flatMap { value in
            preservedAmounts.contains(value) ? value : nil
        }
    }
}

/// What a tap on the editor's Save does. Saving rewrites the entry under a new
/// identity with a revision record and a "Last edited" date, so an unchanged
/// form only closes; a second tap while a save runs, or a tap while an input
/// method is still composing a word, never writes.
enum TransactionEditSaveAction: Equatable {
    case ignore
    case finishComposition
    case close
    case write
}

enum TransactionEditSavePolicy {
    static func action(isSaving: Bool, hasMarkedText: Bool, hasChanges: Bool) -> TransactionEditSaveAction {
        if isSaving { return .ignore }
        // A word being composed is an edit the form does not hold yet.
        if hasMarkedText { return .finishComposition }
        return hasChanges ? .write : .close
    }
}

/// What a delete confirmation says. Deleting an expense that carries a
/// reimbursement claim deletes the claim's evidence and status with it, so
/// every place that deletes a transaction (the editor, History, Calendar)
/// names the claim rather than only the balances.
@MainActor
enum TransactionDeleteConfirmation {
    static func detailKey(for entryID: UUID, in model: AppModel) -> String {
        model.hasLinkedAllowanceClaim(entryID: entryID)
            ? "allowance.claim.delete_confirmation_detail"
            : "transaction.delete_detail"
    }

    static func detail(for entryID: UUID, in model: AppModel) -> Text {
        Text(LocalizedStringKey(detailKey(for: entryID, in: model)))
    }
}
