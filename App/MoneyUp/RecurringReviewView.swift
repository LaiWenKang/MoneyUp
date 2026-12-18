import MoneyUpCore
import SwiftUI

struct RecurringReviewView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    @State private var subscriptionsOnly = false
    @State private var adding = false
    @State private var editing: ScheduledTransaction?
    @State private var changingStatus = false
    @State private var errorMessage: String?
    let snapshot: AppReportingSnapshot

    private var items: [ScheduledTransaction] {
        model.scheduledTransactions.filter {
            $0.kind == .expense && (!subscriptionsOnly ||
                model.accountsByID[$0.categoryAccountID]?.presetID == "expense.subscriptions")
        }.sorted { $0.nextOccurrence < $1.nextOccurrence }
    }

    var body: some View {
        let schedules = items
        return List {
            Section {
                Toggle("review.subscriptions", isOn: $subscriptionsOnly)
                Button { adding = true } label: { Label("schedule.add", systemImage: "plus") }
                NavigationLink("settings.reminders") { ReminderSettingsView() }
            } footer: {
                Text("review.recurring_note")
            }
            if let end = snapshot.calendar.date(byAdding: .day, value: 30, to: snapshot.reportingDayStart) {
                ForecastSection(
                    title: "review.next_thirty", schedules: schedules,
                    window: DateInterval(start: snapshot.reportingDayStart, end: end), calendar: snapshot.calendar
                )
            }
            if schedules.isEmpty { Text("review.no_schedules") }
            rows(schedules, status: .active, title: "review.active")
            rows(schedules, status: .paused, title: "review.paused")
            rows(schedules, status: .ended, title: "review.ended")
        }
        .disabled(changingStatus)
        .navigationTitle("review.recurring_short")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
        .environment(\.calendar, snapshot.calendar)
        .environment(\.timeZone, snapshot.calendar.timeZone)
        .toolbar { ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() } }
        .sheet(isPresented: $adding) { AddScheduleSheet() }
        .sheet(item: $editing) { item in AddScheduleSheet(schedule: item) }
        .moneyUpOperationErrorAlert(message: $errorMessage)
    }

    @ViewBuilder
    private func rows(
        _ schedules: [ScheduledTransaction], status: ScheduledTransactionStatus, title: LocalizedStringKey
    ) -> some View {
        let matches = schedules.filter { $0.status == status }
        if !matches.isEmpty {
            Section(title) {
                ForEach(matches) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(verbatim: item.name).font(.headline)
                            Text(item.frequency.localizedTitle)
                            if item.isActive { Text(item.nextOccurrence, style: .date) }
                            Text(verbatim: hidden ? MoneyAmountPrivacy.placeholder : formattedMoneyWithCurrencyCode(item.amount))
                                .monospacedDigit()
                        }
                        .privacySensitive()
                        Spacer()
                        if item.status != .ended {
                            Menu {
                                Button("action.edit") { editing = item }
                                if item.isActive {
                                    Button("schedule.pause") { changeStatus(item) }
                                } else {
                                    Button("schedule.resume") { changeStatus(item) }
                                }
                            } label: {
                                Label("action.edit", systemImage: "ellipsis.circle")
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .accessibilityLabel(Text(verbatim: AppLocalization.string("action.edit") + " " + item.name))
                        }
                    }
                }
            }
        }
    }

    private func changeStatus(_ item: ScheduledTransaction) {
        guard !changingStatus, model.canReviewSpending else { return }
        changingStatus = true
        let book = model.logicalBookRevision
        Task { @MainActor in
            defer { changingStatus = false }
            guard book == model.logicalBookRevision, model.canReviewSpending,
                  model.scheduledTransactions.contains(item) else { return }
            do {
                if item.isActive {
                    try await model.pauseScheduledTransaction(id: item.id)
                } else {
                    try await model.resumeScheduledTransaction(id: item.id)
                }
            } catch {
                errorMessage = safeUserMessage(for: error, context: .save)
            }
        }
    }
}
