import MoneyUpCore
import SwiftUI

struct BudgetPlanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appReportingSnapshot) private var sharedSnapshot
    @Bindable var workspace: PlanWorkspaceState

    init(workspace: PlanWorkspaceState = PlanWorkspaceState()) {
        self.workspace = workspace
    }
    @State private var presentation: DerivedValue<MonthlyBudgetPresentation>?
    @State private var loadRequestID = UUID()
    /// What the budget on screen was loaded for, so a recalculation keeps it.
    @State private var presentedIdentity: String?
    @State private var presentedScope: String?
    @State private var editingNode: BudgetNode?
    @State private var isAddingCategory = false
    @State private var isManagingCategories = false
    @State private var isSettingUpStarterBudget = false
    @State private var errorMessage: String?
    @AppStorage(MoneyUpDisclosureSection.planBudgetDetail.rawValue)
    private var showsRowDetail = false

    private var now: Date { sharedSnapshot?.instant ?? model.currentDateForUserAction() }
    private var date: Date {
        guard let selectedDate = workspace.budgetDate,
              !model.reportingCalendar.isDate(selectedDate, equalTo: now, toGranularity: .month)
        else { return now }
        return model.reportingCalendar.dateInterval(of: .month, for: selectedDate)?.start ?? selectedDate
    }
    private var currency: CurrencyCode? {
        workspace.budgetCurrencyCode.flatMap { try? CurrencyCode($0) } ?? model.profile?.baseCurrency
    }
    private var isCurrentMonth: Bool {
        model.reportingCalendar.isDate(date, equalTo: now, toGranularity: .month)
    }
    private var isClosed: Bool {
        (model.reportingCalendar.dateInterval(of: .month, for: date)?.end ?? date) <= now
    }
    /// The month and currency on screen; changing either starts from empty.
    private var scopeIdentity: String {
        let parts = model.reportingCalendar.dateComponents([.year, .month], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(currency?.value ?? "")"
    }

    private var loadIdentity: String {
        "\(scopeIdentity)-"
            + "\(model.budgetNodesRevision)-\(model.journalProjectionRevision)-"
            + "\(model.logicalBookRevision)-\(model.isJournalMutationInProgress)-\(model.isLifecycleMutationInProgress)"
    }

    private var pacingSelection: Binding<BudgetPacingCadence> {
        Binding(
            get: { workspace.hasChosenPacingCadence ? workspace.pacingCadence : model.displayPreferences.preferredGuidanceCadence },
            set: { workspace.pacingCadence = $0; workspace.hasChosenPacingCadence = true }
        )
    }

    var body: some View {
        List {
            scopeSection
            if isClosed {
                Section { Label("budget.closed_period", systemImage: "clock.badge.checkmark") }
            }
            if let presentation {
                switch presentation {
                case let .available(snapshot):
                    budgetContent(snapshot)
                        .modifier(MoneyUpStaleContent(isStale: presentedIdentity != loadIdentity))
                case let .unavailable(issue):
                    Section {
                        DerivedValueUnavailableView(issue: issue, prominent: true)
                        if issue == .budgetHistoryUnavailable {
                            Button("history.scope.month") { workspace.budgetDate = nil }
                        } else if issue.needsBudgetHistoryReview {
                            NavigationLink { DataSafetyView() } label: { Text("backup.data_safety") }
                        } else {
                            Button("action.retry") {
                                model.retryUnavailableJournalProjection()
                                Task { await load() }
                            }
                        }
                    }
                }
            } else {
                Section { MoneyUpLoadingPlaceholder(title: "budget.loading") }
            }
            if isCurrentMonth, model.profile?.intelligenceEnabled == true { exploreSection }
        }
        .listSectionSpacing(16)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.moneyUpBackground)
        .navigationTitle("plan.budget")
            .moneyUpNavigationSurface()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: loadIdentity) { await load() }
        .toolbar { toolbar }
        .sheet(item: $editingNode) { node in
            BudgetEditorSheet(
                node: node, asOf: date, currency: currency,
                childAllocation: presentation?.value?.progress.first { $0.node.id == node.id }?.childAllocation
            )
        }
        .navigationDestination(for: UUID.self) { nodeID in
            if let currency {
                BudgetSpendingHistoryView(nodeID: nodeID, date: date, currency: currency)
            }
        }
        .sheet(isPresented: $isAddingCategory) { AddCategorySheet(kind: .expense) }
        .sheet(isPresented: $isSettingUpStarterBudget) { StarterBudgetSetupSheet() }
        .sheet(isPresented: $isManagingCategories) { CategoryManagementList() }
        .moneyUpOperationErrorAlert(message: $errorMessage)
    }

    private var scopeSection: some View {
        Section {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    monthPicker
                    currencyPicker(compact: true)
                }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 8) {
                    monthPicker
                    currencyPicker(compact: false)
                }
            }
            // Controls, not content: they sit on the page instead of a card.
            .listRowBackground(Color.clear)
        }
    }

    private var monthPicker: some View {
        BudgetMonthPicker(selection: Binding(
            get: { workspace.budgetDate ?? now }, set: { workspace.budgetDate = $0 }
        ), calendar: model.reportingCalendar)
    }

    private func currencyPicker(compact: Bool) -> some View {
        SearchableCurrencyPicker(
            title: "transaction.currency",
            selection: Binding(get: { currency?.value ?? "" }, set: { workspace.budgetCurrencyCode = $0 }),
            existing: model.budgetCurrencies, compact: compact
        )
    }

    @ViewBuilder
    private func budgetContent(_ snapshot: MonthlyBudgetPresentation) -> some View {
        let outline = BudgetOutline.items(snapshot.progress.map(\.node))
        let groups = Dictionary(grouping: outline, by: \.rootID)
        let progress = Dictionary(uniqueKeysWithValues: snapshot.progress.map { ($0.node.id, $0) })
        if !snapshot.unclassifiedNodeIDs.isEmpty {
            Section {
                Label(
                    String(format: AppLocalization.string("plan.purpose_review_title"), snapshot.unclassifiedNodeIDs.count),
                    systemImage: "exclamationmark.shield"
                )
                Text("plan.purpose_review_detail").font(.caption).foregroundStyle(.moneyUpSecondary)
            }
        }
        if isCurrentMonth, currency == model.profile?.baseCurrency,
           !outline.isEmpty, !outline.contains(where: { $0.node.limit != nil }) {
            starterBudgetSection
        }
        if let summary = snapshot.summary {
            Section {
                BudgetSummaryCard(
                    limit: summary.limit, spent: summary.spent, remaining: summary.remaining,
                    elapsed: isCurrentMonth ? sharedSnapshot?.monthElapsed ?? 0 : isClosed ? 1 : 0
                )
                .listRowBackground(BudgetMotionSurface())
                if !summary.unbudgetedSpent.isZero {
                    LabeledContent("budget.unbudgeted_spending", maskingAmounts: formattedMoney(summary.unbudgetedSpent))
                }
                DisclosureGroup("budget.composition") {
                    BudgetCompositionView(progress: snapshot.progress, allowsEditing: !isClosed, showsTitle: false) { node in
                        if !isClosed { editingNode = node }
                    }
                }
                if isCurrentMonth {
                    NavigationLink { BudgetSimulatorView() } label: {
                        Label("simulator.title", systemImage: "slider.horizontal.3")
                    }
                }
            }
        }
        if isCurrentMonth, outline.contains(where: { $0.node.limit != nil }),
           model.displayPreferences.showsDailyGuidance {
            Section {
                if dynamicTypeSize.isAccessibilitySize {
                    pacingPicker.pickerStyle(.menu)
                } else {
                    pacingPicker.pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                }
            }
        }
        ForEach(outline.filter { $0.depth == 0 }) { root in
            Section {
                categoryRow(root, progress: progress[root.id], snapshot: snapshot)
                let children = (groups[root.id] ?? []).filter { $0.id != root.id }
                if !children.isEmpty {
                    DisclosureGroup {
                        ForEach(children) { item in
                            categoryRow(item, progress: progress[item.id], snapshot: snapshot)
                        }
                    } label: {
                        Text(String(format: AppLocalization.string("budget.subcategory_count"), children.count))
                            .font(.subheadline)
                    }
                }
            }
        }
        if outline.isEmpty {
            Section {
                MoneyUpStatePlaceholder(systemImage: "square.grid.2x2", title: "plan.empty", illustration: "MoneyUpScenarioStudio") {
                    Button("category.add") { isAddingCategory = true }
                        .buttonStyle(.borderedProminent)
                        .tint(.moneyUpAction)
                }
            }
        }
    }

    /// A book whose categories have no limits yet gets the one-screen setup
    /// first; editing limits one row at a time stays available below.
    private var starterBudgetSection: some View {
        Section {
            Button { isSettingUpStarterBudget = true } label: {
                HStack(spacing: 12) {
                    MoneyUpSymbolBadge(systemImage: "wand.and.stars")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("budget.setup.title").font(.headline)
                        Text("budget.setup.cta_detail")
                            .font(.subheadline).foregroundStyle(.moneyUpSecondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MoneyUpPressableButtonStyle())
            .foregroundStyle(.primary)
            .accessibilityIdentifier("plan-starter-budget")
        }
    }

    private var pacingPicker: some View {
        Picker("plan.pacing_view", selection: pacingSelection) {
            Text("plan.pacing.today").tag(BudgetPacingCadence.daily)
            Text("plan.pacing.this_week").tag(BudgetPacingCadence.weekly)
            Text("plan.pacing.rest_of_month").tag(BudgetPacingCadence.monthly)
        }
    }

    /// A row without a limit reads "Tap to set a monthly limit", so a tap opens
    /// the limit editor; a row with a limit opens its detail.
    @ViewBuilder
    private func categoryRowTarget(
        _ item: BudgetOutlineItem,
        progress: BudgetProgress?,
        snapshot: MonthlyBudgetPresentation
    ) -> some View {
        if item.node.limit == nil, !isClosed {
            Button { editingNode = item.node } label: {
                categoryRowContent(item, progress: progress, snapshot: snapshot)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: item.id) {
                categoryRowContent(item, progress: progress, snapshot: snapshot)
            }
        }
    }

    @ViewBuilder
    private func categoryRow(
        _ item: BudgetOutlineItem,
        progress: BudgetProgress?,
        snapshot: MonthlyBudgetPresentation
    ) -> some View {
        categoryRowTarget(item, progress: progress, snapshot: snapshot)
        .contextMenu {
            if !isClosed {
                Button("budget.edit") { editingNode = item.node }
                Button("lifecycle.manage_categories") { isManagingCategories = true }
            }
            if isCurrentMonth, currency == model.profile?.baseCurrency,
               model.isBudgetNodePinned(item.id) || model.canPinAnotherBudgetNode {
                Button(model.isBudgetNodePinned(item.id) ? "plan.unpin_from_today" : "plan.pin_to_today") {
                    Task {
                        do { try await model.setBudgetNodePinned(item.id, isPinned: !model.isBudgetNodePinned(item.id)) }
                        catch { errorMessage = safeUserMessage(for: error, context: .save) }
                    }
                }
            }
        }
    }

    private func categoryRowContent(
        _ item: BudgetOutlineItem, progress: BudgetProgress?, snapshot: MonthlyBudgetPresentation
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            BudgetRow(
                node: item.node, depth: item.depth, progress: progress,
                elapsed: isCurrentMonth ? sharedSnapshot?.monthElapsed ?? 0 : isClosed ? 1 : 0,
                purpose: snapshot.purposes[item.id] ?? .unclassified,
                displayedPacingCadence: pacingSelection.wrappedValue,
                showsDetail: showsRowDetail, reportingDate: date,
                showsName: true, showsPacing: isCurrentMonth
            )
            if item.node.allocationMode == .fixedTotal, item.node.limit != nil,
               let child = progress?.childAllocation {
                Text(child.amount > (item.node.limit?.amount ?? .zero)
                    ? "budget.children_overallocated" : "budget.fixed_total_detail")
                    .font(.caption).foregroundStyle(.moneyUpSecondary)
            }
            if snapshot.unclassifiedNodeIDs.contains(item.id), item.node.limit == nil {
                Label("plan.purpose.unclassified", systemImage: "questionmark.circle")
                    .font(.caption).foregroundStyle(Color.moneyUpWarning)
            }
            if progress?.childAllocation != nil, let directRemaining = progress?.directRemaining, directRemaining.amount < .zero {
                Label("budget.direct_overspent", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Color.moneyUpDanger)
            }
        }
    }

    private var exploreSection: some View {
        Section("simulator.explore") {
            if model.profile?.intelligenceEnabled == true {
                NavigationLink { BudgetSuggestionReviewView() } label: {
                    Label("intelligence.budget.review_title", systemImage: "wand.and.stars")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button { isManagingCategories = true } label: {
                    Label("lifecycle.manage_categories", systemImage: "square.grid.2x2")
                }
                Toggle("budget.show_details", isOn: $showsRowDetail.animation(MoneyUpMotion.animation(for: .disclosure, reduceMotion: reduceMotion)))
                NavigationLink { DisplaySettingsView() } label: { Text("display.title") }
            } label: { Label("display.short_title", systemImage: "ellipsis.circle") }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { isAddingCategory = true } label: { Label("category.add", systemImage: "plus") }
        }
    }

    private func load() async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        loadRequestID = request
        let identity = loadIdentity
        let scope = scopeIdentity
        // The budget stays on screen while it recalculates after a save; a new
        // month or currency starts from empty.
        if presentedScope != scope { presentation = nil }
        guard let currency, !model.isJournalMutationInProgress,
              !model.isLifecycleMutationInProgress else { return }
        let result = await model.monthlyBudgetPresentation(asOf: date, currency: currency)
        guard !Task.isCancelled, loadRequestID == request, loadIdentity == identity else { return }
        if case let .unavailable(issue) = result, issue.isPending, presentation?.value != nil { return }
        presentation = result
        presentedIdentity = identity
        presentedScope = scope
    }
}

/// Derive the scope from the same period-specific hierarchy as the budget total.
/// A visited set also makes malformed cyclic input terminate deterministically.
enum BudgetSpendingScope {
    static func amount(for entry: JournalEntry, categoryIDs: Set<UUID>, currency: CurrencyCode) throws -> Money {
        var total = Decimal.zero
        for posting in entry.postings where categoryIDs.contains(posting.accountID)
            && posting.money.currency == currency {
            total = try CheckedDecimal.adding(total, posting.money.amount)
        }
        return try Money(total, currency: currency)
    }

    static func categoryIDs(rootID: UUID, nodes: [BudgetNode]) -> Set<UUID> {
        let children = Dictionary(grouping: nodes, by: \.parentID)
        var result: Set<UUID> = [rootID]
        var pending = [rootID]
        while let parent = pending.popLast() {
            for child in children[parent] ?? [] where result.insert(child.id).inserted {
                pending.append(child.id)
            }
        }
        return result
    }
}

struct BudgetSpendingHistoryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MoneyAmountPrivacy.storageKey)
    private var hidesAmounts = MoneyAmountPrivacy.defaultHidesAmounts
    @State private var presentation: DerivedValue<MonthlyBudgetPresentation>?
    @State private var isEditing = false
    let nodeID: UUID
    let date: Date
    let currency: CurrencyCode

    private var identity: String {
        "\(model.logicalBookRevision)-\(model.budgetNodesRevision)-"
            + "\(model.journalProjectionRevision)-\(model.isJournalMutationInProgress)-"
            + "\(model.isLifecycleMutationInProgress)"
    }

    var body: some View {
        let _ = hidesAmounts
        Group {
            if let presentation {
                switch presentation {
                case let .available(snapshot): content(snapshot)
                case let .unavailable(issue): DerivedValueUnavailableView(issue: issue, prominent: true)
                }
            } else {
                MoneyUpLoadingPlaceholder(title: "budget.loading")
            }
        }
        .task(id: identity) {
            guard !model.isJournalMutationInProgress, !model.isLifecycleMutationInProgress else { return }
            let requestedIdentity = identity
            let result = await model.monthlyBudgetPresentation(asOf: date, currency: currency)
            guard !Task.isCancelled, identity == requestedIdentity else { return }
            presentation = result
        }
        .environment(\.calendar, model.reportingCalendar)
        .environment(\.timeZone, model.reportingCalendar.timeZone)
    }

    @ViewBuilder
    private func content(_ snapshot: MonthlyBudgetPresentation) -> some View {
        if let progress = snapshot.progress.first(where: { $0.node.id == nodeID }),
           let interval = model.reportingCalendar.dateInterval(of: .month, for: date) {
            let categoryIDs = BudgetSpendingScope.categoryIDs(rootID: nodeID, nodes: snapshot.progress.map(\.node))
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Text(date, format: .dateTime.year().month()).font(.caption).foregroundStyle(.moneyUpSecondary)
                    LabeledContent("history.spent", maskingAmounts: formattedMoney(progress.spent))
                    if let remaining = progress.remaining {
                        LabeledContent("plan.total_left", maskingAmounts: formattedMoney(remaining))
                    } else {
                        Text("intelligence.budget.no_limit").foregroundStyle(.moneyUpSecondary)
                    }
                }.padding()
                HistoryView(preset: HistoryPreset(
                    categoryIDs: categoryIDs,
                    categoryPostingCurrency: currency, interval: interval
                ), allowsFiltering: false, title: progress.node.name)
                .id(categoryIDs)
            }
            .toolbar {
                if interval.end > model.currentDateForUserAction() {
                    ToolbarItem(placement: .primaryAction) {
                        Button("budget.edit") { isEditing = true }
                    }
                }
            }
            .sheet(isPresented: $isEditing) {
                BudgetEditorSheet(node: progress.node, asOf: date, currency: currency,
                    childAllocation: progress.childAllocation)
            }
        } else {
            MoneyUpStatePlaceholder(systemImage: "square.grid.2x2", tint: .secondary, title: "history.no_results")
        }
    }
}
