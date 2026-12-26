import MoneyUpCore
import SwiftUI

struct FollowUpDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    let id: UUID
    let book: UInt64
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var deleting = false
    @State private var undoing = false

    private var current: PaymentFollowUp? {
        guard !hidden, model.canReviewSpending, model.logicalBookRevision == book else { return nil }
        return model.profile?.paymentFollowUps.items.first { $0.id == id }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let item = current, let state = try? item.overview() {
                    summary(item, state)
                    if !item.friends.isEmpty { people(item, state) }
                    if state.originalRefunded.amount < item.price.amount {
                        PostedRefundForm(item: item, state: state) { updated in
                            save(item, updated)
                        }
                        .id(item.events.last?.id)
                    }
                    if !item.events.isEmpty { history(item) }
                    Section {
                        Button("follow.remove", role: .destructive) { deleting = true }
                    } footer: {
                        Text("follow.note")
                    }
                }
            }
            .privacySensitive()
            .disabled(saving)
            .navigationTitle("follow.detail")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("action.done") { dismiss() }.disabled(saving)
                }
                MoneyUpKeyboardDoneToolbar()
            }
            .interactiveDismissDisabled(saving)
            .confirmationDialog("follow.removeQuestion", isPresented: $deleting, titleVisibility: .visible) {
                Button("action.delete", role: .destructive) { if let item = current { save(item, nil) } }
            }
            .confirmationDialog("follow.undoQuestion", isPresented: $undoing, titleVisibility: .visible) {
                Button("action.undo", role: .destructive) {
                    if let item = current { save(item, item.undoingLast()) }
                }
            }
            .moneyUpOperationErrorAlert(message: $errorMessage)
        }
    }

    private func summary(_ item: PaymentFollowUp, _ state: PaymentFollowUp.Overview) -> some View {
        Section {
            Text(verbatim: item.title).font(.title2.weight(.semibold))
            ReviewMoneyRow("follow.mine", state.personalCost, emphasized: true)
            if !item.friends.isEmpty { ReviewMoneyRow("follow.cash", state.cashOutflow) }
            if state.isSettled { Label("follow.settled", systemImage: "checkmark.circle") }
            if !state.pending.isZero { ReviewMoneyRow("follow.pending", state.pending) }
            DisclosureGroup("follow.math") {
                ReviewMoneyRow("follow.price", item.price)
                ReviewMoneyRow("follow.debit", item.debit)
                if item.price.currency != item.debit.currency {
                    rate("follow.paidRate", from: item.price, to: item.debit)
                }
                ReviewMoneyRow("follow.returnedTotal", state.originalRefunded)
                ReviewMoneyRow("follow.credited", state.credited)
                if item.price.currency != item.debit.currency, !state.originalRefunded.isZero {
                    rate("follow.returnRate", from: state.originalRefunded, to: state.credited)
                }
                if !state.difference.isZero {
                    ReviewMoneyRow(state.difference.amount > 0 ? "follow.less" : "follow.more",
                                   state.difference.amount > 0 ? state.difference : state.difference.negated)
                    Text("follow.deltaNote").font(.footnote)
                }
            }
        }
    }

    /// Ratios are display-only. Posted debits and credits remain the source of truth.
    private func rate(_ label: LocalizedStringKey, from: Money, to: Money) -> some View {
        let formatter = NumberFormatter()
        formatter.locale = AppLanguagePreference.current.locale
        formatter.numberStyle = .decimal
        formatter.usesSignificantDigits = true
        formatter.maximumSignificantDigits = 7
        let value = formatter.string(from: NSDecimalNumber(decimal: to.amount / from.amount)) ?? "—"
        return LabeledContent(label) {
            Text(verbatim: "1 " + from.currency.value + " ≈ " + value + " " + to.currency.value)
                .monospacedDigit()
        }
    }

    private func people(_ item: PaymentFollowUp, _ state: PaymentFollowUp.Overview) -> some View {
        Section("follow.people") {
            ForEach(item.friends.indices, id: \.self) { index in
                let value = state.balances[index]
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: item.friends[index]).font(.headline)
                    if value.isZero {
                        Text("follow.settled").foregroundStyle(Color.moneyUpSecondary)
                    } else {
                        let receive = value.amount > 0
                        ReviewMoneyRow(receive ? "follow.owes" : "follow.returnTo", receive ? value : value.negated)
                        FriendSettlementForm(item: item, person: index + 1, due: value) { save(item, $0) }
                            .id(item.events.last?.id)
                    }
                }
            }
        }
    }

    private func history(_ item: PaymentFollowUp) -> some View {
        Section("follow.history") {
            ForEach(item.events.reversed()) { event in
                VStack(alignment: .leading, spacing: 5) {
                    Text(event.date.formattedForReporting(.dateTime.year().month().day(), calendar: model.reportingCalendar))
                        .font(.caption).foregroundStyle(Color.moneyUpSecondary)
                    switch event.action {
                    case let .settlement(person, received):
                        Text(verbatim: item.friends[person - 1])
                        if let value = try? Money(abs(received), currency: item.debit.currency) {
                            ReviewMoneyRow(received > 0 ? "follow.received" : "follow.paidBack", value)
                        }
                    case let .refund(original, credited, person):
                        if let amount = try? Money(original, currency: item.price.currency),
                           let credit = try? Money(credited, currency: item.debit.currency) {
                            if let person, person > 0 {
                                Text(verbatim: item.friends[person - 1])
                            } else if !item.friends.isEmpty {
                                Text(person == 0 ? LocalizedStringKey("follow.self") : "follow.equal")
                            }
                            if amount.currency != credit.currency { ReviewMoneyRow("follow.returned", amount) }
                            ReviewMoneyRow("follow.credited", credit)
                        }
                    }
                }
            }
            Button("follow.undo") { undoing = true }
        }
    }

    private func save(_ item: PaymentFollowUp, _ updated: PaymentFollowUp?) {
        guard !saving, current == item else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.saveFollowUp(item, as: updated, book: book)
                if updated == nil { dismiss() }
            } catch { errorMessage = safeUserMessage(for: error, context: .save) }
        }
    }
}

private struct FriendSettlementForm: View {
    @Environment(AppModel.self) private var model
    let item: PaymentFollowUp
    let person: Int
    let due: Money
    let submit: (PaymentFollowUp) -> Void
    @State private var text = ""

    private var proposed: PaymentFollowUp? {
        guard let amount = text.isEmpty ? abs(due.amount) : moneyAmount(from: text, currency: due.currency),
              amount > 0 else { return nil }
        let signed = due.amount > 0 ? amount : -amount
        return try? item.recording(.settlement(person: person, received: signed), at: model.currentDateForUserAction())
    }

    var body: some View {
        DisclosureGroup(due.amount > 0 ? LocalizedStringKey("follow.recordIn") : "follow.recordOut") {
            FollowUpAmountField("follow.partial", text: $text, code: due.currency.value)
            if let proposed, let after = try? proposed.overview() {
                ReviewMoneyRow("follow.after", after.cashOutflow)
                Button("follow.confirm") { submit(proposed) }.buttonStyle(.borderless)
            } else {
                Text("follow.invalid").font(.footnote)
            }
        }
    }
}

private struct PostedRefundForm: View {
    @Environment(AppModel.self) private var model
    let item: PaymentFollowUp
    let state: PaymentFollowUp.Overview
    let submit: (PaymentFollowUp) -> Void
    @State private var amount = ""
    @State private var actual = ""
    @State private var target = -1

    private var crossBorder: Bool { item.debit.currency != item.price.currency }

    private var proposed: PaymentFollowUp? {
        guard let returned = moneyAmount(from: amount, currency: item.price.currency),
              let credited = moneyAmount(from: crossBorder ? actual : amount, currency: item.debit.currency)
        else { return nil }
        return try? item.recording(.refund(original: returned, credited: credited,
                                            beneficiary: target < 0 ? nil : target), at: model.currentDateForUserAction())
    }

    var body: some View {
        Section {
            DisclosureGroup("follow.recordCredit") {
                FollowUpAmountField("follow.returned", text: $amount, code: item.price.currency.value)
                if crossBorder {
                    FollowUpAmountField("follow.credited", text: $actual, code: item.debit.currency.value)
                }
                if !item.friends.isEmpty {
                    Picker("follow.who", selection: $target) {
                        Text("follow.equal").tag(-1)
                        Text("follow.self").tag(0)
                        ForEach(item.friends.indices, id: \.self) { i in Text(verbatim: item.friends[i]).tag(i + 1) }
                    }
                    .pickerStyle(.menu)
                }
                if let proposed, let result = try? proposed.overview() {
                    ReviewMoneyRow("follow.after", result.cashOutflow)
                    ReviewMoneyRow("follow.newCost", result.personalCost, emphasized: true)
                    ForEach(item.friends.indices, id: \.self) { index in
                        if result.balances[index] != state.balances[index] {
                            let due = result.balances[index]
                            Text(verbatim: item.friends[index]).font(.headline)
                            ReviewMoneyRow(due.amount < 0 ? "follow.returnTo" : "follow.owes",
                                           due.amount < 0 ? due.negated : due)
                        }
                    }
                    Button("follow.confirm") { submit(proposed) }.buttonStyle(.borderless)
                } else if !amount.isEmpty && (!crossBorder || !actual.isEmpty) {
                    Text("follow.invalid").font(.footnote)
                }
            }
        } footer: {
            Text("follow.confirmNote")
        }
    }
}
