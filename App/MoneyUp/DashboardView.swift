import MoneyUpCore
import SwiftUI
import UIKit

enum DashboardAccountPolicy {
    /// Today's cash position includes ordinary liquid assets and liabilities,
    /// but a policy-gated allowance must never inflate unrestricted cash.
    static func isIncludedInCashAndDebt(_ account: LedgerAccount) -> Bool {
        guard account.systemRole == nil else { return false }
        guard account.kind == .asset else { return true }
        return account.accountType?.isUnrestrictedLiquidity ?? true
    }
}

struct DashboardView: View {
    @MainActor
    struct UpcomingSchedule {
        let transaction: ScheduledTransaction
        let occurrence: Date

        var signedAmount: String {
            guard !MoneyAmountPrivacy.hidesAmounts else {
                return MoneyAmountPrivacy.placeholder
            }
            let sign = transaction.kind == .expense ? "−" : "+"
            return sign + formattedMoney(transaction.amount)
        }
    }

    struct CashDebtPosition {
        let cash: Money
        let debt: Money
        let netCash: Money
    }

    @Environment(AppModel.self) var model
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.appReportingSnapshot) var sharedReportingSnapshot
    @AppStorage(MoneyAmountPrivacy.storageKey)
    var hidesAmounts = MoneyAmountPrivacy.defaultHidesAmounts
    @State var isShowingFlexibleTodayBreakdown = false
    @State var isEditingPins = false
    @State var isSettingUpBudget = false
    let onOpenLog: () -> Void
    let onOpenPlan: () -> Void
    let onReviewSchedule: (Date) -> Void

    init(
        onOpenLog: @escaping () -> Void = {},
        onOpenPlan: @escaping () -> Void = {},
        onReviewSchedule: @escaping (Date) -> Void = { _ in }
    ) {
        self.onOpenLog = onOpenLog
        self.onOpenPlan = onOpenPlan
        self.onReviewSchedule = onReviewSchedule
    }

    var cashAndDebtAccounts: [LedgerAccount] {
        model.allUserAccounts.filter(DashboardAccountPolicy.isIncludedInCashAndDebt)
    }

    var cashDebtPosition: DerivedValue<CashDebtPosition> {
        Self.cashDebtPosition(for: model)
    }

    static func cashDebtPosition(for model: AppModel) -> DerivedValue<CashDebtPosition> {
        guard let currency = model.profile?.baseCurrency else {
            return .unavailable(.appNotReady)
        }
        var cash = Decimal.zero
        var debt = Decimal.zero
        do {
            let accounts = model.allUserAccounts.filter(DashboardAccountPolicy.isIncludedInCashAndDebt)
            for account in accounts where account.currency == currency {
                switch model.displayBalanceResult(for: account) {
                case let .available(balance):
                    if account.kind == .liability {
                        debt = try CheckedDecimal.adding(debt, balance.amount)
                    } else {
                        cash = try CheckedDecimal.adding(cash, balance.amount)
                    }
                case let .unavailable(issue):
                    return .unavailable(issue)
                }
            }
            return .available(
                CashDebtPosition(
                    cash: try Money(cash, currency: currency),
                    debt: try Money(debt, currency: currency),
                    netCash: try Money(
                        CheckedDecimal.subtracting(cash, debt),
                        currency: currency
                    )
                )
            )
        } catch {
            DerivedValueDiagnostics.record(
                .amountCalculationFailed,
                operation: "dashboard-cash-debt-position",
                error: error
            )
            return .unavailable(.amountCalculationFailed)
        }
    }

    /// Liquid positions outside the base currency. A saved rate estimates net
    /// worth only where the user supplied one, so these balances are listed
    /// beside the headline figure rather than folded into it at an invented
    /// rate.
    var otherCurrencyBalances: DerivedValue<[Money]> {
        guard let base = model.profile?.baseCurrency else {
            return .unavailable(.appNotReady)
        }
        var totals: [CurrencyCode: Decimal] = [:]

        for account in cashAndDebtAccounts {
            guard let currency = account.currency, currency != base else { continue }
            switch model.displayBalanceResult(for: account) {
            case let .available(balance):
                do {
                    totals[currency] = try CheckedDecimal.adding(
                        totals[currency] ?? .zero,
                        account.kind == .liability
                            ? -balance.amount
                            : balance.amount
                    )
                } catch {
                    DerivedValueDiagnostics.record(
                        .amountCalculationFailed,
                        operation: "dashboard-other-currency-position",
                        error: error
                    )
                    return .unavailable(.amountCalculationFailed)
                }
            case let .unavailable(issue):
                return .unavailable(issue)
            }
        }

        var balances: [Money] = []
        for (currency, amount) in totals.sorted(by: { $0.key < $1.key }) {
            switch DerivedValue<Money>.money(
                amount,
                currency: currency,
                operation: "dashboard-other-currency-position"
            ) {
            case let .available(money):
                if !money.isZero { balances.append(money) }
            case let .unavailable(issue):
                return .unavailable(issue)
            }
        }
        return .available(balances)
    }

    var nextScheduledTransaction: UpcomingSchedule? {
        ScheduledReviewPolicy.next(in: model.scheduledTransactions).map {
            UpcomingSchedule(transaction: $0, occurrence: $0.nextOccurrence)
        }
    }

    var budgetSummary: DerivedValue<BudgetPlanSummary?> {
        model.budgetPlanSummaryThisMonthResult(asOf: reportingDate)
    }

    var monthElapsed: Double {
        reportingSnapshot.monthElapsed
    }

    func budgetRatio(
        _ summary: BudgetPlanSummary
    ) -> DerivedValue<Double> {
        moneyUpPaceRatio(
            spent: summary.spent.amount,
            limit: summary.limit.amount,
            operation: "dashboard-budget-ratio"
        )
    }
}

struct FlexibleTodayBreakdownSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let breakdown: FlexibleTodayBreakdown

    private var displayedPeriodEnd: Date {
        breakdown.periodEnd.addingTimeInterval(-1)
    }

    private var displayedPeriodDescription: String {
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        let start = breakdown.periodStart.formattedForReporting(
            style,
            calendar: model.reportingCalendar
        )
        let end = displayedPeriodEnd.formattedForReporting(
            style,
            calendar: model.reportingCalendar
        )
        return "\(start) – \(end)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        MoneyUpBrandMark()
                            .frame(width: 54, height: 54)
                            .padding(10)
                            .background(Color.accentColor.opacity(0.12), in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text("dashboard.safe_to_spend")
                                .font(.headline)
                            Text(maskingAmounts: formattedMoney(breakdown.amountPerDay))
                                .font(.largeTitle.bold().monospacedDigit())
                        }
                    }

                    MoneyUpCard {
                        VStack(spacing: 0) {
                            calculationRow(
                                "dashboard.safe_to_spend.budget_remaining",
                                value: formattedMoney(breakdown.flexibleBudgetRemaining),
                                symbol: "chart.pie.fill"
                            )
                            calculationDivider(operatorSymbol: "minus")
                            calculationRow(
                                "dashboard.safe_to_spend.commitments",
                                value: formattedMoney(breakdown.flexibleCommitments),
                                symbol: "calendar.badge.clock"
                            )
                            calculationDivider(operatorSymbol: "equal")
                            calculationRow(
                                "dashboard.safe_to_spend.period_available",
                                value: formattedMoney(breakdown.availableForRemainingPeriod),
                                symbol: "calendar"
                            )
                            calculationDivider(operatorSymbol: "divide")
                            calculationRow(
                                "dashboard.safe_to_spend.days_remaining",
                                value: breakdown.remainingDayCount.formatted(),
                                symbol: "sun.max.fill"
                            )
                        }
                    }

                    MoneyUpCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("dashboard.safe_to_spend.period", systemImage: "calendar")
                                .font(.headline)
                            Text(displayedPeriodDescription)
                                .font(.subheadline)
                                .foregroundStyle(.moneyUpSecondary)
                        }
                    }

                    MoneyUpCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(
                                "dashboard.safe_to_spend.exclusions",
                                systemImage: "info.circle.fill"
                            )
                            .font(.headline)

                            exclusionRow("dashboard.safe_to_spend.exclusion_unbudgeted")
                            exclusionRow("dashboard.safe_to_spend.exclusion_income")
                            exclusionRow("dashboard.safe_to_spend.no_rates")
                            exclusionRow("dashboard.safe_to_spend.schedule_assumption")

                            ForEach(
                                breakdown.excludedForeignSpending,
                                id: \.currency
                            ) { money in
                                HStack {
                                    Label(
                                        "dashboard.safe_to_spend.foreign_spending_excluded",
                                        systemImage: "globe"
                                    )
                                    Spacer(minLength: 12)
                                    Text(maskingAmounts: formattedMoney(money))
                                        .monospacedDigit()
                                }
                                .font(.subheadline)
                                .accessibilityElement(children: .combine)
                            }

                            ForEach(
                                breakdown.excludedForeignCommitments,
                                id: \.currency
                            ) { money in
                                HStack {
                                    Label(
                                        "dashboard.safe_to_spend.foreign_excluded",
                                        systemImage: "globe"
                                    )
                                    Spacer(minLength: 12)
                                    Text(maskingAmounts: formattedMoney(money))
                                        .monospacedDigit()
                                }
                                .font(.subheadline)
                                .accessibilityElement(children: .combine)
                            }

                            if breakdown.schedulesNeedingReview > 0 {
                                Label(
                                    String(
                                        format: AppLocalization.string(
                                            "dashboard.safe_to_spend.review_schedules"
                                        ),
                                        breakdown.schedulesNeedingReview
                                    ),
                                    systemImage: "exclamationmark.calendar"
                                )
                                .font(.subheadline)
                            }
                        }
                    }
                }
                .padding()
            }
            .background { MoneyUpBackdrop() }
            .navigationTitle("dashboard.safe_to_spend.how")
            .moneyUpNavigationSurface()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("action.done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func calculationRow(
        _ title: LocalizedStringKey,
        value: String,
        symbol: String
    ) -> some View {
        HStack(spacing: 12) {
            MoneyUpSymbolBadge(systemImage: symbol)
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 12)
            Text(maskingAmounts: value)
                .font(.subheadline.monospacedDigit().weight(.semibold))
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func calculationDivider(operatorSymbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: operatorSymbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(.tint)
                .frame(width: 44)
            Divider()
        }
        .accessibilityHidden(true)
    }

    private func exclusionRow(_ key: LocalizedStringKey) -> some View {
        Label(key, systemImage: "circle.dashed")
            .font(.subheadline)
            .foregroundStyle(.moneyUpSecondary)
    }
}
