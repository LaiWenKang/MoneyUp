import MoneyUpCore
import SwiftUI

struct PaydayReviewView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    @State private var customDay: Date?
    @State private var reserveText = ""
    let snapshot: AppReportingSnapshot

    private var range: ClosedRange<Date>? {
        let start = snapshot.reportingDayStart
        guard let tomorrow = snapshot.calendar.date(byAdding: .day, value: 1, to: start),
              let last = snapshot.calendar.date(byAdding: .day, value: 366, to: start),
              tomorrow <= last else { return nil }
        return tomorrow...last
    }

    private func nextIncome(in range: ClosedRange<Date>, currency: CurrencyCode) -> ScheduledTransaction? {
        model.scheduledTransactions.filter {
            $0.kind == .income && $0.isActive && $0.amount.currency == currency
                && range.contains(snapshot.calendar.startOfDay(for: $0.nextOccurrence))
        }.min { $0.nextOccurrence < $1.nextOccurrence }
    }

    var body: some View {
        Form {
            if model.canReviewSpending, let range,
               case let .available(position) = DashboardView.cashDebtPosition(for: model) {
                let funds = position.netCash
                let suggestion = nextIncome(in: range, currency: funds.currency)
                let selected = customDay.flatMap { range.contains($0) ? $0 : nil }
                let suggested = suggestion.map { snapshot.calendar.startOfDay(for: $0.nextOccurrence) }
                let day = selected ?? suggested
                Section {
                    if selected == nil, let suggestion {
                        LabeledContent("review.suggested") { Text(verbatim: suggestion.name).privacySensitive() }
                    }
                    if day == nil {
                        Text("review.choose_day")
                    }
                    DatePicker(
                        "review.date",
                        selection: Binding(get: { day ?? range.lowerBound }, set: {
                            customDay = snapshot.calendar.startOfDay(for: $0)
                        }),
                        in: range, displayedComponents: .date
                    )
                    if day == nil {
                        Button("review.tomorrow") { customDay = range.lowerBound }
                    } else if selected != nil, suggestion != nil {
                        Button("review.reset_day") { customDay = nil }
                    }
                    reserveField(currency: funds.currency)
                } footer: {
                    Text("review.reserve_note")
                }
                if let day {
                    estimate(day: day, funds: funds)
                }
            } else {
                Text("review.unavailable")
            }
        }
        .navigationTitle("review.payday")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
        .environment(\.calendar, snapshot.calendar)
        .environment(\.timeZone, snapshot.calendar.timeZone)
        .toolbar {
            MoneyUpKeyboardDoneToolbar()
            ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() }
        }
    }

    private func reserveField(currency: CurrencyCode) -> some View {
        LabeledContent("review.reserve") {
            Text(verbatim: currency.value)
            TextField("review.optional", text: $reserveText)
                .multilineTextAlignment(.trailing)
                .moneyAmountKeyboard(currency: currency)
                .privacySensitive()
                .moneyUpPrivateAmountInput(masked: hidden, accessibilityLabel: Text("review.reserve")) {
                    hidden = false
                }
        }
    }

    @ViewBuilder
    private func estimate(day: Date, funds: Money) -> some View {
        Section {
            if let value = reserveText.isEmpty ? Decimal.zero : moneyAmount(from: reserveText, currency: funds.currency),
               value >= .zero, let reserve = try? Money(value, currency: funds.currency) {
                projection(day: day, funds: funds, reserve: reserve)
            } else {
                Label("review.invalid_reserve", systemImage: "exclamationmark.triangle")
            }
        } footer: {
            Text("review.payday_note")
        }
    }

    @ViewBuilder
    private func projection(day: Date, funds: Money, reserve: Money) -> some View {
        if let estimate = try? PaydayEstimate(
            now: snapshot.instant, payday: day, calendar: snapshot.calendar,
            funds: funds, reserve: reserve, schedules: model.scheduledTransactions
        ) {
            LabeledContent("review.days") { Text(estimate.days, format: .number) }
            ReviewMoneyRow("review.daily", estimate.daily, emphasized: true)
            ReviewMoneyRow("review.net_cash", funds)
            ReviewMoneyRow("review.bills", estimate.bills)
            if estimate.remaining.amount < 0 {
                ReviewMoneyRow("review.shortfall", estimate.remaining.negated, emphasized: true)
            } else {
                ReviewMoneyRow("review.remaining", estimate.remaining)
            }
        } else if model.scheduledTransactions.contains(where: {
            $0.kind == .expense && $0.isActive && $0.amount.currency == funds.currency
                && $0.nextOccurrence < snapshot.reportingDayStart
        }) {
            Label("review.overdue", systemImage: "exclamationmark.triangle")
        } else {
            Text("review.unavailable")
        }
    }
}
