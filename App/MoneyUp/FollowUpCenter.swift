import MoneyUpCore
import SwiftUI

extension AppModel {
    func saveFollowUp(_ previous: PaymentFollowUp?, as next: PaymentFollowUp?, book: UInt64) async throws {
        try await mutateProfile { profile in
            try Task.checkCancellation()
            guard canReviewSpending, book == logicalBookRevision else { throw PaymentFollowUp.Issue.changed }
            try profile.paymentFollowUps.replace(previous, with: next)
        }
    }
}

extension PaymentFollowUp.Kind {
    var followUpLabel: LocalizedStringKey {
        switch self {
        case .refund: "follow.refund"
        case .deposit: "follow.deposit"
        case .reimbursement: "follow.claim"
        case .shared: "follow.shared"
        }
    }

    var followUpIcon: String {
        switch self {
        case .refund: "arrow.uturn.backward.circle"
        case .deposit: "key"
        case .reimbursement: "doc.text"
        case .shared: "person.2"
        }
    }
}

struct FollowUpCenter: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts

    var body: some View {
        Group {
            if model.canReviewSpending {
                if hidden {
                    ContentUnavailableView("follow.reveal", systemImage: "eye.slash")
                } else if let store = model.profile?.paymentFollowUps {
                    FollowUpList(store: store, book: model.logicalBookRevision)
                        .id(model.logicalBookRevision)
                }
            }
        }
        .privacySensitive()
        .navigationTitle("follow.title")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
        .toolbar { ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() } }
    }
}

private struct FollowUpList: View {
    @Environment(AppModel.self) private var model
    @State private var creating = false
    @State private var selected: PaymentFollowUp?
    let store: PaymentFollowUps
    let book: UInt64

    var body: some View {
        let open = store.items.filter { (try? $0.overview().isSettled) != true }
        let closed = store.items.filter { (try? $0.overview().isSettled) == true }
        List {
            Section {
                if let totals = try? store.totals() {
                    ForEach(totals.incoming, id: \.currency) { ReviewMoneyRow("follow.in", $0, emphasized: true) }
                    ForEach(totals.outgoing, id: \.currency) { ReviewMoneyRow("follow.out", $0) }
                } else {
                    Text("review.unavailable")
                }
                Button { creating = true } label: {
                    Label("follow.add", systemImage: "plus.circle.fill")
                }
                .disabled(store.items.count >= 64)
                if store.items.count >= 64 { Text("follow.limit") }
            } footer: {
                Text("follow.note")
            }
            if store.items.isEmpty {
                ContentUnavailableView("follow.empty", systemImage: "arrow.down.left.circle",
                                       description: Text("follow.emptyHint"))
            }
            if !open.isEmpty {
                Section("follow.open") {
                    ForEach(open.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }) { item in
                        row(item, settled: false)
                    }
                }
            }
            if !closed.isEmpty {
                Section {
                    DisclosureGroup("follow.closed") {
                        ForEach(closed) { item in row(item, settled: true) }
                    }
                }
            }
        }
        .sheet(isPresented: $creating) {
            NewFollowUpView(book: book)
        }
        .sheet(item: $selected) { item in
            FollowUpDetail(id: item.id, book: book)
        }
    }

    private func row(_ item: PaymentFollowUp, settled: Bool) -> some View {
        Button { selected = item } label: {
            HStack(spacing: 12) {
                Image(systemName: item.kind.followUpIcon)
                    .font(.title2).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.title).font(.headline)
                    Text(item.kind.followUpLabel).font(.caption).foregroundStyle(Color.moneyUpSecondary)
                    if !settled, let due = item.due {
                        let overdue = model.reportingCalendar.compare(due, to: model.currentDateForUserAction(),
                                                                     toGranularity: .day) == .orderedAscending
                        LabeledContent(overdue ? LocalizedStringKey("follow.late") : "follow.due") {
                            Text(due.formattedForReporting(.dateTime.year().month().day(), calendar: model.reportingCalendar))
                        }
                        .font(.caption)
                    }
                    if let state = try? item.overview() {
                        if !state.pending.isZero { ReviewMoneyRow("follow.pending", state.pending) }
                        if !item.friends.isEmpty { ReviewMoneyRow("follow.mine", state.personalCost) }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Keep input parsing consistent with Quick Log, including locale and minor units.
struct FollowUpAmountField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    let code: String

    init(_ title: LocalizedStringKey, text: Binding<String>, code: String) {
        self.title = title
        _text = text
        self.code = code
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(Color.moneyUpSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            HStack {
                Text(verbatim: code).font(.subheadline.weight(.medium))
                TextField(title, text: $text, prompt: Text(verbatim: "—"))
                    .labelsHidden().accessibilityLabel(Text(title))
                    .moneyAmountKeyboard(currency: try? CurrencyCode(code))
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
            }
        }
    }
}
