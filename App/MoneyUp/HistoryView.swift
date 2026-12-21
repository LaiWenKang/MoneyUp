import MoneyUpCore
import MoneyUpPersistence
import SwiftUI
import UIKit

struct HistoryPreset: Equatable {
    let accountID: UUID?
    let categoryIDs: Set<UUID>?
    let categoryPostingCurrency: CurrencyCode?
    let interval: DateInterval?

    init(
        accountID: UUID? = nil,
        categoryID: UUID? = nil,
        categoryIDs: Set<UUID>? = nil,
        categoryPostingCurrency: CurrencyCode? = nil,
        interval: DateInterval? = nil
    ) {
        self.accountID = accountID
        self.categoryIDs = categoryIDs ?? categoryID.map { Set([$0]) }
        self.categoryPostingCurrency = categoryPostingCurrency
        self.interval = interval
    }
}

extension HistoryKindFilter {
    var title: LocalizedStringKey {
        switch self {
        case .all: "history.filter.all"
        case .expense: "transaction.expense"
        case .income: "transaction.income"
        case .transfer: "transaction.transfer"
        case .refund: "transaction.refund"
        case .adjustment: "transaction.adjustment"
        }
    }
}

struct HistoryFilterDraft: Hashable {
    var kind: HistoryKindFilter = .all
    var accountID: UUID?
    var categoryIDs: Set<UUID>?
    var categoryPostingCurrency: CurrencyCode?
    var includesSubcategories = true
    var includesStartDate = false
    var startDate: Date
    var includesEndDate = false
    var endDate: Date
    var minimumAmountText = ""
    var maximumAmountText = ""

    init(
        now: Date = Date(),
        calendar: Calendar = Calendar(identifier: .gregorian),
        preset: HistoryPreset? = nil
    ) {
        startDate = calendar.dateInterval(of: .month, for: now)?.start ?? now
        endDate = now

        accountID = preset?.accountID
        categoryIDs = preset?.categoryIDs
        categoryPostingCurrency = preset?.categoryPostingCurrency
        includesSubcategories = preset == nil
        if let interval = preset?.interval {
            includesStartDate = true
            startDate = interval.start
            includesEndDate = true
            endDate = interval.end.addingTimeInterval(-1)
        }
    }

    var hasActiveFilters: Bool {
        kind != .all || accountID != nil || categoryIDs != nil || categoryPostingCurrency != nil
            || includesStartDate || includesEndDate
            || !minimumAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !maximumAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Date shortcuts own only the date predicates. Every other advanced
    /// predicate remains active and must keep the filter indicator visible.
    var hasNonDateAdvancedFilters: Bool {
        kind != .all || accountID != nil || categoryPostingCurrency != nil
            || !minimumAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !maximumAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func showsAdvancedFilterIndicator(quickRange: HistoryQuickRange?) -> Bool {
        categoryIDs != nil
            || hasNonDateAdvancedFilters
            || (quickRange == nil && (includesStartDate || includesEndDate))
    }

    func isValid(calendar: Calendar) -> Bool {
        hasValidAmountRange && hasValidDateRange(calendar: calendar)
    }

    var hasValidAmountRange: Bool {
        let minimumText = minimumAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
        let maximumText = maximumAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !minimumText.isEmpty, minimumAmount == nil { return false }
        if !maximumText.isEmpty, maximumAmount == nil { return false }
        if let minimumAmount, minimumAmount < .zero { return false }
        if let maximumAmount, maximumAmount < .zero { return false }
        if let minimumAmount, let maximumAmount, minimumAmount > maximumAmount {
            return false
        }
        return true
    }

    func hasValidDateRange(calendar: Calendar) -> Bool {
        if includesStartDate, includesEndDate,
           FinancialPeriodBoundary.startOfDay(containing: startDate, calendar: calendar)
            > FinancialPeriodBoundary.startOfDay(containing: endDate, calendar: calendar) {
            return false
        }
        return true
    }

    mutating func rebaseInactiveDates(
        now: Date = Date(),
        calendar: Calendar
    ) {
        if !includesStartDate {
            startDate = calendar.dateInterval(of: .month, for: now)?.start ?? now
        }
        if !includesEndDate { endDate = now }
    }

    private var minimumAmount: Decimal? {
        decimalAmount(from: minimumAmountText)
    }

    private var maximumAmount: Decimal? {
        decimalAmount(from: maximumAmountText)
    }

    func query(
        searchText: String,
        calendar: Calendar = Calendar(identifier: .gregorian),
        accounts: [LedgerAccount] = []
    ) -> HistoryQuery {
        let start = includesStartDate
            ? FinancialPeriodBoundary.startOfDay(
                containing: startDate,
                calendar: calendar
            )
            : nil
        let end = includesEndDate
            ? FinancialPeriodBoundary.endOfDayExclusive(
                containing: endDate,
                calendar: calendar
            )
            : nil
        return HistoryQuery(
            searchText: searchText,
            kind: kind,
            accountID: accountID,
            categoryIDs: includesSubcategories
                ? categoryIDs.map { HistoryCategoryScope.expanded($0, in: accounts) } : categoryIDs,
            categoryPostingCurrency: categoryPostingCurrency,
            startDate: start,
            endDateExclusive: end,
            minimumAmount: minimumAmount,
            maximumAmount: maximumAmount
        )
    }
}

private struct HistoryLoadIdentifier: Equatable {
    let searchText: String
    let filters: HistoryFilterDraft
    let refreshGeneration: Int
    let logicalBookRevision: UInt64
}

private struct HistoryPerformanceMeasurement {
    let id: UUID
    let loadIdentifier: HistoryLoadIdentifier
    let interval: MoneyUpPerformanceInterval?
}

struct HistoryDayGroup: Identifiable {
    let date: Date
    let entries: [JournalEntry]
    var id: Date { date }

    /// Pages accumulate while scrolling and grouping runs on every body pass,
    /// so entries group by their stored civil-day key (integer work) and each
    /// day, not each entry, resolves its date in the reporting calendar.
    static func grouped(_ entries: [JournalEntry], calendar: Calendar) -> [HistoryDayGroup] {
        var groups: [Date: [JournalEntry]] = [:]
        for sameDay in Dictionary(grouping: entries, by: \.originContext.dayKey).values {
            if let day = sameDay[0].originContext.attributedDate(in: calendar) {
                groups[calendar.startOfDay(for: day), default: []].append(contentsOf: sameDay)
            } else {
                for entry in sameDay {
                    groups[calendar.startOfDay(for: entry.occurredAt), default: []].append(entry)
                }
            }
        }
        return groups
            .map { HistoryDayGroup(date: $0.key, entries: $0.value) }
            .sorted { $0.date > $1.date }
    }
}

struct HistoryHotCategory: Equatable, Identifiable {
    let id: UUID
    let occurrenceCount: Int
    let mostRecentOccurrence: Date
}

/// Ranks categories from the bounded recent-activity cache, not feature-shaped
/// filters that are often empty. Frequency leads; recency and UUID provide
/// stable deterministic tie-breaks. One split entry counts once per category.
enum HistoryHotCategoryRanker {
    static func ranked(
        entries: some Sequence<JournalEntry>,
        accounts: some Sequence<LedgerAccount>,
        limit: Int = 5
    ) -> [HistoryHotCategory] {
        guard limit > 0 else { return [] }
        let eligibleIDs = Set(accounts.lazy.filter {
            !$0.isArchived
                && $0.systemRole == nil
                && ($0.kind == .expense || $0.kind == .income)
        }.map(\.id))
        var counts: [UUID: Int] = [:]
        var recency: [UUID: Date] = [:]

        for entry in entries {
            let categoryIDs = Set(entry.postings.lazy.compactMap { posting in
                eligibleIDs.contains(posting.accountID) ? posting.accountID : nil
            })
            for categoryID in categoryIDs {
                counts[categoryID, default: 0] += 1
                recency[categoryID] = max(
                    recency[categoryID] ?? .distantPast,
                    entry.occurredAt
                )
            }
        }

        return counts.map { categoryID, count in
            HistoryHotCategory(
                id: categoryID,
                occurrenceCount: count,
                mostRecentOccurrence: recency[categoryID] ?? .distantPast
            )
        }
        .sorted { lhs, rhs in
            if lhs.occurrenceCount != rhs.occurrenceCount {
                return lhs.occurrenceCount > rhs.occurrenceCount
            }
            if lhs.mostRecentOccurrence != rhs.mostRecentOccurrence {
                return lhs.mostRecentOccurrence > rhs.mostRecentOccurrence
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        .prefix(limit)
        .map { $0 }
    }
}

enum HistoryCategoryFilterState: Equatable {
    case all
    case category(UUID)
    case group(Int)

    init(categoryIDs: Set<UUID>?) {
        guard let categoryIDs else {
            self = .all
            return
        }
        if categoryIDs.count == 1, let categoryID = categoryIDs.first {
            self = .category(categoryID)
        } else {
            self = .group(categoryIDs.count)
        }
    }
}

struct HistoryView: View {
    private enum InitialPageOutcome: Sendable {
        case available(AppModel.HistoryPageResult)
        case unavailable(String)
        case cancelled
    }

    private enum SummaryOutcome: Sendable {
        case available(HistorySummary)
        case unavailable(String)
        case cancelled
    }

    @Environment(AppModel.self) private var model
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    @Environment(\.appReportingSnapshot) private var sharedReportingSnapshot
    @AppStorage(MoneyAmountPrivacy.storageKey)
    private var hidesAmounts = MoneyAmountPrivacy.defaultHidesAmounts
    @State private var searchText = ""
    @State private var searchExpanded = false
    @State private var appliedSearchText = ""
    @State private var filters: HistoryFilterDraft
    @State private var showingFilters = false
    @State private var selectedEntry: JournalEntry?
    @Namespace private var entryZoom
    @State private var entryPendingDeletion: JournalEntry?
    @State private var errorMessage: String?
    @State private var loadedEntries: [JournalEntry] = []
    @State private var attachmentMatchesByEntryID:
        [UUID: ReceiptAttachmentSearchMatch] = [:]
    @State private var summary: HistorySummary?
    @State private var nextCursor: JournalEntryPageCursor?
    @State private var isLoadingPage = false
    @State private var initialPageErrorMessage: String?
    @State private var summaryErrorMessage: String?
    @State private var paginationErrorMessage: String?
    @State private var refreshGeneration = 0
    /// The query and book revision the rows on screen came from.
    @State private var shownIdentifier: HistoryLoadIdentifier?
    @State private var shownRevision: UInt64?
    @State private var didInitializeReportingDates = false
    @State private var isInitialHistoryLoadInProgress = false
    @State private var pendingPaginationAfterInitialLoad = false
    @State private var initialHistoryPerformanceMeasurement:
        HistoryPerformanceMeasurement?
    @State private var paginationPerformanceMeasurement:
        HistoryPerformanceMeasurement?
    @State private var quickRange: HistoryQuickRange?
    /// The rolling range a search widened to All; restored when it clears.
    @State private var rangeBeforeSearch: HistoryQuickRange?
    @State private var lastAppliedRollingDay: ReportingDayIdentity?
    let allowsFiltering: Bool
    let title: String?
    let returnOrigin: HistoryReturnOrigin?
    let onReturnToOrigin: @MainActor () -> Void
    let onOpenLog: (@MainActor () -> Void)?

    init(
        preset: HistoryPreset? = nil,
        allowsFiltering: Bool = true,
        title: String? = nil,
        returnOrigin: HistoryReturnOrigin? = nil,
        onReturnToOrigin: @escaping @MainActor () -> Void = {},
        onOpenLog: (@MainActor () -> Void)? = nil
    ) {
        self.onOpenLog = onOpenLog
        _filters = State(initialValue: HistoryFilterDraft(preset: preset))
        _quickRange = State(initialValue: preset == nil ? .today : nil)
        self.allowsFiltering = allowsFiltering
        self.title = title
        self.returnOrigin = returnOrigin
        self.onReturnToOrigin = onReturnToOrigin
    }

    private var query: HistoryQuery {
        filters.query(
            searchText: appliedSearchText,
            calendar: model.reportingCalendar,
            accounts: model.accounts
        )
    }

    private var loadIdentifier: HistoryLoadIdentifier {
        HistoryLoadIdentifier(
            searchText: appliedSearchText,
            filters: filters,
            refreshGeneration: refreshGeneration,
            logicalBookRevision: model.logicalBookRevision
        )
    }

    private var hasAdvancedFilters: Bool {
        filters.showsAdvancedFilterIndicator(quickRange: quickRange)
    }

    private var hotCategories: [HistoryHotCategory] {
        HistoryHotCategoryRanker.ranked(
            entries: model.entries,
            accounts: model.accounts
        )
    }

    private var categoryFilterValue: String {
        switch HistoryCategoryFilterState(categoryIDs: filters.categoryIDs) {
        case .all:
            AppLocalization.string("history.filter.any_category")
        case let .category(categoryID):
            model.categoryPathName(for: categoryID)
        case let .group(count):
            String(
                format: AppLocalization.string("history.filter.category_count"),
                count
            )
        }
    }

    private var reportingSnapshot: AppReportingSnapshot {
        sharedReportingSnapshot
            ?? AppReportingSnapshot(
                instant: model.currentDateForUserAction(),
                calendar: model.reportingCalendar
            )
    }

    private var reportingDayIdentity: ReportingDayIdentity {
        reportingSnapshot.reportingDayIdentity
    }

    private var isShowingStaleRows: Bool {
        !model.journalRecentEntriesAreCurrent || shownIdentifier != loadIdentifier
    }

    private var dayGroups: [HistoryDayGroup] {
        HistoryDayGroup.grouped(loadedEntries, calendar: model.reportingCalendar)
    }

    /// Nothing in the chosen dates, with no search or other filter narrowing them.
    private var isQuietPeriod: Bool {
        appliedSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !filters.hasNonDateAdvancedFilters
            && filters.categoryIDs == nil
            && quickRange != .all
    }

    private var unavailableTitle: LocalizedStringKey {
        !model.hasJournalEntries
            ? "history.empty" : "history.no_results"
    }

    private var unavailableDetail: LocalizedStringKey {
        !model.hasJournalEntries
            ? "history.empty_detail" : "history.no_results_detail"
    }

    var body: some View {
        let _ = hidesAmounts
        return List {
            if allowsFiltering {
            Section {
                HistoryScopeHeader {
                    HistoryScopeSelector(selection: $quickRange)
                } actions: {
                    filterChips
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                if filters.categoryIDs != nil {
                    LabeledContent("history.filter.category", value: categoryFilterValue)
                        .font(.footnote)
                        .foregroundStyle(.moneyUpSecondary)
                        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            }
                if !model.journalRecentEntriesAreCurrent, let issue = model.journalDerivedRefreshIssue {
                    Section {
                        DerivedValueUnavailableView(issue: issue)
                            .padding(.vertical, 8)
                        Button("action.retry") {
                            model.retryUnavailableJournalProjection()
                        }
                    }
                } else {
                    Section {
                        if let summary {
                            HistorySummaryView(summary: summary)
                        } else if let summaryErrorMessage {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(
                                    "history.summary_unavailable",
                                    systemImage: "exclamationmark.circle"
                                )
                                .font(.subheadline.weight(.semibold))
                                Text(summaryErrorMessage)
                                    .font(.caption)
                                    .foregroundStyle(.moneyUpSecondary)
                                Button("action.retry") {
                                    refreshGeneration &+= 1
                                }
                            }
                            .accessibilityElement(children: .contain)
                        } else {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("history.loading_summary")
                                    .foregroundStyle(.moneyUpSecondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }

                    if dayGroups.isEmpty {
                        if let initialPageErrorMessage {
                            MoneyUpStatePlaceholder(
                                systemImage: "exclamationmark.triangle.fill",
                                tint: .moneyUpWarning,
                                title: Text("history.entries_unavailable"),
                                detail: Text(initialPageErrorMessage)
                            ) {
                                Button("action.retry") {
                                    refreshGeneration &+= 1
                                }
                                .buttonStyle(.bordered)
                            }
                            .listRowBackground(Color.clear)
                        } else if isInitialHistoryLoadInProgress {
                            MoneyUpLoadingPlaceholder(title: "history.loading", showsTransactionRows: true)
                                .listRowBackground(Color.clear)
                        } else if !model.hasJournalEntries {
                            MoneyUpStatePlaceholder(
                                systemImage: "clock.arrow.circlepath",
                                title: unavailableTitle,
                                detail: unavailableDetail,
                                illustration: "MoneyUpMoneyWorld"
                            ) {
                                if let onOpenLog {
                                    Button { onOpenLog() } label: {
                                        Label("dashboard.log_first", systemImage: "plus.circle.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.moneyUpAction)
                                }
                            }
                            .listRowBackground(Color.clear)
                        } else if isQuietPeriod {
                            MoneyUpStatePlaceholder(
                                systemImage: "calendar",
                                tint: .secondary,
                                title: Text("history.quiet_period"),
                                detail: Text("history.quiet_period_detail")
                            ) {
                                Button("history.show_all") { quickRange = .all }
                                    .buttonStyle(.bordered)
                            }
                            .listRowBackground(Color.clear)
                        } else {
                            MoneyUpStatePlaceholder(
                                systemImage: "line.3.horizontal.decrease.circle",
                                tint: .secondary,
                                title: Text(unavailableTitle),
                                detail: Text(unavailableDetail)
                            ) {
                                if !appliedSearchText.isEmpty, quickRange != .all {
                                    Button("history.search_all_dates") { quickRange = .all }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.moneyUpAction)
                                }
                                // An account or budget drill-in owns its scope;
                                // only a search typed here is the person's to clear.
                                if allowsFiltering {
                                    Button("history.clear_filters") { clearHistoryFilters() }
                                        .buttonStyle(.bordered)
                                } else if !searchText.isEmpty {
                                    Button("history.clear_search") { searchText = "" }
                                        .buttonStyle(.bordered)
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        ForEach(dayGroups) { group in
                            Section {
                                ForEach(group.entries) { entry in
                                    Button {
                                        selectedEntry = entry
                                    } label: {
                                        TransactionRow(
                                            entry: entry,
                                            searchMatchLabel: attachmentMatchLabel(
                                                attachmentMatchesByEntryID[entry.id]
                                            ),
                                            budgetCategoryIDs: allowsFiltering ? nil : filters.categoryIDs,
                                            budgetCurrency: allowsFiltering ? nil : filters.categoryPostingCurrency,
                                            listedDay: group.date
                                        )
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .matchedTransitionSource(id: entry.id, in: entryZoom)
                                    .contextMenu {
                                        TransactionPreparationActions(entry: entry)
                                    } preview: {
                                        TransactionContextPreview(entry: entry)
                                    }
                                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                        TransactionPreparationActions(entry: entry)
                                    }
                                    .onAppear {
                                        guard entry.id == loadedEntries.last?.id else {
                                            return
                                        }
                                        requestNextPageWhenReady()
                                    }
                                    .swipeActions(edge: .trailing) {
                                        if !model.isProtectedJournalEntry(entry) {
                                            Button(role: .destructive) {
                                                entryPendingDeletion = entry
                                            } label: {
                                                Label("action.delete", systemImage: "trash")
                                            }
                                        }
                                    }
                                }
                            } header: {
                                // Groups are reporting-zone days; the device zone
                                // would name the previous day west of it.
                                Text(group.date.formattedForReporting(
                                    .dateTime.weekday(.wide).month().day().year(),
                                    calendar: model.reportingCalendar
                                ))
                            }
                        }
                        .modifier(MoneyUpStaleContent(isStale: isShowingStaleRows))

                        if isLoadingPage {
                            Section {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text("history.loading")
                                        .foregroundStyle(.moneyUpSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                                .accessibilityElement(children: .combine)
                            }
                        } else if let paginationErrorMessage {
                            Section {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(
                                        "history.page_unavailable",
                                        systemImage: "exclamationmark.circle"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    Text(paginationErrorMessage)
                                        .font(.caption)
                                        .foregroundStyle(.moneyUpSecondary)
                                    Button("action.retry") {
                                        Task { await loadNextPage() }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .contentMargins(.top, 8, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background { MoneyUpBackdrop() }
            .navigationTitle(title ?? AppLocalization.string("tab.history"))
            .moneyUpNavigationSurface()
            .searchable(
                text: $searchText,
                isPresented: $searchExpanded,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "history.search"
            )
            .onAppear {
                let snapshot = reportingSnapshot
                if !didInitializeReportingDates {
                    didInitializeReportingDates = true
                    filters.rebaseInactiveDates(
                        now: snapshot.instant,
                        calendar: snapshot.calendar
                    )
                }
                refreshRollingQuickRangeIfNeeded(snapshot: snapshot)
            }
            .onChange(of: quickRange) { _, range in
                guard let range else {
                    lastAppliedRollingDay = nil
                    return
                }
                applyQuickRange(range, snapshot: reportingSnapshot)
            }
            .onChange(of: reportingDayIdentity) { _, _ in
                refreshRollingQuickRangeIfNeeded(snapshot: reportingSnapshot)
            }
            .task(id: searchText) {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    guard appliedSearchText != searchText else { return }
                    let scope = HistorySearchScopePolicy.applying(
                        search: searchText,
                        after: appliedSearchText,
                        to: .init(range: quickRange, rangeBeforeSearch: rangeBeforeSearch)
                    )
                    rangeBeforeSearch = scope.rangeBeforeSearch
                    if let range = scope.range, range != quickRange {
                        quickRange = range
                        applyQuickRange(range, snapshot: reportingSnapshot)
                    }
                    appliedSearchText = searchText
                } catch {
                    // A newer keystroke superseded this search.
                }
            }
            .task(id: loadIdentifier) {
                await reloadHistory()
            }
            .onChange(of: model.journalRecentEntriesAreCurrent) { _, isCurrent in
                // Rows stay on screen (not tappable) until the reload replaces them.
                nextCursor = nil
                isLoadingPage = false
                initialPageErrorMessage = nil
                summaryErrorMessage = nil
                paginationErrorMessage = nil
                finishInitialHistoryMeasurement(outcome: .cancelled)
                finishPaginationMeasurement(outcome: .cancelled)
                isInitialHistoryLoadInProgress = false
                pendingPaginationAfterInitialLoad = false
                if isCurrent { refreshGeneration &+= 1 }
            }
            .onDisappear {
                finishInitialHistoryMeasurement(outcome: .cancelled)
                finishPaginationMeasurement(outcome: .cancelled)
            }
            .onChange(of: model.logicalBookRevision) { _, _ in
                shownIdentifier = nil
                loadedEntries = []
                attachmentMatchesByEntryID = [:]
                nextCursor = nil
                summary = nil
                isLoadingPage = false
                initialPageErrorMessage = nil
                summaryErrorMessage = nil
                paginationErrorMessage = nil
                selectedEntry = nil
                finishInitialHistoryMeasurement(outcome: .cancelled)
                finishPaginationMeasurement(outcome: .cancelled)
                isInitialHistoryLoadInProgress = false
                pendingPaginationAfterInitialLoad = false
            }
            .toolbar {
                if let returnOrigin {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            onReturnToOrigin()
                        } label: {
                            Label(
                                returnOrigin.backTitle,
                                systemImage: "chevron.backward"
                            )
                            .labelStyle(.titleAndIcon)
                        }
                        .accessibilityLabel(returnOrigin.backTitle)
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    MoneyUpAmountPrivacyButton()

                }
            }
            .sheet(isPresented: $showingFilters) {
                HistoryFilterSheet(
                    filters: filters,
                    accounts: model.accounts.filter {
                        ($0.kind == .asset || $0.kind == .liability)
                            && $0.systemRole == nil
                    },
                    categories: model.accounts.filter {
                        $0.kind == .expense || $0.kind == .income
                    },
                    calendar: model.reportingCalendar
                ) { updatedFilters in
                    guard filters != updatedFilters else { return }
                    let range = HistoryFilterScopePolicy.range(
                        afterApplying: updatedFilters, over: filters,
                        selected: quickRange, calendar: model.reportingCalendar
                    )
                    filters = updatedFilters
                    quickRange = range
                }
            }
            .sheet(item: $selectedEntry, onDismiss: {
                if model.journalProjectionRevision != shownRevision { refreshGeneration &+= 1 }
            }) { entry in
                TransactionEditView(entry: entry)
                    .modifier(TransactionOpenTransition(
                        id: entry.id, namespace: entryZoom, reducesMotion: reduceMotion
                    ))
            }
            .confirmationDialog(
                "transaction.delete_title",
                isPresented: Binding(
                    get: { entryPendingDeletion != nil },
                    set: { if !$0 { entryPendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: entryPendingDeletion
            ) { entry in
                Button("action.delete", role: .destructive) {
                    entryPendingDeletion = nil
                    Task { await delete(entry) }
                }
                Button("action.cancel", role: .cancel) {}
            } message: { entry in
                TransactionDeleteConfirmation.detail(for: entry.id, in: model)
            }
            .moneyUpOperationErrorAlert(message: $errorMessage)
            .environment(\.calendar, model.reportingCalendar)
            .environment(\.timeZone, model.reportingCalendar.timeZone)
    }
}

extension HistoryView {
    /// Filter and clear live on the scope row as glyph chips. The count badge
    /// says how many filters are active; the clear chip exists only when
    /// there is something to clear.
    private var filterChips: some View {
        let activeCount = filters.advancedFilterCount(quickRange: quickRange)
        let canClear = HistoryFilterScopePolicy.canClear(filters: filters, range: quickRange, searchText: searchText)
        return HStack(spacing: 6) {
            Button { showingFilters = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: activeCount == 0
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    if activeCount > 0 {
                        Text(activeCount.formatted()).font(.caption.bold().monospacedDigit())
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(MoneyUpPressableButtonStyle())
            .accessibilityLabel(Text(activeCount == 0
                ? AppLocalization.string("history.filter_short")
                : String(format: AppLocalization.string("history.filter_count"), activeCount)))
            .accessibilityIdentifier("history-filter")
            if canClear {
                Button { clearHistoryFilters() } label: {
                    Image(systemName: "xmark.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MoneyUpPressableButtonStyle())
                .accessibilityLabel("history.clear_filters")
                .accessibilityIdentifier("history-clear-filters")
            }
        }
        .font(.body)
        .foregroundStyle(.tint)
    }

    private func filterActions(horizontal: Bool) -> some View {
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        return layout {
            Button { showingFilters = true } label: {
                Label {
                    Text(filters.advancedFilterCount(quickRange: quickRange) == 0
                        ? AppLocalization.string("history.filter_short")
                        : String(format: AppLocalization.string("history.filter_count"), filters.advancedFilterCount(quickRange: quickRange)))
                } icon: { Image(systemName: "line.3.horizontal.decrease.circle") }
            }
            .labelStyle(.titleAndIcon)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 44)
            if horizontal { Spacer(minLength: 8) }
            Button("history.clear_filters") { clearHistoryFilters() }
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: 44)
                .disabled(!HistoryFilterScopePolicy.canClear(filters: filters, range: quickRange, searchText: searchText))
        }
        .buttonStyle(.borderless)
    }

    private func clearHistoryFilters() {
        let snapshot = reportingSnapshot
        let range = HistoryFilterScopePolicy.rangeAfterClearing(range: quickRange, rangeBeforeSearch: rangeBeforeSearch)
        filters = HistoryFilterDraft(now: snapshot.instant, calendar: snapshot.calendar)
        rangeBeforeSearch = nil
        searchText = ""
        appliedSearchText = ""
        // An unchanged range fires no onChange, so its dates are applied here.
        quickRange = range
        applyQuickRange(range, snapshot: snapshot)
    }

    private func setCategoryFilter(_ categoryIDs: Set<UUID>?) {
        withAnimation(
            MoneyUpMotion.animation(
                for: .selection,
                reduceMotion: reduceMotion
            )
        ) {
            filters.categoryIDs = categoryIDs
            filters.categoryPostingCurrency = nil
            filters.includesSubcategories = true
        }
    }

    private func refreshRollingQuickRangeIfNeeded(
        snapshot: AppReportingSnapshot
    ) {
        guard HistoryRollingRangeRefreshPolicy.shouldReapply(
            range: quickRange,
            lastAppliedDay: lastAppliedRollingDay,
            currentDay: snapshot.reportingDayIdentity
        ), let quickRange else { return }
        applyQuickRange(quickRange, snapshot: snapshot)
    }

    private func applyQuickRange(
        _ range: HistoryQuickRange,
        snapshot: AppReportingSnapshot
    ) {
        filters.applyQuickRange(
            range,
            asOf: snapshot.instant,
            calendar: snapshot.calendar
        )
        lastAppliedRollingDay = range.isRolling
            ? snapshot.reportingDayIdentity
            : nil
    }

    private func delete(_ entry: JournalEntry) async {
        do {
            try await model.deleteEntry(id: entry.id)
            refreshGeneration &+= 1
        } catch {
            errorMessage = safeUserMessage(for: error, context: .save)
        }
    }

    private func attachmentMatchLabel(
        _ match: ReceiptAttachmentSearchMatch?
    ) -> String? {
        guard let match else { return nil }
        let fallbackKey = match.mediaType == .pdf
            ? "evidence.pdf" : "evidence.photo"
        let name = match.displayName ?? AppLocalization.string(fallbackKey)
        return String(
            format: AppLocalization.string("history.found_in_attachment"),
            name
        )
    }

    @MainActor
    private func reloadHistory() async {
        guard model.journalRecentEntriesAreCurrent else {
            nextCursor = nil
            isLoadingPage = false
            isInitialHistoryLoadInProgress = false
            initialPageErrorMessage = nil
            summaryErrorMessage = nil
            paginationErrorMessage = nil
            return
        }
        let expectedIdentifier = loadIdentifier
        let revision = model.journalProjectionRevision
        // Returning to the tab with nothing changed keeps rows, totals and scroll.
        if shownIdentifier == expectedIdentifier, shownRevision == revision, summary != nil,
           initialPageErrorMessage == nil, summaryErrorMessage == nil { return }
        let performanceMeasurementID = beginInitialHistoryMeasurement(
            loadIdentifier: expectedIdentifier
        )
        var performanceOutcome = MoneyUpPerformanceOutcome.cancelled
        defer {
            finishInitialHistoryMeasurement(
                id: performanceMeasurementID,
                loadIdentifier: expectedIdentifier,
                outcome: performanceOutcome
            )
            completeInitialHistoryLoadIfCurrent(
                expectedIdentifier,
                outcome: performanceOutcome
            )
        }
        let querySnapshot = query
        // Rows stay until the new page replaces them; totals stay for a refresh
        // of the same query and give way when the query itself changed.
        if shownIdentifier?.searchText != expectedIdentifier.searchText
            || shownIdentifier?.filters != expectedIdentifier.filters { summary = nil }
        nextCursor = nil
        initialPageErrorMessage = nil
        summaryErrorMessage = nil
        paginationErrorMessage = nil

        // The page goes first: the totals scan shares the store and must not delay it.
        let resolvedPage = await initialPageOutcome(query: querySnapshot)

        guard model.journalRecentEntriesAreCurrent,
              !Task.isCancelled,
              loadIdentifier == expectedIdentifier else { return }
        var didFail = false

        switch resolvedPage {
        case let .available(page):
            loadedEntries = page.entries
            nextCursor = page.nextCursor
            attachmentMatchesByEntryID = page.attachmentMatchesByEntryID
            shownIdentifier = expectedIdentifier
            shownRevision = revision
        case let .unavailable(message):
            initialPageErrorMessage = message
            loadedEntries = []
            shownIdentifier = nil
            didFail = true
        case .cancelled:
            return
        }

        let resolvedSummary = await summaryOutcome(query: querySnapshot, complete: !didFail && nextCursor == nil ? loadedEntries : nil)
        guard model.journalRecentEntriesAreCurrent,
              !Task.isCancelled,
              loadIdentifier == expectedIdentifier else { return }
        switch resolvedSummary {
        case let .available(resolvedSummary):
            summary = resolvedSummary
        case let .unavailable(message):
            summaryErrorMessage = message
            didFail = true
        case .cancelled:
            return
        }
        // Both result states now belong to this exact load generation. The
        // interval ends at their SwiftUI state-publication boundary, not pixels.
        performanceOutcome = didFail ? .failure : .success
    }

    @MainActor
    private func beginInitialHistoryMeasurement(
        loadIdentifier: HistoryLoadIdentifier
    ) -> UUID {
        finishInitialHistoryMeasurement(outcome: .cancelled)
        finishPaginationMeasurement(outcome: .cancelled)
        let id = UUID()
        initialHistoryPerformanceMeasurement = HistoryPerformanceMeasurement(
            id: id,
            loadIdentifier: loadIdentifier,
            interval: MoneyUpPerformanceSignposts.begin(.historyQueryToContent)
        )
        isInitialHistoryLoadInProgress = true
        isLoadingPage = false
        pendingPaginationAfterInitialLoad = false
        return id
    }

    @MainActor
    private func finishInitialHistoryMeasurement(
        id: UUID? = nil,
        loadIdentifier: HistoryLoadIdentifier? = nil,
        outcome: MoneyUpPerformanceOutcome
    ) {
        guard let measurement = initialHistoryPerformanceMeasurement,
              id == nil || measurement.id == id,
              loadIdentifier == nil
                || measurement.loadIdentifier == loadIdentifier else { return }
        initialHistoryPerformanceMeasurement = nil
        MoneyUpPerformanceSignposts.end(
            measurement.interval,
            outcome: outcome
        )
    }

    @MainActor
    private func completeInitialHistoryLoadIfCurrent(
        _ expectedIdentifier: HistoryLoadIdentifier,
        outcome: MoneyUpPerformanceOutcome
    ) {
        guard loadIdentifier == expectedIdentifier else { return }
        isInitialHistoryLoadInProgress = false
        guard outcome != .cancelled,
              pendingPaginationAfterInitialLoad else { return }
        pendingPaginationAfterInitialLoad = false
        Task { await loadNextPage() }
    }

    @MainActor
    private func initialPageOutcome(query: HistoryQuery) async -> InitialPageOutcome {
        // A refresh of the same list (an edit or a delete) reads as deep as the person had scrolled.
        let isSameList = shownIdentifier?.searchText == loadIdentifier.searchText
            && shownIdentifier?.filters == loadIdentifier.filters
        do {
            return .available(try await model.historyPage(
                query: query, coveringAtLeast: isSameList ? loadedEntries.count : 0
            ))
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .unavailable(safeUserMessage(for: error, context: .read))
        }
    }

    @MainActor
    private func summaryOutcome(query: HistoryQuery, complete: [JournalEntry]?) async -> SummaryOutcome {
        do {
            return .available(try await model.historySummary(query: query, completeEntries: complete))
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .unavailable(safeUserMessage(for: error, context: .read))
        }
    }

    @MainActor
    private func loadNextPage() async {
        guard !isInitialHistoryLoadInProgress,
              !isLoadingPage,
              let cursor = nextCursor else { return }
        let expectedIdentifier = loadIdentifier
        let performanceMeasurementID = beginPaginationMeasurement(
            loadIdentifier: expectedIdentifier
        )
        var performanceOutcome = MoneyUpPerformanceOutcome.cancelled
        defer {
            finishPaginationMeasurement(
                id: performanceMeasurementID,
                loadIdentifier: expectedIdentifier,
                outcome: performanceOutcome
            )
        }
        let querySnapshot = query
        isLoadingPage = true
        paginationErrorMessage = nil
        do {
            let page = try await model.historyPage(
                query: querySnapshot,
                after: cursor
            )
            try Task.checkCancellation()
            guard model.journalRecentEntriesAreCurrent,
                  loadIdentifier == expectedIdentifier else { return }
            let knownIDs = Set(loadedEntries.map(\.id))
            loadedEntries.append(contentsOf: page.entries.filter {
                !knownIDs.contains($0.id)
            })
            attachmentMatchesByEntryID.merge(
                page.attachmentMatchesByEntryID,
                uniquingKeysWith: { current, _ in current }
            )
            nextCursor = page.nextCursor
            isLoadingPage = false
            // Appended rows and cursor now share one generation-owned state
            // publication. This later-page name is distinct from initial query.
            performanceOutcome = .success
        } catch is CancellationError {
            if model.journalRecentEntriesAreCurrent,
               loadIdentifier == expectedIdentifier { isLoadingPage = false }
        } catch {
            if model.journalRecentEntriesAreCurrent,
               loadIdentifier == expectedIdentifier {
                isLoadingPage = false
                paginationErrorMessage = safeUserMessage(for: error, context: .read)
                performanceOutcome = .failure
            }
        }
    }

    @MainActor
    private func beginPaginationMeasurement(
        loadIdentifier: HistoryLoadIdentifier
    ) -> UUID {
        finishPaginationMeasurement(outcome: .cancelled)
        let id = UUID()
        paginationPerformanceMeasurement = HistoryPerformanceMeasurement(
            id: id,
            loadIdentifier: loadIdentifier,
            interval: MoneyUpPerformanceSignposts.begin(.historyPageToContent)
        )
        return id
    }

    @MainActor
    private func finishPaginationMeasurement(
        id: UUID? = nil,
        loadIdentifier: HistoryLoadIdentifier? = nil,
        outcome: MoneyUpPerformanceOutcome
    ) {
        guard let measurement = paginationPerformanceMeasurement,
              id == nil || measurement.id == id,
              loadIdentifier == nil
                || measurement.loadIdentifier == loadIdentifier else { return }
        paginationPerformanceMeasurement = nil
        MoneyUpPerformanceSignposts.end(
            measurement.interval,
            outcome: outcome
        )
    }

    @MainActor
    private func requestNextPageWhenReady() {
        guard nextCursor != nil else { return }
        guard !isInitialHistoryLoadInProgress else {
            pendingPaginationAfterInitialLoad = true
            return
        }
        Task { await loadNextPage() }
    }
}
