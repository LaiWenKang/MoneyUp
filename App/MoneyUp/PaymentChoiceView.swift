import MoneyUpCore
import SwiftUI

struct PaymentChoiceView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    let snapshot: AppReportingSnapshot

    private static func accounts(_ list: [LedgerAccount], _ code: String) -> [LedgerAccount] {
        list.filter {
            $0.kind == .asset && $0.currency?.value == code && !$0.isHiddenFromEntry
                && !$0.isArchived && $0.systemRole == nil && ($0.accountType?.isUnrestrictedLiquidity ?? true)
        }
    }

    static func canCompare(_ list: [LedgerAccount]) -> Bool {
        !accounts(list, "SGD").isEmpty && !accounts(list, "MYR").isEmpty
    }

    var body: some View {
        Group {
            if model.canReviewSpending {
                if hidden {
                    ContentUnavailableView("follow.reveal", systemImage: "eye.slash")
                } else {
                    PaymentQuoteForm(snapshot: snapshot, my: Self.accounts(model.userAccounts, "MYR"),
                                     sg: Self.accounts(model.userAccounts, "SGD"))
                        .id(model.logicalBookRevision)
                }
            }
        }
        .privacySensitive()
        .navigationTitle("choice.title")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
        .environment(\.calendar, snapshot.calendar)
        .environment(\.timeZone, snapshot.calendar.timeZone)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() }
            MoneyUpKeyboardDoneToolbar()
        }
    }
}

private struct PaymentQuoteForm: View {
    @Environment(AppModel.self) private var model
    let snapshot: AppReportingSnapshot
    let my: [LedgerAccount]
    let sg: [LedgerAccount]

    private struct Input {
        var account: UUID?
        var amount = ""
        var reserve = ""
    }

    @State private var ringgit = Input()
    @State private var dollars = Input()
    @State private var payday: Date?

    private var range: ClosedRange<Date>? {
        let start = snapshot.reportingDayStart
        guard let first = snapshot.calendar.date(byAdding: .day, value: 1, to: start),
              let last = snapshot.calendar.date(byAdding: .day, value: 366, to: start) else { return nil }
        return first...last
    }

    var body: some View {
        Form {
            if let range {
                Section {
                    DatePicker("choice.payday", selection: Binding(
                        get: { payday.flatMap { range.contains($0) ? $0 : nil } ?? range.lowerBound },
                        set: { payday = $0 }
                    ), in: range, displayedComponents: .date)
                    if payday == nil {
                        Button("choice.tomorrow") { payday = range.lowerBound }
                    }
                } footer: {
                    Text("choice.instructions")
                }
                accountInputs(code: "MYR", accounts: my, input: $ringgit)
                accountInputs(code: "SGD", accounts: sg, input: $dollars)
                if let payday, range.contains(payday) {
                    results(payday)
                } else {
                    Text("choice.setDate")
                }
            }
        }
        .onAppear {
            if ringgit.account == nil && my.count == 1 { ringgit.account = my.first?.id }
            if dollars.account == nil && sg.count == 1 { dollars.account = sg.first?.id }
        }
    }

    private func accountInputs(code: String, accounts: [LedgerAccount], input: Binding<Input>) -> some View {
        Section {
            Picker("transaction.account", selection: input.account) {
                Text("banks.choose").tag(UUID?.none)
                ForEach(accounts) { account in Text(verbatim: account.name).tag(Optional(account.id)) }
            }
            .onChange(of: input.wrappedValue.account) { old, _ in
                if old != nil { input.wrappedValue.reserve = ""; input.wrappedValue.amount = "" }
            }
            FollowUpAmountField("choice.quote", text: input.amount, code: code)
            FollowUpAmountField("choice.extra", text: input.reserve, code: code)
        } header: {
            Text(verbatim: code)
        }
    }

    private func quote(_ input: Input, accounts: [LedgerAccount], until date: Date) throws -> PaymentChoice.Option {
        guard let account = accounts.first(where: { $0.id == input.account }), let currency = account.currency,
              case let .available(balance) = model.displayBalanceResult(for: account),
              let amount = moneyAmount(from: input.amount, currency: currency),
              let reserve = input.reserve.isEmpty ? Decimal.zero : moneyAmount(from: input.reserve, currency: currency)
        else { throw PaymentChoice.Issue.invalid }
        return try PaymentChoice.Option(account: account, balance: balance,
            quote: Money(amount, currency: currency), reserve: Money(reserve, currency: currency),
            schedules: model.scheduledTransactions, today: snapshot.reportingDayStart,
            payday: date, calendar: snapshot.calendar)
    }

    private func results(_ date: Date) -> some View {
        let comparison = Result {
            let a = try quote(ringgit, accounts: my, until: date)
            let b = try quote(dollars, accounts: sg, until: date)
            return try (a, b, PaymentChoice(a, b))
        }
        return Section {
            switch comparison {
            case let .success((a, b, comparison)):
                Text(suggestion(comparison.suggestion)).font(.headline)
                breakdown(a)
                breakdown(b)
            case .failure(PaymentChoice.Issue.unresolvedBills):
                Text("choice.overdue")
            case .failure:
                Text("choice.incomplete")
            }
        } footer: {
            Text("choice.note")
        }
    }

    private func breakdown(_ row: PaymentChoice.Option) -> some View {
        DisclosureGroup {
            ReviewMoneyRow("choice.balance", row.balance)
            ReviewMoneyRow("review.bills", row.bills)
            ReviewMoneyRow("review.reserve", row.reserve)
            ReviewMoneyRow("choice.quote", row.quote)
        } label: {
            ReviewMoneyRow(row.coversCommitments ? "choice.left" : "review.shortfall",
                           row.coversCommitments ? row.remaining : row.remaining.negated, emphasized: true)
        }
    }

    private func suggestion(_ value: PaymentChoice.Suggestion) -> LocalizedStringKey {
        switch value {
        case .either: "choice.both"
        case .neither: "choice.neither"
        case let .only(code): code.value == "SGD" ? "choice.sg" : "choice.my"
        }
    }
}
