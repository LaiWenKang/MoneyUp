import MoneyUpCore
import SwiftUI

/// No financial content on the tab banner. Only a fully unlocked book
/// may open the review sheet. An active Quick Log draft stays untouched.
struct SharedPaymentBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var inbox = PaymentInboxState()
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    private var payments: [SharedPayment] { inbox.items }
    @State private var showing = false
    @State private var seed: BankEntrySeed?
    @State private var refresh = 0

    private struct Request: Equatable {
        let book: UInt64
        let created: Date?
        let active: Bool
        let refresh: Int
    }

    private var request: Request {
        Request(book: model.logicalBookRevision, created: model.profile?.createdAt,
                active: phase == .active && model.canReviewSpending && model.usesSharedPaymentInbox,
                refresh: refresh)
    }

    var body: some View {
        let key = request
        // A permanent zero-height anchor starts the inbox task even when
        // there are no drafts to draw on first launch.
        return VStack(spacing: 0) {
            Color.clear.frame(height: 0).accessibilityHidden(true)
            if key.active, inbox.failed {
                Button { refresh += 1 } label: {
                    Label(LocalizedStringKey(inbox.pendingRemovals.isEmpty ? "shared.retry_read" : "shared.retry_cleanup"),
                          systemImage: "arrow.clockwise.circle")
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .padding(.horizontal, 16)
                        .background(Color.moneyUpWarning.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                }
                .padding(.horizontal, 16)
                .accessibilityIdentifier("shared-payment-retry")
            } else if key.active, !payments.isEmpty {
                Button { present() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "tray.full.fill")
                        Text(LocalizedStringKey(payments.count == 1 ? "shared.review_one" : "shared.pending"))
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Text(payments.count, format: .number).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).frame(minHeight: 46)
                    .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
                }
                .padding(.horizontal, 16)
                .accessibilityIdentifier("shared-payment-review")
            }
        }
        .task(id: key) { await load(key) }
        .sheet(isPresented: $showing) {
            if model.canReviewSpending {
                SharedPaymentReview(payments: payments, remove: discard)
            }
        }
        .sheet(item: $seed) { value in
            if model.canReviewSpending { QuickLogSheet(initialKind: value.kind).environment(\.bankEntrySeed, value) }
        }
    }

    private func load(_ key: Request) async {
        guard key.active, let created = key.created else {
            if !model.canReviewSpending || phase == .background {
                seed = nil
                showing = false
                inbox.cover()
            }
            return
        }
        do {
            for id in inbox.pendingRemovals {
                try await SharedPaymentInbox.shared.remove(id)
                guard !Task.isCancelled, request == key else { return }
                inbox.removed(id)
            }
            let items = try await SharedPaymentInbox.shared.open(bookCreated: created)
            guard !Task.isCancelled, request == key else { return }
            inbox.loaded(items)
            if payments.isEmpty { showing = false }
        } catch {
            guard !Task.isCancelled, request == key else { return }
            // Unsigned simulator builds have no App Group at all.
            #if targetEnvironment(simulator)
            if (try? PaymentDrop.shared()) == nil { return }
            #endif
            inbox.unavailable()
            showing = false
        }
    }

    private func present() {
        guard request.active, let item = payments.first else { return }
        let accounts = SharedPaymentReview.accounts(for: item, model: model)
        if !hidden, payments.count == 1, item.merchant != nil, accounts.count == 1,
           let account = accounts.first, item.canReview(at: Date()),
           !SharedPaymentReview.hint(for: item, choices: accounts, model: model).possibleRepeat {
            seed = BankEntrySeed(payment: item, account: account, kind: .expense,
                                 bookRevision: model.logicalBookRevision) { discard(item.id) }
        } else {
            showing = true
        }
    }

    private func discard(_ id: UUID) {
        inbox.beginRemoval(id)
        if payments.isEmpty { showing = false }
        // Complete cleanup even when the sheet closes or the user locks
        // immediately. On failure the next load retries before reading.
        Task {
            do {
                try await SharedPaymentInbox.shared.remove(id)
                inbox.removed(id)
                refresh += 1
            } catch {
                guard inbox.pendingRemovals.contains(id), request.active else { return }
                inbox.unavailable()
                showing = false
            }
        }
    }
}

private struct SharedPaymentReview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    @State private var seed: BankEntrySeed?
    @State private var deleting: UUID?
    let payments: [SharedPayment]
    let remove: @MainActor @Sendable (UUID) -> Void

    static func accounts(for payment: SharedPayment, model: AppModel) -> [LedgerAccount] {
        model.userAccounts.filter {
            !$0.isHiddenFromEntry && $0.accountType != .restrictedAllowance && $0.currency == payment.money.currency
        }
    }

    static func hint(for payment: SharedPayment, choices: [LedgerAccount], model: AppModel) -> PaymentHistoryHint {
        guard model.canReviewSpending, model.journalRecentEntriesAreCurrent else { return .none }
        return PaymentHistoryHint.read(
            payment: payment, eligible: Set(choices.map(\.id)), entries: model.entries,
            calendar: model.reportingCalendar, now: Date(),
            allowsSuggestions: model.profile?.intelligenceEnabled == true
                && model.profile?.merchantSuggestionsEnabled == true
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if model.canReviewSpending {
                    ForEach(payments) { item in row(item) }
                    Text("shared.retention").font(.footnote).foregroundStyle(.moneyUpSecondary)
                }
            }
            .navigationTitle("shared.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("action.done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() }
            }
            .sheet(item: $seed) { value in
                if model.canReviewSpending { QuickLogSheet(initialKind: value.kind).environment(\.bankEntrySeed, value) }
            }
            .confirmationDialog("shared.discard", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { id in
                Button("shared.discard", role: .destructive) { remove(id) }
                Button("action.cancel", role: .cancel) {}
            } message: { _ in Text("shared.discard_note") }
        }
        .privacySensitive()
    }

    private func row(_ payment: SharedPayment) -> some View {
        let choices = Self.accounts(for: payment, model: model)
        let hint = hidden ? PaymentHistoryHint.none : Self.hint(for: payment, choices: choices, model: model)
        let repeated = payments.contains(where: { payment.resembles($0) })
        return Section {
            if !hidden, let name = payment.merchant { Text(verbatim: name).font(.headline) }
            ReviewMoneyRow("import.field.amount", payment.money, emphasized: true)
            if let day = payment.date(in: model.reportingCalendar) {
                Text(day.formattedForReporting(.dateTime.year().month().day(), calendar: model.reportingCalendar))
            } else { Text("shared.date_check") }
            if hint.possibleRepeat {
                Label("shared.already_logged", systemImage: "doc.on.doc")
                    .foregroundStyle(Color.moneyUpWarning)
            } else if repeated {
                Label("banks.repeat", systemImage: "square.on.square")
            }
            if !payment.canReview(at: Date()) {
                Text("shared.expired")
            } else if choices.isEmpty {
                Text("shared.no_account")
            } else if hidden {
                Text("shared.reveal").font(.footnote)
            } else {
                expenseOptions(payment, choices: choices, suggested: repeated ? nil : hint.suggestedAccount)
                if payment.merchant == nil {
                    Menu {
                        ForEach(choices) { account in
                            Button { open(payment, account, .transfer) } label: { Text(verbatim: account.name) }
                        }
                    } label: { Label("transaction.transfer", systemImage: "arrow.left.arrow.right") }
                    Text("bank_receipt.transfer").font(.footnote)
                }
            }
            Button("shared.discard", role: .destructive) { deleting = payment.id }
        }
    }

    @ViewBuilder
    private func expenseOptions(_ item: SharedPayment, choices: [LedgerAccount], suggested: UUID?) -> some View {
        if let only = choices.first, choices.count == 1 {
            Button { open(item, only, .expense) } label: {
                Label { Text(verbatim: AppLocalization.string("transaction.expense") + " · " + only.name) }
                    icon: { Image(systemName: "cart") }
            }
        } else {
            if let usual = choices.first(where: { $0.id == suggested }) {
                Button { open(item, usual, .expense) } label: {
                    Label { Text(verbatim: AppLocalization.string("shared.usual") + " · " + usual.name) }
                        icon: { Image(systemName: "clock.arrow.circlepath") }
                }
                .accessibilityIdentifier("shared-usual-account")
            }
            Menu {
                ForEach(choices) { account in
                    Button { open(item, account, .expense) } label: { Text(verbatim: account.name) }
                }
            } label: { Label("transaction.expense", systemImage: "cart") }
        }
    }

    private func open(_ item: SharedPayment, _ account: LedgerAccount, _ kind: QuickLogKind) {
        guard model.canReviewSpending, !hidden, payments.contains(item), item.canReview(at: Date()),
              Self.accounts(for: item, model: model).contains(account) else { return }
        seed = BankEntrySeed(payment: item, account: account, kind: kind,
                             bookRevision: model.logicalBookRevision) { remove(item.id) }
    }
}
