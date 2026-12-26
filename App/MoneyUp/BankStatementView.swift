import MoneyUpCore
import PDFKit
import SwiftUI

struct BankStatementView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.canReviewSpending {
            BankStatementWorkspace()
                .id(model.logicalBookRevision)
        }
    }
}

private enum StatementFile: Sendable {
    case ready(BankStatement)
    case needsMapping(BankStatement.CSV)

    static func read(_ url: URL, currency: CurrencyCode, calendar: Calendar) throws -> StatementFile {
        let data = try DelimitedImportFile.readData(url)
        let pdf = data.starts(with: "%PDF-".utf8)
        let text = try pdf ? extract(data) : DelimitedImportFile.decode(data)
        do {
            return .ready(try BankStatement(text: text, isPDF: pdf, currency: currency, calendar: calendar))
        } catch BankStatement.Issue.format where !pdf {
            return .needsMapping(try BankStatement.CSV(text))
        }
    }

    private static func extract(_ data: Data) throws -> String {
        guard let document = PDFDocument(data: data), !document.isEncrypted else {
            throw BankStatement.Issue.format
        }
        guard (1...30).contains(document.pageCount) else { throw BankStatement.Issue.limit }
        var text = ""
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index)?.string,
                  !page.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BankStatement.Issue.format
            }
            text += page + "\n"
            guard text.utf8.count <= 2_000_000 else { throw BankStatement.Issue.limit }
        }
        return text
    }
}

private struct BankStatementWorkspace: View {
    private struct Request: Equatable {
        let id: UUID
        let revision: UInt64
    }

    @Environment(AppModel.self) private var model
    @AppStorage(MoneyAmountPrivacy.storageKey) private var hidden = MoneyAmountPrivacy.defaultHidesAmounts
    @State private var pendingCSV: BankStatement.CSV?
    @State private var selection: UUID?
    @State private var picking = false
    @State private var reading = false
    @State private var generation = UUID()
    @State private var statement: BankStatement?
    @State private var error: LocalizedStringKey?
    @State private var result: (Request, [BankStatement.Review])?
    @State private var seed: BankEntrySeed?
    @State private var onlyIssues = false
    @State private var search = ""
    @State private var expanded = false

    private var accounts: [LedgerAccount] {
        model.userAccounts.filter {
            !$0.isHiddenFromEntry && $0.accountType != .restrictedAllowance
                && ["MYR", "SGD"].contains($0.currency?.value ?? "")
        }
    }

    private var account: LedgerAccount? { accounts.first { $0.id == selection } }

    private var request: Request {
        Request(id: generation, revision: model.journalProjectionRevision)
    }

    var body: some View {
        let current = request
        return Form {
            Section {
                Picker("banks.account", selection: $selection) {
                    Text("banks.choose").tag(UUID?.none)
                    ForEach(accounts) { account in
                        Text(verbatim: account.name + " · " + (account.currency?.value ?? "")).tag(Optional(account.id))
                    }
                }
                .disabled(reading)
                Button { picking = true } label: {
                    Label("banks.file", systemImage: "doc.badge.plus")
                }
                .disabled(account == nil || reading)
                if accounts.isEmpty { Text("banks.empty") }
                if reading { ProgressView() }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Button("action.retry") { picking = true }.disabled(account == nil)
                }
            } footer: {
                Text("banks.format")
            }
            if let pendingCSV, let currency = account?.currency {
                StatementColumnPicker(csv: pendingCSV, currency: currency, calendar: model.reportingCalendar) { value in
                    self.pendingCSV = nil
                    statement = value
                    generation = UUID()
                }
                .id(generation)
                HoldToClearButton { reset() }
            }
            if let statement, account?.currency == statement.currency {
                if let result, result.0 == current {
                    report(result.1, statement: statement)
                } else if error == nil {
                    ProgressView()
                }
            }
            BankAutomationGuide()
        }
        .navigationTitle("banks.title")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
        .privacySensitive()
        .toolbar { ToolbarItem(placement: .primaryAction) { MoneyUpAmountPrivacyButton() } }
        .fileImporter(isPresented: $picking, allowedContentTypes: DelimitedImportFile.allowedContentTypes) { choice in
            switch choice {
            case let .success(url): read(url)
            case .failure: error = "banks.failed"
            }
        }
        .sheet(item: $seed) { item in
            QuickLogSheet(initialKind: item.kind).environment(\.bankEntrySeed, item)
        }
        .onChange(of: account) { _, _ in reset() }
        .task(id: current) { await compare(current) }
    }

    @ViewBuilder
    private func report(_ rows: [BankStatement.Review], statement: BankStatement) -> some View {
        Section {
            LabeledContent("banks.parsed", value: String(rows.count))
            LabeledContent("banks.skipped", value: String(statement.skipped))
            Toggle("banks.only", isOn: $onlyIssues)
            if !hidden { BankSearchField(text: $search, expanded: $expanded) }
            HoldToClearButton { reset() }
        } footer: {
            Text("banks.caution")
        }
        Section {
            ForEach(rows.filter { item in
                (!onlyIssues || item.status != .likelyMatch)
                    && (hidden || search.isEmpty || item.row.detail.localizedCaseInsensitiveContains(search))
            }) { item in
                BankMovementView(item: item, currency: statement.currency, hidden: hidden) { kind in
                    guard let account, account.currency == statement.currency, model.canReviewSpending else { return }
                    seed = BankEntrySeed(row: item.row, account: account, kind: kind)
                }
            }
            .id(generation)
        }
    }

    private func reset() {
        generation = UUID()
        pendingCSV = nil
        statement = nil
        result = nil
        error = nil
        seed = nil
        reading = false
        search = ""
        onlyIssues = false
        expanded = false
    }

    private func read(_ url: URL) {
        guard let currency = account?.currency, model.canReviewSpending else { return }
        reset()
        reading = true
        let token = generation
        let calendar = model.reportingCalendar
        let book = model.logicalBookRevision
        Task {
            let work = Task.detached(priority: .userInitiated) {
                try StatementFile.read(url, currency: currency, calendar: calendar)
            }
            let parsed = await work.result
            guard token == generation, book == model.logicalBookRevision, model.canReviewSpending else { return }
            reading = false
            switch parsed {
            case let .success(.needsMapping(csv)): pendingCSV = csv
            case let .success(.ready(value)):
                statement = value
                generation = UUID()
            case .failure(BankStatement.Issue.currency): error = "banks.mismatch"
            case .failure(BankStatement.Issue.limit): error = "banks.limit"
            case .failure: error = "banks.failed"
            }
        }
    }

    private func compare(_ key: Request) async {
        guard let statement, let account, account.currency == statement.currency, model.canReviewSpending else { return }
        do {
            let entries = try await model.calendarEntries(in: statement.interval)
            let rows = await Task.detached(priority: .userInitiated) {
                statement.reconcile(with: entries, accountID: account.id)
            }.value
            guard !Task.isCancelled, request == key, model.canReviewSpending else { return }
            result = (key, rows)
        } catch {
            guard !Task.isCancelled, request == key, model.canReviewSpending else { return }
            self.error = "review.unavailable"
        }
    }
}

private struct BankMovementView: View {
    @Environment(AppModel.self) private var model
    let item: BankStatement.Review
    let currency: CurrencyCode
    let hidden: Bool
    let open: (QuickLogKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: hidden ? MoneyAmountPrivacy.placeholder : item.row.detail).font(.headline)
            Text(item.row.date.formattedForReporting(.dateTime.year().month().day(), calendar: model.reportingCalendar))
                .font(.caption)
            if let value = try? Money(item.row.amount, currency: currency) {
                ReviewMoneyRow(title, value)
            }
            if case let .differentAmount(amount) = item.status, let ledger = try? Money(amount, currency: currency) {
                ReviewMoneyRow("banks.recorded", ledger)
            }
            if let check = item.debitCheck, !hidden {
                StatementDebitCheckView(check: check)
            }
            if item.status != .likelyMatch && !hidden {
                Menu {
                    if item.row.amount < 0 {
                        Button("transaction.expense") { open(.expense) }
                        Button("transaction.transfer") { open(.transfer) }
                    } else {
                        Button("transaction.income") { open(.income) }
                        Button("transaction.refund") { open(.refund) }
                    }
                } label: {
                    Label("banks.draft", systemImage: "square.and.pencil")
                }
            }
        }
    }

    private var title: LocalizedStringKey {
        switch item.status {
        case .likelyMatch: "banks.match"
        case .possibleRepeat: "banks.repeat"
        case .differentAmount: "banks.difference"
        case .missing: "banks.missing"
        case .verifyPayee: "banks.verify"
        }
    }
}

struct BankEntrySeed: Sendable, Identifiable {
    let id = UUID()
    let account: LedgerAccount
    let kind: QuickLogKind
    let statement: BankStatement.Row?
    let payment: SharedPayment?
    let paymentBookRevision: UInt64?
    let onSaved: (@MainActor @Sendable () -> Void)?

    init(row: BankStatement.Row, account: LedgerAccount, kind: QuickLogKind) {
        self.statement = row
        self.account = account
        self.kind = kind
        payment = nil
        paymentBookRevision = nil
        onSaved = nil
    }

    init(payment: SharedPayment, account: LedgerAccount, kind: QuickLogKind, bookRevision: UInt64,
         onSaved: @escaping @MainActor @Sendable () -> Void) {
        paymentBookRevision = bookRevision
        self.payment = payment
        self.account = account
        self.kind = kind
        statement = nil
        self.onSaved = onSaved
    }
}

extension EnvironmentValues {
    @Entry var bankEntrySeed: BankEntrySeed? = nil
}

struct BankAutomationGuide: View {
    var body: some View {
        Section("banks.guide") {
            DisclosureGroup("shared.intro") { Text("shared.steps") }
            DisclosureGroup("banks.shortcut") {
                Text("banks.shortcut_steps")
                Text("banks.shortcut_privacy")
            }
            DisclosureGroup("banks.reminder") { Text("banks.reminder_steps") }
            DisclosureGroup("banks.template") {
                Text(verbatim: "Date,Description,Amount,Currency\n2026-12-01,Lunch,-8.50,SGD\n2026-12-02,Salary,+500.00,SGD")
                    .font(.footnote.monospaced()).textSelection(.enabled)
                Text("banks.columns")
            }
        }
    }
}

private struct StatementColumnPicker: View {
    @State private var fields: [BankStatement.Field: Int] = [:]
    @State private var problem: LocalizedStringKey?
    @State private var working = false
    @State private var attempt = 0
    let csv: BankStatement.CSV
    let currency: CurrencyCode
    let calendar: Calendar
    let onSuccess: (BankStatement) -> Void

    var body: some View {
        Section {
            Text("banks.mapping")
            ForEach(BankStatement.Field.allCases, id: \.rawValue) { field in
                Picker(label(field), selection: Binding(
                    get: { fields[field] },
                    set: { fields[field] = $0; problem = nil }
                )) {
                    Text(verbatim: "—").tag(Int?.none)
                    ForEach(csv.headers.indices, id: \.self) { index in
                        Text(verbatim: csv.headers[index]).tag(Optional(index))
                    }
                }
            }
            if let problem {
                Text(problem).foregroundStyle(Color.moneyUpWarning).accessibilityAddTraits(.isStaticText)
            }
            Button("import.apply_mapping") { attempt += 1 }
            if working { ProgressView() }
        } header: {
            Text("import.column_mapping")
        }
        .disabled(working)
        .task(id: attempt) { if attempt > 0 { await apply() } }
    }

    private func apply() async {
        working = true
        defer { working = false }
        let mapping = fields
        let work = Task.detached(priority: .userInitiated) { [csv, currency, calendar] in
            try csv.statement(mapping: mapping, currency: currency, calendar: calendar)
        }
        let result = await work.result
        guard !Task.isCancelled, mapping == fields else { return }
        switch result {
        case let .success(value): onSuccess(value)
        case .failure(BankStatement.Issue.currency): problem = "banks.mismatch"
        case .failure(BankStatement.Issue.limit): problem = "banks.limit"
        case .failure: problem = "banks.mapping_error"
        }
    }

    private func label(_ field: BankStatement.Field) -> LocalizedStringKey {
        switch field {
        case .date: "import.field.date"
        case .description: "import.field.payee"
        case .amount: "import.field.amount"
        case .debit: "banks.debit"
        case .credit: "banks.credit"
        case .currency: "import.field.currency"
        case .direction: "banks.direction"
        }
    }
}
