import Charts
import MoneyUpCore
import SwiftUI

extension DashboardView {
    /// Today answers one question: what is left, in the categories this person
    /// steers by. Anything another tab already owns — the transaction list,
    /// the account list, the static privacy explainer — is deliberately not
    /// repeated here.
    var body: some View {
        let _ = hidesAmounts
        return NavigationStack {
            ScrollView {
                LazyVStack(spacing: 16) {
                    TodayPeriodContextView(
                        reportingDate: reportingDate,
                        reportingCalendar: reportingSnapshot.calendar
                    )
                    headline
                    DailyPaydayCard(snapshot: reportingSnapshot)
                    upcomingCard
                    IntelligenceSummaryLink()
                    if !dynamicTypeSize.isAccessibilitySize {
                        spendingReviewLink
                    }
                    if model.displayPreferences.showsTodayTrend { insightsCard }
                    if showsPositionCard { positionCard }
                    monthlyBudgetCard
                    if !model.pinnedBudgetNodes.isEmpty,
                       model.displayPreferences.showsDailyGuidance { safeToSpendSummary }
                    firstRunCard
                }
                .padding()
            }
            .background { MoneyUpBackdrop() }
            .navigationTitle("tab.today")
            .moneyUpNavigationSurface()
            .sheet(isPresented: $isShowingFlexibleTodayBreakdown) {
                if case let .available(.available(breakdown)) = model.flexibleTodayResult(
                    asOf: reportingDate
                ) {
                    FlexibleTodayBreakdownSheet(breakdown: breakdown)
                }
            }
            .toolbar {
                if dynamicTypeSize.isAccessibilitySize {
                    ToolbarItem(placement: .topBarLeading) {
                        spendingReviewLink
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    MoneyUpAmountPrivacyButton()
                    NavigationLink {
                        AppSettingsView()
                    } label: {
                        Label("settings.title", systemImage: "gearshape")
                    }
                }
            }
        }
        // Anchored outside the stack so it never competes with the Today
        // arithmetic sheet presented from within it.
        .sheet(isPresented: $isEditingPins) {
            PinnedBudgetEditorSheet()
        }
        .sheet(isPresented: $isSettingUpBudget) {
            StarterBudgetSetupSheet()
        }
        .environment(\.calendar, reportingSnapshot.calendar)
        .environment(\.timeZone, reportingSnapshot.calendar.timeZone)
        .background {
            if scenePhase == .active,
               !model.requiresAuthenticationPrivacyCover,
               model.state == .ready {
                // `onAppear` is an honest SwiftUI hierarchy-publication proxy.
                // It deliberately does not claim that Core Animation presented
                // a pixel; physical Instruments collection owns that distinction.
                Color.clear
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                    .onAppear {
                        model.finishUnlockToFirstUsefulContentMeasurement(
                            outcome: .success
                        )
                    }
            }
        }
    }

    /// At accessibility sizes the calendar button stays within reach in
    /// the navigation bar. The full title remains its VoiceOver label.
    private var spendingReviewLink: some View {
        NavigationLink {
            SpendingReviewView()
        } label: {
            if dynamicTypeSize.isAccessibilitySize {
                Label("review.title", systemImage: "calendar.badge.clock")
                    .labelStyle(.iconOnly)
            } else {
                MoneyUpCard {
                    HStack {
                        Label("review.title", systemImage: "calendar.badge.clock")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityLabel("review.title")
        .accessibilityIdentifier("today-spending-review")
    }

    /// Pinned categories lead once the user has chosen any; until then the
    /// whole-book discretionary figure keeps the top of the screen so a new
    /// book is not a blank board.
    @ViewBuilder
    var headline: some View {
        if isFirstRun {
            TodayFirstRunChecklist(
                hasTransactions: model.hasJournalEntries,
                hasBudget: hasBudgetLimit,
                onOpenLog: onOpenLog,
                onOpenPlan: { isSettingUpBudget = true }
            )
            // With no limit yet the checklist owns the "set a budget" step;
            // the hero and board would only repeat it.
            if hasBudgetLimit {
                if !model.pinnedBudgetNodes.isEmpty { pinnedRemainingHero }
                pinnedBoard
            }
        } else if model.pinnedBudgetNodes.isEmpty {
            if model.displayPreferences.showsDailyGuidance { safeToSpendHero }
            pinnedBoard
        } else {
            pinnedRemainingHero
            pinnedBoard
        }
    }

    var pinnedBoard: some View {
        PinnedBudgetBoard(
            reportingDate: reportingDate,
            monthElapsed: monthElapsed,
            onOpenPlan: onOpenPlan,
            isEditingPins: $isEditingPins
        )
    }

    /// Net cash is the figure people actually read; how it decomposes into
    /// cash, debt, and other currencies is a check, not a headline.
    var positionCard: some View {
        MoneyUpDisclosureCard(
            section: .todayPosition,
            systemImage: "scale.3d",
            title: "dashboard.position_title"
        ) {
            positionSummary
        } detail: {
            positionDetail
        }
    }

    /// A card's figure with its orbit beside it; at accessibility sizes the
    /// orbit moves below, so the figure has the whole width and stays whole.
    var figureAndOrbitLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    /// How far a card's figure may shrink before it would be cut; at
    /// accessibility sizes even the floor is larger than body text.
    var figureScaleFloor: CGFloat { dynamicTypeSize.isAccessibilitySize ? 0.4 : 0.5 }

    @ViewBuilder
    private var positionSummary: some View {
        switch cashDebtPosition {
        case let .available(position):
            figureAndOrbitLayout {
                Text(maskingAmounts: formattedMoney(position.netCash))
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(figureScaleFloor)
                MoneyUpPositionOrbit(
                    cashAmount: position.cash.amount,
                    debtAmount: position.debt.amount
                )
            }
        case .unavailable:
            Text(verbatim: "—")
                .font(.title3.monospacedDigit().weight(.semibold))
        }
    }

    @ViewBuilder
    private var positionDetail: some View {
        switch cashDebtPosition {
        case let .available(position):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    cashFigure(position)
                    debtFigure(position)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    cashFigure(position)
                    debtFigure(position)
                }
            }
            MoneyUpPositionDiagram(
                cashAmount: position.cash.amount,
                debtAmount: position.debt.amount
            )
        case let .unavailable(issue):
            DerivedValueUnavailableView(issue: issue, prominent: true)
        }
        otherCurrencies
        MoneyUpExplainer("dashboard.position_detail")
    }

    /// Money held outside the base currency is listed on its own, with its
    /// ISO code, rather than folded into the headline figure at a rate
    /// MoneyUp would have to invent.
    @ViewBuilder
    private var otherCurrencies: some View {
        switch otherCurrencyBalances {
        case let .available(balances) where !balances.isEmpty:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "globe")
                    .font(.caption)
                    .foregroundStyle(.moneyUpSecondary)
                    .accessibilityHidden(true)
                Text(
                    balances
                        .map(formattedMoneyWithCurrencyCode)
                        .joined(separator: " · ")
                )
                .monospacedDigit()
            }
            .font(.footnote)
            .foregroundStyle(.moneyUpSecondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("dashboard.other_currencies")
            .accessibilityValue(
                MoneyAmountPrivacy.spoken(balances.map(formattedMoneyWithCurrencyCode).joined(separator: ", "))
            )
        case .available:
            EmptyView()
        case let .unavailable(issue):
            DerivedValueUnavailableView(issue: issue)
        }
    }

    private func cashFigure(_ position: CashDebtPosition) -> some View {
        MoneyUpFigure(
            title: "dashboard.cash_on_hand",
            value: formattedMoney(position.cash),
            systemImage: "banknote.fill"
        )
    }

    private func debtFigure(_ position: CashDebtPosition) -> some View {
        MoneyUpFigure(
            title: "dashboard.card_loan_debt",
            value: formattedMoney(position.debt),
            systemImage: "creditcard.fill",
            tint: Color.moneyUpWarning
        )
    }

    /// What is left this month leads; the pace bar, the split against the
    /// limit, and the currency exclusions are the working-out behind it.
    @ViewBuilder
    var monthlyBudgetCard: some View {
        switch budgetSummary {
        case let .available(.some(summary)):
            MoneyUpDisclosureCard(
                section: .todayBudget,
                systemImage: "chart.pie.fill",
                title: "dashboard.monthly_budget"
            ) {
                figureAndOrbitLayout {
                    Text(maskingAmounts: formattedMoney(summary.remaining))
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(
                            summary.remaining.amount < .zero
                                ? Color.moneyUpDanger
                                : Color.primary
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(figureScaleFloor)
                    if case let .available(ratio) = budgetRatio(summary) {
                        MoneyUpBudgetOrbit(
                            ratio: ratio,
                            elapsed: monthElapsed,
                            showsPercent: summary.limit.amount > .zero
                        )
                    }
                }
            } detail: {
                budgetProgress(summary)
                foreignSpendingNotice
            }
        case .available(.none) where !hasBudgetLimit:
            // The first-run checklist already offers this step.
            EmptyView()
        case .available(.none):
            MoneyUpCard {
                Button {
                    onOpenPlan()
                } label: {
                    Label("dashboard.set_budget", systemImage: "chart.pie.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.moneyUpAction)
            }
        case let .unavailable(issue):
            MoneyUpCard {
                DerivedValueUnavailableView(issue: issue)
            }
        }
    }

    @ViewBuilder
    private func budgetProgress(_ summary: BudgetPlanSummary) -> some View {
        let ratioResult = budgetRatio(summary)
        if case let .available(ratio) = ratioResult {
            MoneyUpPaceBar(
                ratio: ratio,
                elapsed: monthElapsed,
                announcesStatus: false
            )
        } else if case let .unavailable(issue) = ratioResult {
            DerivedValueUnavailableView(issue: issue)
        }
        Text(maskingAmounts: "\(formattedMoney(summary.spent)) / \(formattedMoney(summary.limit))")
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.moneyUpSecondary)
        if case let .available(ratio) = ratioResult {
            Label(
                budgetPaceKey(ratio: ratio),
                systemImage: budgetPaceSymbol(ratio: ratio)
            )
            .font(.footnote.weight(.semibold))
            .foregroundStyle(ratio > 1 ? Color.moneyUpDanger : Color.moneyUpSecondaryText)
        }
        if summary.unbudgetedSpent.amount > .zero {
            HStack {
                Text("dashboard.unbudgeted_spending")
                Spacer()
                Text(maskingAmounts: formattedMoney(summary.unbudgetedSpent))
                    .monospacedDigit()
            }
            .font(.footnote)
            .foregroundStyle(.moneyUpSecondary)
            .accessibilityElement(children: .combine)
        }
    }

    /// Spending in another currency is never converted into the budget, so it
    /// is named here rather than silently missing from the bar above.
    @ViewBuilder
    private var foreignSpendingNotice: some View {
        switch model.excludedForeignSpendingThisMonthResult(asOf: reportingDate) {
        case let .available(foreignSpending):
            ForEach(foreignSpending, id: \.currency) { money in
                HStack {
                    Text("plan.foreign_not_counted")
                    Spacer()
                    Text(maskingAmounts: formattedMoneyWithCurrencyCode(money))
                        .monospacedDigit()
                }
                .font(.footnote)
                .foregroundStyle(Color.moneyUpWarning)
                .accessibilityElement(children: .combine)
            }
        case let .unavailable(issue):
            DerivedValueUnavailableView(issue: issue)
        }
    }

    @ViewBuilder
    var upcomingCard: some View {
        if let upcoming = nextScheduledTransaction {
            MoneyUpCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label(
                        upcoming.occurrence <= reportingDate ? "dashboard.due_for_review" : "dashboard.upcoming",
                        systemImage: "calendar.badge.clock"
                    )
                        .font(.headline)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(upcoming.transaction.name)
                                .fontWeight(.semibold)
                                .lineLimit(1)
                            Text(
                                upcoming.occurrence,
                                format: .dateTime.month().day().year()
                            )
                            .font(.subheadline)
                            .foregroundStyle(.moneyUpSecondary)
                        }
                        Spacer(minLength: 8)
                        Text(maskingAmounts: upcoming.signedAmount)
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(
                                upcoming.transaction.kind == .income
                                    ? Color.moneyUpPositive
                                    : Color.primary
                            )
                    }
                    Button { onReviewSchedule(upcoming.occurrence) } label: {
                        Label("dashboard.review_schedule", systemImage: "arrow.right.circle")
                    }
                    .buttonStyle(.bordered)
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    /// Insights has no tab of its own; Assets and History do, so neither is
    /// duplicated here as a shortcut.
    @ViewBuilder
    var insightsCard: some View {
        switch model.reportResult(for: .thisMonth) {
        case let .available(report) where report.monthlyFlows.contains(
            where: { !$0.net.isZero }
        ):
            MoneyUpCard(style: .floating) {
                NavigationLink {
                    InsightsView()
                } label: {
                    VStack(alignment: .leading, spacing: 12) {
                        insightsHeading
                        TodayCashFlowStory(report: report, calendar: reportingSnapshot.calendar)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(MoneyUpPressableButtonStyle())
                .accessibilityLabel("dashboard.open_insights")
                .accessibilityHint("insights.chart_accessibility_hint")
            }
        default:
            MoneyUpCard {
                NavigationLink {
                    InsightsView()
                } label: {
                    Label("dashboard.open_insights", systemImage: "chart.bar.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(MoneyUpPressableButtonStyle())
                .padding(.vertical, 6)
            }
        }
    }

    /// At the largest sizes the glyphs share a line above the title, which
    /// then has the card's width instead of breaking mid-word.
    @ViewBuilder
    private var insightsHeading: some View {
        let arrow = Image(systemName: "arrow.up.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.headline)
                        .accessibilityHidden(true)
                    Spacer()
                    arrow
                }
                Text("dashboard.open_insights")
                    .font(.headline)
            }
        } else {
            HStack {
                Label("dashboard.open_insights", systemImage: "chart.xyaxis.line")
                    .font(.headline)
                Spacer()
                arrow
            }
        }
    }

    /// The one place Today still speaks about transactions: a book with none
    /// yet has nothing to steer, so it gets the first-run route instead of an
    /// empty copy of History.
    @ViewBuilder
    var firstRunCard: some View {
        // A refresh after a save is not a failure; only a real one asks for Retry.
        if !model.journalRecentEntriesAreCurrent, let issue = model.journalDerivedRefreshIssue {
            MoneyUpCard {
                VStack(alignment: .leading, spacing: 12) {
                    DerivedValueUnavailableView(issue: issue)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("action.retry") {
                        model.retryUnavailableJournalProjection()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    /// Cash and debt earns its card once any account holds money or owes it;
    /// a row of zeroes on a new book is not information.
    var showsPositionCard: Bool {
        switch (cashDebtPosition, otherCurrencyBalances) {
        case let (.available(position), .available(others)):
            return !position.cash.isZero || !position.debt.isZero || !others.isEmpty
        default:
            return true
        }
    }

    /// A book missing either first step leads with the checklist. A failed
    /// journal projection is not "first run" — it keeps its retry card.
    var isFirstRun: Bool {
        model.journalRecentEntriesAreCurrent
            && (!model.hasJournalEntries || !hasBudgetLimit)
    }

    /// A new book starts with starter categories but no limits; setting the
    /// first limit is what "set a budget" means.
    var hasBudgetLimit: Bool {
        model.budgetNodes.contains { $0.limit != nil }
    }

    var reportingSnapshot: AppReportingSnapshot {
        sharedReportingSnapshot
            ?? AppReportingSnapshot(
                instant: model.currentDateForUserAction(),
                calendar: model.reportingCalendar
            )
    }

    var reportingDate: Date {
        reportingSnapshot.instant
    }

    func budgetPaceKey(ratio: Double) -> LocalizedStringKey {
        if ratio > 1 { return "dashboard.budget_pace.over" }
        if ratio > monthElapsed + 0.05 { return "dashboard.budget_pace.ahead" }
        return "dashboard.budget_pace.within"
    }

    func budgetPaceSymbol(ratio: Double) -> String {
        if ratio > 1 { return "exclamationmark.triangle.fill" }
        if ratio > monthElapsed + 0.05 { return "gauge.with.dots.needle.67percent" }
        return "checkmark.circle.fill"
    }

}
