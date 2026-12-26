import MoneyUpCore
import SwiftUI

struct NewFollowUpView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    let book: UInt64

    @State private var kind = PaymentFollowUp.Kind.refund
    @State private var title = ""
    @State private var code = "MYR"
    @State private var debit = ""
    @State private var foreign = false
    @State private var price = ""
    @State private var expected = ""
    @State private var names = ["", ""]
    @State private var hasDue = false
    @State private var due = Date()
    @State private var source: UUID?
    @State private var saving = false
    @State private var errorMessage: String?

    private var original: String { foreign ? (code == "MYR" ? "SGD" : "MYR") : code }

    var body: some View {
        NavigationStack {
            Form {
                if model.canReviewSpending, !hidden, book == model.logicalBookRevision {
                    inputs
                    if kind == .shared { friends }
                    Section {
                        Toggle("follow.trackDue", isOn: $hasDue)
                        if hasDue {
                            DatePicker("follow.due", selection: $due, displayedComponents: .date)
                        }
                    } footer: {
                        Text("follow.snapshot")
                    }
                    if let item = draft, let state = try? item.overview() {
                        Section("follow.preview") {
                            if !state.pending.isZero { ReviewMoneyRow("follow.pending", state.pending) }
                            ReviewMoneyRow("follow.mine", state.personalCost, emphasized: true)
                            ForEach(item.friends.indices, id: \.self) { index in
                                LabeledContent(item.friends[index], value: formattedMoneyWithCurrencyCode(state.balances[index]))
                            }
                        }
                    } else {
                        Text("follow.required").font(.footnote)
                    }
                }
            }
            .privacySensitive()
            .disabled(saving)
            .navigationTitle("follow.add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("action.cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("action.save") { save() }
                        .disabled(saving || draft == nil || hidden || !model.canReviewSpending)
                }
                MoneyUpKeyboardDoneToolbar()
            }
            .moneyUpOperationErrorAlert(message: $errorMessage)
            .interactiveDismissDisabled(saving)
            .onAppear {
                if source == nil, debit.isEmpty, model.profile?.baseCurrency.value == "SGD" { code = "SGD" }
            }
        }
        .environment(\.calendar, model.reportingCalendar)
        .environment(\.timeZone, model.reportingCalendar.timeZone)
    }

    private var inputs: some View {
        Section {
            Picker("follow.kind", selection: $kind) {
                ForEach(PaymentFollowUp.Kind.allCases, id: \.self) { item in
                    Text(item.followUpLabel).tag(item)
                }
            }
            if source == nil {
                recent
            } else {
                Button("follow.unlink") { source = nil }
            }
            TextField("follow.name", text: $title).autocorrectionDisabled()
            Picker("follow.currency", selection: $code) {
                Text(verbatim: "MYR").tag("MYR")
                Text(verbatim: "SGD").tag("SGD")
            }
            .disabled(source != nil)
            FollowUpAmountField("follow.debit", text: $debit, code: code).disabled(source != nil)
            Toggle("follow.cross", isOn: $foreign)
                .onChange(of: foreign) { _, _ in price = ""; expected = "" }
            if foreign { FollowUpAmountField("follow.price", text: $price, code: original) }
            FollowUpAmountField(kind == .shared ? "follow.expectedOptional" : "follow.expected", text: $expected, code: original)
        }
    }

    @ViewBuilder private var recent: some View {
        if model.journalRecentEntriesAreCurrent {
            let candidates = model.entries.prefix(40).filter { entry in
                entry.kind == .expense && recentDebit(entry) != nil
                    && !(model.profile?.paymentFollowUps.items.contains { $0.sourceEntryID == entry.id } ?? false)
            }
            if !candidates.isEmpty {
                Menu("follow.recent") {
                    ForEach(candidates) { entry in
                        if let amount = recentDebit(entry) {
                            Button {
                                source = entry.id
                                title = entry.payee ?? ""
                                code = amount.currency.value
                                debit = editableAmount(amount.amount)
                                price = ""
                                expected = ""
                            } label: {
                                Text(verbatim: [entry.payee ?? "", formattedMoneyWithCurrencyCode(amount),
                                    entry.occurredAt.formattedForReporting(.dateTime.month().day(), calendar: model.reportingCalendar)
                                ].joined(separator: " · "))
                            }
                        }
                    }
                }
            }
        }
    }

    private func recentDebit(_ entry: JournalEntry) -> Money? {
        let matches = entry.postings.filter { posting in
            posting.money.amount < 0 && ["SGD", "MYR"].contains(posting.money.currency.value)
                && model.userAccounts.contains { $0.id == posting.accountID && !$0.isHiddenFromEntry
                    && $0.accountType != .restrictedAllowance && $0.currency == posting.money.currency }
        }
        return matches.count == 1 ? matches.first?.money.negated : nil
    }

    private var friends: some View {
        Section {
            ForEach(names.indices, id: \.self) { index in
                TextField("follow.friend", text: Binding(
                    get: { names.indices.contains(index) ? names[index] : "" },
                    set: { if names.indices.contains(index) { names[index] = $0 } }
                ))
                .autocorrectionDisabled()
            }
            if names.count < 11 { Button("follow.addFriend") { names.append("") } }
            if names.count > 1 { Button("follow.removeFriend") { _ = names.popLast() } }
        } header: {
            Text("follow.people")
        } footer: {
            Text("follow.shareNote")
        }
    }

    private var draft: PaymentFollowUp? {
        guard let currency = try? CurrencyCode(code), let merchant = try? CurrencyCode(original),
              let charged = moneyAmount(from: debit, currency: currency),
              let listed = moneyAmount(from: foreign ? price : debit, currency: merchant),
              let promise = expected.isEmpty ? (kind == .shared ? Decimal.zero : listed) :
                moneyAmount(from: expected, currency: merchant) else { return nil }
        return try? PaymentFollowUp(kind: kind, title: title, price: Money(listed, currency: merchant),
            debit: Money(charged, currency: currency), expected: promise, friends: kind == .shared ? names : [],
            createdAt: model.currentDateForUserAction(), due: hasDue ? due : nil, sourceEntryID: source)
    }

    private func save() {
        guard let draft, !saving, !hidden, model.canReviewSpending else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.saveFollowUp(nil, as: draft, book: book)
                dismiss()
            } catch { errorMessage = safeUserMessage(for: error, context: .save) }
        }
    }
}
