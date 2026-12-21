import MoneyUpCore
import SwiftUI

struct MonthReviewView: View {
    private struct Request: Equatable {
        let day: ReportingDayIdentity
        let book: UInt64
        let revision: UInt64
        let attempt: Int
    }

    @Environment(AppModel.self) private var model
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    @State private var result: (Request, MonthlyReview?)?
    @State private var attempt = 0
    let snapshot: AppReportingSnapshot

    private var request: Request {
        Request(day: snapshot.reportingDayIdentity, book: model.logicalBookRevision,
                revision: model.journalProjectionRevision, attempt: attempt)
    }

    var body: some View {
        let key = request
        return List {
            if model.canReviewSpending {
                if let result, result.0 == key {
                    if let report = result.1 {
                        details(report)
                    } else {
                        Text("review.unavailable")
                        Button("action.retry") { attempt += 1 }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .privacySensitive()
        .navigationTitle("month.title")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
        .toolbar { ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() } }
        .task(id: key) { await load(key) }
    }

    @ViewBuilder
    private func details(_ report: MonthlyReview) -> some View {
        Section {
            if report.totals.isEmpty { Text("review.empty") }
            ForEach(report.totals, id: \.spending.currency) { row in
                ReviewMoneyRow("review.net", row.spending, emphasized: true)
                ReviewMoneyRow("month.delta", row.change)
                ReviewMoneyRow("review.income", row.income)
                ReviewMoneyRow("review.refunds", row.refunds)
            }
        } footer: {
            Text("month.note")
        }
        if !report.categories.isEmpty {
            Section {
                ForEach(report.categories) { category in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: model.accountsByID[category.accountID]?.name ?? "—").font(.headline)
                        if category.elevated && !hidden {
                            Label("month.alert", systemImage: "arrow.up.right.circle").font(.caption)
                        }
                        ReviewMoneyRow("review.net", category.spent)
                        ReviewMoneyRow("month.delta", category.change)
                    }
                }
            } header: {
                Text("month.trends")
            } footer: {
                Text("month.baseline")
            }
        }
        Section {
            if !hidden && report.possibleRepeats > 0 {
                LabeledContent("month.repeats", value: String(report.possibleRepeats))
                Text("month.review").font(.footnote)
            }
            NavigationLink { RecurringReviewView(snapshot: snapshot) } label: {
                Label("review.recurring", systemImage: "repeat")
            }
            NavigationLink { ReminderSettingsView() } label: {
                Label("settings.reminders", systemImage: "bell")
            }
        }
    }

    private func load(_ key: Request) async {
        guard model.canReviewSpending, let window = MonthToDate(now: snapshot.instant, calendar: snapshot.calendar) else {
            result = (key, nil)
            return
        }
        do {
            let current = try await model.calendarEntries(in: window.current)
            try Task.checkCancellation()
            let previous = try await model.calendarEntries(in: window.previous)
            let accounts = model.accounts
            let report = try await Task.detached(priority: .userInitiated) {
                try MonthlyReview(current: current, previous: previous, accounts: accounts)
            }.value
            guard !Task.isCancelled, key == request, model.canReviewSpending else { return }
            result = (key, report)
        } catch {
            guard !Task.isCancelled, key == request, model.canReviewSpending else { return }
            result = (key, nil)
        }
    }
}

struct DailyPaydayCard: View {
    @Environment(AppModel.self) private var model
    let snapshot: AppReportingSnapshot

    private var estimate: PaydayEstimate? {
        guard model.canReviewSpending, model.displayPreferences.showsDailyGuidance,
              case let .available(position) = DashboardView.cashDebtPosition(for: model) else { return nil }
        let funds = position.netCash
        let start = snapshot.reportingDayStart
        let incomes = model.scheduledTransactions.filter {
            $0.isActive && $0.kind == .income && $0.amount.currency == funds.currency
                && snapshot.calendar.startOfDay(for: $0.nextOccurrence) > start
        }
        guard let date = incomes.map(\.nextOccurrence).min() else { return nil }
        return try? PaydayEstimate(
            now: snapshot.instant, payday: date, calendar: snapshot.calendar, funds: funds,
            reserve: .zero(currency: funds.currency), schedules: model.scheduledTransactions
        )
    }

    var body: some View {
        if let estimate {
            NavigationLink { PaydayReviewView(snapshot: snapshot) } label: {
                MoneyUpCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("month.today", systemImage: "calendar.badge.clock").font(.headline)
                        ReviewMoneyRow("review.daily", estimate.daily, emphasized: true)
                        LabeledContent("review.days") { Text(estimate.days, format: .number) }
                        Text("month.today_note").font(.caption).foregroundStyle(.moneyUpSecondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}
