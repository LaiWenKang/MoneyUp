import MoneyUpCore
import SwiftUI

extension AppModel {
    /// A quick capture session can post without granting read access.
    var canReviewSpending: Bool {
        state == .ready && !isScreenLocked && !isLogOnlyAccess
            && !requiresAuthenticationPrivacyCover && !isBookReplacementInProgress
    }
}

struct SpendingReviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.appReportingSnapshot) private var sharedSnapshot

    var body: some View {
        if model.canReviewSpending {
            let snapshot = sharedSnapshot ?? AppReportingSnapshot(
                instant: model.currentDateForUserAction(), calendar: model.reportingCalendar
            )
            SpendingReviewContent(snapshot: snapshot)
                .id(model.logicalBookRevision)
                .environment(\.calendar, snapshot.calendar)
                .environment(\.timeZone, snapshot.calendar.timeZone)
        }
    }
}

struct SpendingReviewContent: View {
    private struct Request: Equatable {
        let day: ReportingDayIdentity
        let revision: UInt64
        let attempt: Int
    }

    @Environment(AppModel.self) private var model
    @State private var result: (Request, [WeeklyMovement]?)?
    @State private var attempt = 0
    let snapshot: AppReportingSnapshot

    private var request: Request {
        Request(day: snapshot.reportingDayIdentity, revision: model.journalProjectionRevision, attempt: attempt)
    }

    var body: some View {
        let current = request
        return List {
            if let window = ReviewWindow(now: snapshot.instant, calendar: snapshot.calendar) {
                Section {
                    if let result, result.0 == current {
                        if let rows = result.1 {
                            if rows.isEmpty { Text("review.empty") }
                            ForEach(rows, id: \.spending.currency) { row in
                                ReviewMoneyRow("review.net", row.spending, emphasized: true)
                                ReviewMoneyRow("review.change", row.change)
                                ReviewMoneyRow("review.income", row.income)
                                ReviewMoneyRow("review.refunds", row.refunds)
                            }
                        } else {
                            Text("review.unavailable")
                            Button("action.retry") { attempt += 1 }
                        }
                    } else {
                        ProgressView()
                    }
                } header: {
                    Text("review.last_seven")
                } footer: {
                    Text("review.week_note")
                }
                .task(id: current) { await load(window, for: current) }
                ForecastSection(
                    title: "review.next_seven", schedules: model.scheduledTransactions,
                    window: window.upcoming, calendar: snapshot.calendar
                )
            } else {
                Text("review.unavailable")
            }
            destinations
        }
        .navigationTitle("review.title")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
        .toolbar { ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() } }
    }

    private var destinations: some View {
        Section {
            NavigationLink {
                BankStatementView()
            } label: {
                Label("banks.title", systemImage: "doc.text.magnifyingglass")
            }
            NavigationLink {
                FollowUpCenter()
            } label: {
                Label("follow.title", systemImage: "arrow.down.left.circle")
            }
            if PaymentChoiceView.canCompare(model.userAccounts) {
                NavigationLink {
                    PaymentChoiceView(snapshot: snapshot)
                } label: {
                    Label("choice.title", systemImage: "arrow.left.arrow.right.circle")
                }
            }
            NavigationLink {
                MonthReviewView(snapshot: snapshot)
            } label: {
                Label("month.title", systemImage: "calendar.badge.clock")
            }
            NavigationLink {
                PaydayReviewView(snapshot: snapshot)
            } label: {
                Label("review.payday", systemImage: "calendar.badge.plus")
            }
            NavigationLink {
                RecurringReviewView(snapshot: snapshot)
            } label: {
                Label("review.recurring", systemImage: "repeat")
            }
            NavigationLink {
                PaymentAutomationGuide()
            } label: {
                Label("review.automation", systemImage: "bolt")
            }
            NavigationLink {
                ReminderSettingsView()
            } label: {
                Label("settings.reminders", systemImage: "bell")
            }
        }
    }

    private func load(_ window: ReviewWindow, for key: Request) async {
        let book = model.logicalBookRevision
        do {
            let current = try await model.historySummary(query: HistoryQuery(
                startDate: window.current.start, endDateExclusive: window.current.end
            ))
            try Task.checkCancellation()
            let previous = try await model.historySummary(query: HistoryQuery(
                startDate: window.previous.start, endDateExclusive: window.previous.end
            ))
            guard !Task.isCancelled, key == request, model.logicalBookRevision == book,
                  model.canReviewSpending else { return }
            result = (key, try WeeklyMovement.compare(current: current, previous: previous))
        } catch {
            guard !Task.isCancelled, key == request, model.logicalBookRevision == book,
                  model.canReviewSpending else { return }
            result = (key, nil)
        }
    }
}

struct ReviewMoneyRow: View {
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    let title: LocalizedStringKey
    let value: Money
    let emphasized: Bool

    init(_ title: LocalizedStringKey, _ value: Money, emphasized: Bool = false) {
        self.title = title
        self.value = value
        self.emphasized = emphasized
    }

    var body: some View {
        LabeledContent(title) {
            Text(maskingAmounts: hidden ? MoneyAmountPrivacy.placeholder : formattedMoneyWithCurrencyCode(value))
                .monospacedDigit()
                .foregroundStyle(emphasized ? Color.primary : Color.moneyUpSecondary)
                .privacySensitive()
        }
        .font(emphasized ? .headline : .body)
    }
}

struct ForecastSection: View {
    let title: LocalizedStringKey
    let schedules: [ScheduledTransaction]
    let window: DateInterval
    let calendar: Calendar

    var body: some View {
        Section {
            if let forecast = try? BillForecast(
                schedules: schedules, from: window.start, until: window.end, calendar: calendar
            ) {
                if !forecast.overdue.isEmpty {
                    Label("review.overdue", systemImage: "exclamationmark.triangle")
                } else if forecast.payments.isEmpty {
                    Text("review.no_bills")
                } else {
                    ForEach(forecast.totals.keys.sorted(), id: \.self) { code in
                        if let amount = forecast.totals[code] {
                            ReviewMoneyRow("review.bills", amount, emphasized: true)
                        }
                    }
                    if let first = forecast.payments.first,
                       let item = schedules.first(where: { $0.id == first.scheduleID }) {
                        LabeledContent {
                            Text(first.date, style: .date)
                        } label: {
                            Text(verbatim: item.name).privacySensitive()
                        }
                    }
                }
            } else {
                Text("review.unavailable")
            }
        } header: {
            Text(title)
        }
    }
}
