import MoneyUpCore
import MoneyUpPersistence
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension TransactionEditView {
    var body: some View {
        let _ = hidesAmounts
        return NavigationStack {
            ScrollViewReader { scrollProxy in
            Form {
                if isEditable {
                    if dynamicTypeSize.isAccessibilitySize {
                        QuickLogKindMenuPicker(selection: $kind)
                    } else {
                        kindPicker(style: .segmented)
                    }

                    Section {
                        let amountValidationMessage = amountIssue(amountText, currency: sourceCurrency, field: .amount)?.message
                        // At accessibility sizes the code sits under the amount, as
                        // in Log, so the amount being corrected is never cut to "…".
                        let amountLayout = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout())
                        amountLayout {
                            TextField("quick_log.amount", text: $amountText)
                                .moneyAmountKeyboard(currency: sourceCurrency)
                                .focused($focusedField, equals: .amount)
                                .id(TransactionEditView.FieldFocus.amount)
                                .moneyUpFieldValidation(amountValidationMessage)
                                .moneyUpPrivateAmountInput(
                                    masked: hidesAmounts
                                        && focusedField != .amount
                                        && !amountText.isEmpty,
                                    accessibilityLabel: Text("quick_log.amount")
                                ) {
                                    focusedField = .amount
                                }
                            if let sourceCurrency {
                                Text(sourceCurrency.value).foregroundStyle(.moneyUpSecondary)
                            }
                        }
                        if let amountValidationMessage {
                            MoneyUpFieldError(message: amountValidationMessage)
                        }
                        QuickLogValuePicker(
                            title: kind == .transfer
                                ? "transaction.from_account"
                                : "transaction.account",
                            selection: $accountID,
                            value: editorValue(for: accountID, in: editableSourceAccounts, empty: "quick_log.choose_account")
                        ) {
                            ForEach(editableSourceAccounts) { account in
                                Text(verbatim: editorLabel(for: account))
                                    .tag(Optional(account.id))
                            }
                        }

                        if kind == .transfer {
                            QuickLogValuePicker(
                                title: "transaction.to_account",
                                selection: $destinationAccountID,
                                value: editorValue(
                                    for: destinationAccountID, in: editableUserAccounts, empty: "quick_log.choose_account"
                                )
                            ) {
                                ForEach(
                                    editableUserAccounts.filter { $0.id != accountID }
                                ) { account in
                                    Text(verbatim: editorLabel(for: account))
                                        .tag(Optional(account.id))
                                }
                            }
                            if needsDestinationAmount {
                                let destinationAmountValidationMessage = amountIssue(
                                    destinationAmountText, currency: destinationCurrency, field: .destinationAmount
                                )?.message
                                amountLayout {
                                    TextField(
                                        "transaction.received_amount",
                                        text: $destinationAmountText
                                    )
                                    .moneyAmountKeyboard(currency: destinationCurrency)
                                    .focused($focusedField, equals: .destinationAmount)
                                    .id(TransactionEditView.FieldFocus.destinationAmount)
                                    .moneyUpFieldValidation(destinationAmountValidationMessage)
                                    .moneyUpPrivateAmountInput(
                                        masked: hidesAmounts
                                            && focusedField != .destinationAmount
                                            && !destinationAmountText.isEmpty,
                                        accessibilityLabel: Text(
                                            "transaction.received_amount"
                                        )
                                    ) {
                                        focusedField = .destinationAmount
                                    }
                                    if let destinationCurrency {
                                        Text(destinationCurrency.value)
                                            .foregroundStyle(.moneyUpSecondary)
                                    }
                                }
                                if let destinationAmountValidationMessage {
                                    MoneyUpFieldError(message: destinationAmountValidationMessage)
                                }
                            }
                        } else {
                            Toggle(
                                "quick_log.split_transaction",
                                isOn: Binding(
                                    get: { isSplitTransaction },
                                    set: { enabled in
                                        isSplitTransaction = enabled
                                        if enabled, splitLines.count < 2 {
                                            let initialCategory = categoryID ?? categories.first?.id
                                            splitLines = [
                                                QuickLogSplitDraftLine(categoryID: initialCategory),
                                                QuickLogSplitDraftLine(categoryID: initialCategory)
                                            ]
                                        } else if !enabled {
                                            splitLines = []
                                        }
                                    }
                                )
                            )

                            if isSplitTransaction {
                                splitEditor
                            } else {
                                QuickLogValuePicker(
                                    title: "transaction.category",
                                    selection: $categoryID,
                                    value: editorValue(for: categoryID, in: categories, empty: "quick_log.choose_category")
                                ) {
                                    ForEach(categories) { category in
                                        Label(
                                            editorLabel(for: category),
                                            systemImage: MoneyUpCategorySymbol.symbol(
                                                for: category.id, accountsByID: model.accountsByID
                                            )
                                        )
                                        .tag(Optional(category.id))
                                    }
                                }
                            }
                        }

                        DatePicker(
                            "transaction.date",
                            selection: $occurredAt,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        LabeledContent("quick_log.time_zone") {
                            Text(verbatim: userActionTimeContext.displayName(at: occurredAt))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.moneyUpSecondary)
                        }
                        TextField("transaction.title_or_merchant", text: $payee)
                            .focused($focusedField, equals: .payee)
                            .id(TransactionEditView.FieldFocus.payee)
                        TextField(
                            "transaction.description_or_notes",
                            text: $note,
                            axis: .vertical
                        )
                        .focused($focusedField, equals: .note)
                        .id(TransactionEditView.FieldFocus.note)
                    }
                } else {
                    Section {
                        TransactionRow(entry: entry)
                        Text("history.edit_not_supported")
                            .foregroundStyle(.moneyUpSecondary)
                    }
                }

                if !model.isProtectedJournalEntry(entry) {
                    Section {
                        Button("action.delete", role: .destructive) {
                            isConfirmingDelete = true
                        }
                    }
                }

                if let revisedAt = entry.revisedAt {
                    Section {
                        LabeledContent("history.last_edited") {
                            Text(revisedAt, format: .dateTime.month().day().year().hour().minute())
                        }
                    }
                }


                Section {
                    if isEditable {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) {
                                editEvidencePhotoButton
                                editEvidencePDFButton
                            }
                            VStack(alignment: .leading, spacing: 12) {
                                editEvidencePhotoButton
                                editEvidencePDFButton
                            }
                        }
                    }

                    if isPreparingEvidence {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("evidence.preparing").foregroundStyle(.moneyUpSecondary)
                        }
                    }

                    ForEach(pendingEvidence) { attachment in
                        HStack(spacing: 12) {
                            Image(systemName: attachment.mediaType == .pdf
                                ? "doc.richtext.fill" : "photo.fill")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(attachment.displayName ?? AppLocalization.string(
                                    attachment.mediaType == .pdf
                                        ? "evidence.pdf" : "evidence.photo"
                                ))
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text("evidence.pending_save")
                                    .font(.caption)
                                    .foregroundStyle(.moneyUpSecondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                pendingEvidence.removeAll { $0.id == attachment.id }
                            } label: {
                                Image(systemName: "trash")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("evidence.remove")
                        }
                    }

                    if let evidenceMessage {
                        Text(evidenceMessage)
                            .font(.caption)
                            .foregroundStyle(.moneyUpSecondary)
                    }

                    if !attachmentMetadata.isEmpty {
                        ForEach(attachmentMetadata) { attachment in
                            VStack(alignment: .leading, spacing: 8) {
                                if attachment.mediaType == .pdf {
                                    Label(
                                        attachment.displayName
                                            ?? AppLocalization.string("evidence.pdf"),
                                        systemImage: "doc.richtext.fill"
                                    )
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, minHeight: 64)
                                } else if let image = attachmentImages[attachment.id] {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxHeight: 240)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .accessibilityLabel("receipt.attachment_image")
                                } else if attachmentLoadFailures.contains(attachment.id) {
                                    Button("action.retry") {
                                        attachmentLoadFailures.remove(attachment.id)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 88)
                                } else {
                                    ProgressView()
                                        .frame(maxWidth: .infinity, minHeight: 88)
                                        .task(id: attachment.id) {
                                            await loadAttachmentImage(attachment.id)
                                        }
                                }
                                Button("receipt.delete_attachment", role: .destructive) {
                                    pendingAttachmentDeletionID = attachment.id
                                    isConfirmingAttachmentDelete = true
                                }
                                .accessibilityHint("receipt.delete_attachment_hint")
                            }
                        }
                    }
                } header: {
                    Text("evidence.title")
                } footer: {
                    Text("evidence.encrypted_detail")
                }

            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(Color.moneyUpBackground)
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(
                .bottom,
                focusedField == nil ? 72 : 200,
                for: .scrollContent
            )
            // Save sits in the bottom thumb zone, as in Log, instead of the
            // top-right corner; Cancel stays in the navigation bar.
            .safeAreaInset(edge: .bottom) {
                if isEditable {
                    LogSaveBar(
                        canSave: canSave && !isSaving && !isPreparingEvidence,
                        isSaving: isSaving,
                        showsKeyboardDismiss: focusedField != nil,
                        save: { Task { await save() } },
                        dismissKeyboard: { focusedField = nil },
                        saveIdentifier: "transaction-edit-save"
                    )
                }
            }
            .navigationTitle("history.edit")
            .moneyUpNavigationSurface()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .secondaryAction) {
                    MoneyUpAmountPrivacyButton()
                }
                MoneyUpKeyboardDoneToolbar()
            }
            .moneyUpProtectDraft(
                hasChanges: hasUnsavedChanges,
                isSaving: isSaving || isPreparingEvidence
            )
            .task {
                guard initialDraftSignature == nil else { return }
                userActionTimeContext = UserActionTimeContext(
                    timeZone: .autoupdatingCurrent
                )
                loadValues()
                initialDraftSignature = draftSignature
            }
            .onUserActionTimeChange {
                userActionTimeContext = UserActionTimeContext(
                    timeZone: .autoupdatingCurrent
                )
            }
            .onDisappear {
                invalidateAttachmentPreviews()
                evidencePreparationTask?.cancel()
            }
            .onChange(of: evidencePhotoItems) { _, items in
                guard !items.isEmpty else { return }
                evidencePreparationTask?.cancel()
                evidencePreparationTask = Task { @MainActor in
                    await addEditEvidencePhotos(items)
                }
            }
            .onChange(of: model.state) { _, state in
                if state != .ready {
                    invalidateAttachmentPreviews()
                }
            }
            .onChange(of: model.logicalBookRevision) { _, _ in
                invalidateAttachmentPreviews()
                pendingAttachmentDeletionID = nil
                dismiss()
            }
            .onChange(of: kind) { _, newKind in
                if newKind == .transfer {
                    isSplitTransaction = false
                    splitLines = []
                }
                selectValidDefaults()
            }
            .onChange(of: focusedField) { _, field in
                guard let field else { return }
                let target = field.scrollTarget(separateSplitMemo: dynamicTypeSize.isAccessibilitySize)
                // Log's anchor: the upper third stays clear of every keypad
                // and the Done bar riding it; the centre does not.
                withAnimation(MoneyUpMotion.animation(for: .stateChange, reduceMotion: reduceMotion)) {
                    scrollProxy.scrollTo(target, anchor: QuickLogFocusScrollPolicy.anchor)
                }
                Task { @MainActor in
                    try? await Task.sleep(
                        nanoseconds: QuickLogFocusScrollPolicy.layoutSettlingNanoseconds
                    )
                    guard focusedField == field else { return }
                    withAnimation(MoneyUpMotion.animation(for: .stateChange, reduceMotion: reduceMotion)) {
                        scrollProxy.scrollTo(target, anchor: QuickLogFocusScrollPolicy.anchor)
                    }
                }
            }
            .confirmationDialog(
                "transaction.delete_title",
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button("action.delete", role: .destructive) {
                    Task { await delete() }
                }
                Button("action.cancel", role: .cancel) {}
            } message: {
                TransactionDeleteConfirmation.detail(for: entry.id, in: model)
            }
            .confirmationDialog(
                "receipt.delete_title",
                isPresented: $isConfirmingAttachmentDelete,
                titleVisibility: .visible
            ) {
                Button("receipt.delete_attachment", role: .destructive) {
                    guard let id = pendingAttachmentDeletionID else { return }
                    Task { await deleteAttachment(id) }
                }
                Button("action.cancel", role: .cancel) {
                    pendingAttachmentDeletionID = nil
                }
            } message: {
                Text("receipt.delete_detail")
            }
            .confirmationDialog(
                "allowance.claim.edit_invalidation_confirmation_title",
                isPresented: $isConfirmingClaimInvalidation,
                titleVisibility: .visible
            ) {
                Button(
                    "allowance.claim.edit_invalidation_confirmation_action",
                    role: .destructive
                ) {
                    Task { await save(confirmingClaimInvalidation: true) }
                }
                Button("action.cancel", role: .cancel) {}
            } message: {
                Text("allowance.claim.edit_invalidation_confirmation_detail")
            }
            .moneyUpOperationErrorAlert(message: $errorMessage)
            }
        }
        .environment(\.calendar, captureCalendar)
        .environment(\.timeZone, captureCalendar.timeZone)
    }
}

// MARK: - Loading, saving and deleting

extension TransactionEditView {
    func kindPicker<Style: PickerStyle>(style: Style) -> some View {
        Picker("transaction.kind", selection: $kind) {
            ForEach(QuickLogKind.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(style)
    }

    func loadValues() {
        guard let values = EditableEntryValues(entry: entry, accounts: model.accounts) else {
            return
        }
        kind = values.kind
        amountText = editableAmount(values.amount)
        destinationAmountText = values.destinationAmount.map { editableAmount($0) } ?? ""
        accountID = values.accountID
        destinationAccountID = values.destinationAccountID
        categoryID = values.categoryID
        splitLines = values.splitLines
        isSplitTransaction = values.splitLines.count >= 2
    }

    func selectValidDefaults() {
        if !editableSourceAccounts.contains(where: { $0.id == accountID }) {
            accountID = editableSourceAccounts.first?.id
        }
        if kind == .transfer {
            if destinationAccountID == accountID
                || !editableUserAccounts.contains(where: { $0.id == destinationAccountID }) {
                destinationAccountID = editableUserAccounts.first { $0.id != accountID }?.id
            }
        } else if !categories.contains(where: { $0.id == categoryID }) {
            categoryID = categories.first?.id
        }
        if isSplitTransaction {
            for index in splitLines.indices where !categories.contains(
                where: { $0.id == splitLines[index].categoryID }
            ) {
                splitLines[index].categoryID = categories.first?.id
            }
        }
    }

    func save(confirmingClaimInvalidation: Bool = false) async {
        switch TransactionEditSavePolicy.action(
            isSaving: isSaving,
            hasMarkedText: MoneyUpKeyboard.hasMarkedText,
            hasChanges: hasUnsavedChanges
        ) {
        case .ignore:
            return
        case .finishComposition:
            errorMessage = AppLocalization.string("quick_log.finish_composition_save")
            return
        case .close:
            dismiss()
            return
        case .write:
            break
        }
        guard let amount = editedAmount(amountText, currency: sourceCurrency),
              let accountID else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let revisedSplits = try splitTransactionLines()
            try await model.replaceEntry(
                id: entry.id,
                kind: kind,
                amount: amount,
                destinationAmount: editedAmount(destinationAmountText, currency: destinationCurrency),
                accountID: accountID,
                destinationAccountID: destinationAccountID,
                categoryID: categoryID,
                splitLines: revisedSplits,
                occurredAt: occurredAt,
                payee: payee,
                note: note,
                attachmentDrafts: pendingEvidence,
                confirmsRemovingAllowanceClaim: confirmingClaimInvalidation
            )
            dismiss()
        } catch AppModelError.allowanceClaimRemovalConfirmationRequired {
            isConfirmingClaimInvalidation = true
        } catch {
            errorMessage = safeUserMessage(for: error, context: .save)
        }
    }

    func splitTransactionLines() throws -> [TransactionSplitLine]? {
        guard isSplitTransaction, kind != .transfer else { return nil }
        guard let currency = sourceCurrency else { throw AppModelError.accountHasNoCurrency }
        guard let amount = editedAmount(amountText, currency: currency) else {
            throw AppModelError.missingRecord
        }
        let lines = try transactionSplitLines(currency: currency)
        try TransactionSplitCalculator.validate(
            total: Money(amount, currency: currency),
            lines: lines
        )
        return lines
    }

    func transactionSplitLines(
        currency: CurrencyCode
    ) throws -> [TransactionSplitLine] {
        try splitLines.map { line in
            guard let categoryID = line.categoryID,
                  let amount = editedAmount(line.amountText, currency: currency) else {
                throw AppModelError.missingRecord
            }
            return TransactionSplitLine(
                id: line.id,
                categoryAccountID: categoryID,
                amount: try Money(amount, currency: currency),
                memo: line.memo
            )
        }
    }

    func delete() async {
        do {
            try await model.deleteEntry(id: entry.id)
            dismiss()
        } catch {
            errorMessage = safeUserMessage(for: error, context: .save)
        }
    }

    func deleteAttachment(_ id: UUID) async {
        do {
            try await model.deleteReceiptAttachment(id: id)
            attachmentLoadTokens[id] = nil
            attachmentImages[id] = nil
            attachmentLoadFailures.remove(id)
            pendingAttachmentDeletionID = nil
        } catch {
            errorMessage = safeUserMessage(for: error, context: .save)
        }
    }

    func loadAttachmentImage(_ id: UUID) async {
        guard model.state == .ready,
              attachmentImages[id] == nil,
              attachmentLoadTokens[id] == nil,
              attachmentMetadata.contains(where: { $0.id == id }) else { return }
        let loadToken = UUID()
        let logicalBookRevision = model.logicalBookRevision
        attachmentLoadTokens[id] = loadToken
        defer {
            if attachmentLoadTokens[id] == loadToken {
                attachmentLoadTokens[id] = nil
            }
        }
        do {
            let attachment = try await model.receiptAttachment(id: id)
            try Task.checkCancellation()
            let image = try await ReceiptThumbnailDecoder.image(from: attachment.data)
            try Task.checkCancellation()
            guard isCurrentAttachmentLoad(
                id: id,
                token: loadToken,
                logicalBookRevision: logicalBookRevision
            ) else { return }
            attachmentImages[id] = image
            attachmentLoadFailures.remove(id)
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentAttachmentLoad(
                id: id,
                token: loadToken,
                logicalBookRevision: logicalBookRevision
            ) else { return }
            attachmentLoadFailures.insert(id)
            errorMessage = safeUserMessage(for: error, context: .read)
        }
    }

    func isCurrentAttachmentLoad(
        id: UUID,
        token: UUID,
        logicalBookRevision: UInt64
    ) -> Bool {
        model.state == .ready
            && !model.isBookReplacementInProgress
            && model.logicalBookRevision == logicalBookRevision
            && attachmentLoadTokens[id] == token
            && attachmentMetadata.contains(where: { $0.id == id })
    }

    func invalidateAttachmentPreviews() {
        attachmentLoadTokens.removeAll()
        attachmentImages.removeAll()
        attachmentLoadFailures.removeAll()
    }
}
