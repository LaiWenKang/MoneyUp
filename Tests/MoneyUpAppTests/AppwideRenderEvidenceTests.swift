import Foundation
@testable import MoneyUp
import MoneyUpCore
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest

final class AppwideRenderEvidenceTests: XCTestCase {
    @MainActor
    func testSlowHistoryAndSaveFeedbackInBothMotionModes() async {
        for reduced in [false, true] {
            let content = VStack {
                MoneyUpLoadingPlaceholder(title: "history.loading", showsTransactionRows: true)
                LogSaveBar(canSave: false, isSaving: true, showsKeyboardDismiss: false,
                           save: {}, dismissKeyboard: {})
                LogSaveBar(canSave: true, isSaving: false, showsKeyboardDismiss: false,
                           save: {}, dismissKeyboard: {})
            }
            .environment(\.moneyUpReduceMotion, reduced)
            .dynamicTypeSize(reduced ? .accessibility3 : .large)
            .preferredColorScheme(reduced ? .dark : .light)
            await capture(content, name: reduced ? "motion-reduced" : "motion-regular",
                          width: 320, height: 640, language: reduced ? .simplifiedChinese : .english)
        }
    }

    @MainActor
    func testCaptureAppStoreScreenshots() async throws {
        let previousPrivacy = UserDefaults.standard.object(forKey: MoneyAmountPrivacy.storageKey)
        UserDefaults.standard.set(false, forKey: MoneyAmountPrivacy.storageKey)
        defer {
            if let previousPrivacy { UserDefaults.standard.set(previousPrivacy, forKey: MoneyAmountPrivacy.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MoneyAmountPrivacy.storageKey) }
        }
        // The scan tip appears from the second visit to Log, so each language is
        // captured in a run of its own to keep it out of the pictures.
        let onlyLanguage = ProcessInfo.processInfo.environment["MONEYUP_CAPTURE_LANGUAGE"]
        for language in [AppLanguagePreference.english, .simplifiedChinese]
        where onlyLanguage == nil || onlyLanguage == language.rawValue {
            let (fixture, model, snapshot) = try await AppStoreScreenshotFixture.make(chinese: language == .simplifiedChinese)
            defer { fixture.removeFiles() }
            let prefix = language == .english ? "store-en-" : "store-zh-"
            let chinese = language == .simplifiedChinese
            for (tab, name) in [(MoneyUpSection.today, "today"), (.log, "log"), (.plan, "plan"), (.history, "history"), (.assets, "assets")] {
                if tab == .history { model.quickLogDraft = nil }
                let dark = [MoneyUpSection.today, .assets, .log].contains(tab)
                let screen = await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: tab)
                    .environment(model).environment(MoneyUpOverviewNavigation()).preferredColorScheme(dark ? .dark : .light),
                    name: prefix + name, width: 428, height: 926, language: language)
                let copy = storeCopy(name, chinese: chinese)
                await capture(AppStoreFeatureArtwork(title: copy.0, subtitle: copy.1, chinese: chinese, dark: dark) {
                    Image(uiImage: screen).resizable().scaledToFit()
                }, name: prefix + "feature-" + name, width: 428, height: 926, language: language)
                if tab == .today {
                    await capture(AppStoreBrandArtwork(chinese: chinese, screen: screen),
                                  name: prefix + "feature-brand", width: 428, height: 926, language: language)
                }
            }
            for (section, name) in [(PlanSection.goals, "goals"), (.calendar, "calendar")] {
                let screen = await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .plan, initialPlanSection: section)
                    .environment(model).environment(MoneyUpOverviewNavigation()).preferredColorScheme(.light),
                    name: prefix + name, width: 428, height: 926, language: language)
                let copy = storeCopy(name, chinese: chinese)
                await capture(AppStoreFeatureArtwork(title: copy.0, subtitle: copy.1, chinese: chinese) {
                    Image(uiImage: screen).resizable().scaledToFit()
                }, name: prefix + "feature-" + name, width: 428, height: 926, language: language)
            }
            let mode = ProcessInfo.processInfo.environment["MONEYUP_CAPTURE_STORE_VIDEO"]
            let videoLanguage = ProcessInfo.processInfo.environment["MONEYUP_CAPTURE_VIDEO_LANGUAGE"]
            if let mode, ["1", "brand-only"].contains(mode), videoLanguage == nil || videoLanguage == language.rawValue {
                for brandOnly in mode == "brand-only" ? [true] : [false, true] {
                    let video = try await AppStorePreviewRecorder.record(model: model, snapshot: snapshot,
                        language: language, brandOnly: brandOnly)
                    let attachment = XCTAttachment(contentsOfFile: video)
                    attachment.name = prefix + (brandOnly ? "brand-video" : "preview-video")
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
            await fixture.store.close()
        }
    }

    private func storeCopy(_ name: String, chinese: Bool) -> (String, String) {
        switch (name, chinese) {
        case ("today", false): ("Spending in view.\nMore room for you.", "Your everyday budgets, at a glance.")
        case ("today", true): ("开销有记录，\n心里就有数。", "关注日常预算，从容安排今天。")
        case ("plan", false): ("Plan with care.\nSee what’s spare.", "See what is spent and what is still yours.")
        case ("plan", true): ("预算先分配，\n花钱有准备。", "已花多少，还剩多少，一眼明白。")
        case ("history", false): ("See what went.\nKnow what you spent.", "Your spending story, clearly recorded.")
        case ("history", true): ("每笔有来去，\n回头有依据。", "收支记录清清楚楚，回顾更轻松。")
        case ("assets", false): ("Know what’s there.\nPlan with care.", "Accounts and currencies, side by side.")
        case ("assets", true): ("账户分得开，\n家底看明白。", "账户与币种分别呈现，数字更清楚。")
        case ("goals", false): ("A goal in sight.\nA future you write.", "Watch your savings goals take shape.")
        case ("goals", true): ("心愿有方向，\n存钱有盼望。", "储蓄目标有进度，每一步都看得见。")
        case ("log", false): ("Tap. Track.\nGet your day back.", "Record an expense and get on with your day.")
        case ("log", true): ("开销随手记，\n生活有底气。", "记录日常开销，不打断生活节奏。")
        case (_, false): ("See each day.\nPlan your way.", "Explore the rhythm of your cash flow.")
        case (_, true): ("收支按天看，\n心里有盘算。", "在日历中回顾每一天的资金流。")
        }
    }

    @MainActor
    func testPlanToolbarSurvivesRetainedTabAndAppearanceChanges() async throws {
        let (fixture, model, snapshot) = try await makeFixture()
        defer { fixture.removeFiles() }
        let navigation = MoneyUpTabNavigation(section: .plan)
        let appearance = ReviewAppearance()
        let controller = UIHostingController(rootView: RetainedPlanReview(model: model, snapshot: snapshot,
            navigation: navigation, appearance: appearance))
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map(UIWindow.init(windowScene:))
            ?? UIWindow(frame: .zero)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.frame = window.bounds
        for (index, scheme) in [ColorScheme.dark, .light, .dark, .light].enumerated() {
            navigation.section = .today
            appearance.scheme = scheme
            try? await Task.sleep(for: .milliseconds(200))
            navigation.section = .plan
            try? await Task.sleep(for: .milliseconds(500))
            controller.view.layoutIfNeeded()
            XCTAssertEqual(navigation.section, .plan)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: image)
            attachment.name = "plan-appearance-cycle-\(index)-\(scheme == .light ? "light" : "dark")"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        await fixture.store.close()
    }

    @MainActor
    func testShareSheetForBothMarkets() async throws {
        for (rail, amount, merchant, code) in [
            ("SGQR", "SGD 12.50", "Orchid Cafe", "sg"),
            ("DuitNow QR", "RM 18.50", "Kopi Corner", "my")
        ] {
            let item = try SharedPayment(
                recognition: [rail, "Payment successful", "Amount: \(amount)", "Merchant: \(merchant)", "Transaction date: 01/12/2026"],
                now: Date(), calendar: .current
            )
            await capture(PaymentShareCard(phase: .ready(item), busy: false, save: { _ in }, close: {})
                .preferredColorScheme(code == "my" ? .light : .dark), name: "payment-share-\(code)",
                width: code == "my" ? 375 : 390, height: 480,
                language: code == "my" ? .simplifiedChinese : .english)
        }
    }

    @MainActor
    func testSpendingReviewScreensRenderWithScheduledBillsAndIncome() async throws {
        let (fixture, model, snapshot) = try await makeFixture()
        defer { fixture.removeFiles() }
        let previous = UserDefaults.standard.object(forKey: MoneyAmountPrivacy.storageKey)
        UserDefaults.standard.set(false, forKey: MoneyAmountPrivacy.storageKey)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: MoneyAmountPrivacy.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MoneyAmountPrivacy.storageKey) }
        }
        let income = try XCTUnwrap(model.incomeCategories.first)
        model.scheduledTransactions = try [
            ScheduledTransaction(
                kind: .expense, name: "Groceries", amount: Money(80, currency: fixture.sgd),
                accountID: fixture.wallet.id, categoryAccountID: fixture.food.id,
                nextOccurrence: snapshot.reportingDayEnd, frequency: .weekly,
                recurrenceTimeZoneIdentifier: snapshot.calendar.timeZone.identifier
            ),
            ScheduledTransaction(
                kind: .income, name: "Salary", amount: Money(4_000, currency: fixture.sgd),
                accountID: fixture.wallet.id, categoryAccountID: income.id,
                nextOccurrence: XCTUnwrap(snapshot.calendar.date(byAdding: .day, value: 12, to: snapshot.reportingDayStart)),
                frequency: .monthly, recurrenceTimeZoneIdentifier: snapshot.calendar.timeZone.identifier
            )
        ]
        model.state = .ready
        XCTAssertTrue(model.canReviewSpending)
        await capture(NavigationStack { BankStatementView() }
            .environment(model).preferredColorScheme(.light), name: "bank-statement", language: .simplifiedChinese)
        await capture(NavigationStack { MonthReviewView(snapshot: snapshot) }
            .environment(model).preferredColorScheme(.dark), name: "month-review", width: 320)
        await capture(NavigationStack { SpendingReviewView() }
            .environment(model).environment(\.appReportingSnapshot, snapshot)
            .preferredColorScheme(.light), name: "spending-review", language: .simplifiedChinese)
        await capture(NavigationStack { PaydayReviewView(snapshot: snapshot) }
            .environment(model).preferredColorScheme(.dark), name: "payday-review", language: .simplifiedChinese)
        await capture(NavigationStack { RecurringReviewView(snapshot: snapshot) }
            .environment(model).preferredColorScheme(.light), name: "recurring-review", width: 320)
        await capture(NavigationStack { PaymentAutomationGuide() }
            .preferredColorScheme(.light), name: "payment-shortcuts", language: .simplifiedChinese)
        await fixture.store.close()
    }

    @MainActor
    func testRenderEveryPrimaryTabAndPlanningTool() async throws {
        let (fixture, model, snapshot) = try await makeFixture()
        defer { fixture.removeFiles() }
        let previousPrivacy = UserDefaults.standard.object(forKey: MoneyAmountPrivacy.storageKey)
        UserDefaults.standard.set(false, forKey: MoneyAmountPrivacy.storageKey)
        defer {
            if let previousPrivacy { UserDefaults.standard.set(previousPrivacy, forKey: MoneyAmountPrivacy.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MoneyAmountPrivacy.storageKey) }
        }
        let tabs: [(MoneyUpSection, String)] = [(.today, "today"), (.history, "history"), (.log, "log"), (.plan, "plan"), (.assets, "assets")]
        for (tab, name) in tabs {
            await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: tab).environment(model)
                .environment(MoneyUpOverviewNavigation()).preferredColorScheme(.dark), name: "full-" + name)
            await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: tab).environment(model)
                .environment(MoneyUpOverviewNavigation()).preferredColorScheme(.light), name: "full-light-" + name)
        }
        await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .plan, initialPlanSection: .calendar)
            .environment(model).environment(MoneyUpOverviewNavigation()).preferredColorScheme(.light), name: "full-calendar")
        await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .plan, initialPlanSection: .goals)
            .environment(model).environment(MoneyUpOverviewNavigation()).preferredColorScheme(.dark), name: "full-goals")
        await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .log).environment(model)
            .environment(MoneyUpOverviewNavigation()).environment(\.dynamicTypeSize, .accessibility2)
            .preferredColorScheme(.light), name: "log-large-text", height: 950)
        await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .assets).environment(model)
            .environment(MoneyUpOverviewNavigation()).preferredColorScheme(.light), name: "assets-small-chinese", width: 320, language: .simplifiedChinese)
        let goal = try XCTUnwrap(model.savingsGoals.first)
        let summary = try XCTUnwrap(model.savingsGoalSummary(goal, asOf: snapshot.instant).value)
        await capture(GoalDetailView(goalID: goal.id).environment(model).environment(\.appReportingSnapshot, snapshot)
            .preferredColorScheme(.dark), name: "goal-detail")
        await capture(GoalContributionSimulator(summary: summary, calendar: snapshot.calendar, initialContributionText: "250")
            .padding().background(Color.moneyUpBackground).preferredColorScheme(.light), name: "goal-contribution-preview", height: 600)
        await capture(AssetsSnapshotTrend().environment(model).padding().background(Color.moneyUpBackground)
            .preferredColorScheme(.dark), name: "assets-snapshot-chart", height: 480)
        await capture(ExchangeRateEditorSheet().environment(model).preferredColorScheme(.light), name: "exchange-rate-editor")
        await fixture.store.close()
    }

    /// The detector must see what SwiftUI draws, or every other capture's
    /// "no raw keys" check would pass for the wrong reason.
    @MainActor
    func testRawKeyDetectorSeesSwiftUIText() async {
        await capture(Form {
            Text(verbatim: "goal.balance")
            LabeledContent { Text(verbatim: "SGD 1.00") } label: { Text(verbatim: "budget.child_total") }
            Text(verbatim: "Visit moneyup.app or e.g. 3.20")
        }, name: "raw-key-detector", height: 400, recordsAttachment: false, expectingRawKeyCount: 2)
    }

    /// Every amount row with a label: goal, budget, account and holding
    /// screens show the label's words, never its catalog key (1077.1 and
    /// 1078.1 showed "goal.balance" on Goal detail).
    @MainActor
    func testAmountRowsShowWordsNotKeys() async throws {
        let (fixture, model, snapshot) = try await makeFixture()
        defer { fixture.removeFiles() }
        let previousPrivacy = UserDefaults.standard.object(forKey: MoneyAmountPrivacy.storageKey)
        UserDefaults.standard.set(false, forKey: MoneyAmountPrivacy.storageKey)
        defer {
            if let previousPrivacy { UserDefaults.standard.set(previousPrivacy, forKey: MoneyAmountPrivacy.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MoneyAmountPrivacy.storageKey) }
        }
        let goal = try XCTUnwrap(model.savingsGoals.first)
        let node = try XCTUnwrap(model.budgetNodes.first)
        for language in [AppLanguagePreference.english, .simplifiedChinese] {
            let suffix = language == .english ? "" : "-zh"
            await capture(GoalDetailView(goalID: goal.id).environment(model).environment(\.appReportingSnapshot, snapshot),
                          name: "keys-goal-detail" + suffix, language: language)
            await capture(GoalManagementSheet(goalID: goal.id).environment(model).environment(\.appReportingSnapshot, snapshot),
                          name: "keys-goal-editor" + suffix, language: language)
            await capture(NavigationStack { BudgetSpendingHistoryView(nodeID: node.id, date: snapshot.instant, currency: fixture.sgd) }
                .environment(model).environment(\.appReportingSnapshot, snapshot), name: "keys-budget-history" + suffix, language: language)
            await capture(BudgetEditorSheet(node: node, asOf: snapshot.instant, currency: fixture.sgd,
                                            childAllocation: try Money(120, currency: fixture.sgd))
                .environment(model), name: "keys-budget-editor" + suffix, language: language)
            await capture(NavigationStack { AccountSpendingHistoryView(accountID: fixture.wallet.id) }
                .environment(model).environment(\.appReportingSnapshot, snapshot), name: "keys-account-history" + suffix, language: language)
        }
        var holding = try InvestmentHolding(accountID: fixture.wallet.id, symbol: "VWRA", name: "World equity", quantity: 0)
        try holding.recordPurchase(quantity: 10, unitCost: try Money(100, currency: fixture.sgd),
                                   occurredAt: snapshot.instant.addingTimeInterval(-172_800), entryID: UUID())
        try holding.recordPrice(try Money(110, currency: fixture.sgd), asOf: snapshot.instant.addingTimeInterval(-86_400))
        XCTAssertNotNil(holding.price)
        let holdingModel = fixture.model(accounts: model.accounts, investmentHoldings: [holding], currentDate: { snapshot.instant })
        await capture(HoldingManagementSheet(holdingID: holding.id).environment(holdingModel), name: "keys-holding")
        await fixture.store.close()
    }

    /// Empty, launching, locked, and recovery states for the visual-first
    /// audit: a fresh book with one account and no budgets, plus the root
    /// lifecycle screens a person sees before the tabs.
    @MainActor
    func testRenderEmptyAndLifecycleStates() async throws {
        let fixture = try AppModelFixture()
        defer { fixture.removeFiles() }
        let previousPrivacy = UserDefaults.standard.object(forKey: MoneyAmountPrivacy.storageKey)
        UserDefaults.standard.set(false, forKey: MoneyAmountPrivacy.storageKey)
        defer {
            if let previousPrivacy { UserDefaults.standard.set(previousPrivacy, forKey: MoneyAmountPrivacy.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MoneyAmountPrivacy.storageKey) }
        }
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-06T04:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        let profile = UserProfile(baseCurrency: fixture.sgd, reportingTimeZoneIdentifier: calendar.timeZone.identifier)
        let accounts = [fixture.wallet, fixture.food]
        try await fixture.seed(profile: profile, accounts: accounts)
        let model = fixture.model(profile: profile, accounts: accounts, currentDate: { now })
        let snapshot = AppReportingSnapshot(instant: now, calendar: calendar)
        for (tab, name) in [(MoneyUpSection.today, "today"), (.history, "history"), (.log, "log"), (.plan, "plan"), (.assets, "assets")] {
            await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: tab).environment(model)
                .environment(MoneyUpOverviewNavigation()).preferredColorScheme(.light), name: "empty-" + name)
        }
        await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .plan, initialPlanSection: .goals)
            .environment(model).environment(MoneyUpOverviewNavigation()).preferredColorScheme(.dark), name: "empty-goals")
        await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .plan, initialPlanSection: .calendar)
            .environment(model).environment(MoneyUpOverviewNavigation()).preferredColorScheme(.light), name: "empty-calendar")
        let starterNodes = [BudgetNode(id: fixture.food.id, name: "Food and dining")]
        let starterModel = fixture.model(profile: profile, accounts: accounts, budgetNodes: starterNodes, currentDate: { now })
        await capture(StarterBudgetSetupSheet().environment(starterModel).preferredColorScheme(.light), name: "starter-budget-sheet")
        for (state, name) in [(AppModel.State.launching, "launching"), (.locked, "locked"), (.failed("MoneyUp could not open its encrypted database."), "recovery")] {
            model.state = state
            await capture(RootView().environment(model).environment(MoneyUpOverviewNavigation()).preferredColorScheme(.dark), name: "state-" + name)
        }
        await fixture.store.close()
    }

    /// Regression for the 1064.1 Log-tab crash: the tab must render for any
    /// book shape a real device can hold — duplicated account records,
    /// hidden and archived categories, deep hierarchies, no categories, no
    /// accounts, and a long recent journal — in every appearance that
    /// changes layout. A trap anywhere in the Log body fails this test.
    @MainActor
    func testLogTabRendersForEveryBookShape() async throws {
        let fixture = try AppModelFixture()
        defer { fixture.removeFiles() }
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-06T04:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        let snapshot = AppReportingSnapshot(instant: now, calendar: calendar)
        let profile = UserProfile(baseCurrency: fixture.sgd, reportingTimeZoneIdentifier: calendar.timeZone.identifier)
        let group = LedgerAccount(name: "Essentials", kind: .expense)
        let child = LedgerAccount(name: "Groceries", kind: .expense, parentID: group.id)
        let grandchild = LedgerAccount(name: "Coffee", kind: .expense, parentID: child.id)
        let hidden = LedgerAccount(name: "Hidden", kind: .expense, isHiddenFromEntry: true)
        let archived = LedgerAccount(name: "Old", kind: .expense, isArchived: true)
        let preset = LedgerAccount(name: "Dining", kind: .expense, presetID: "expense.dining")
        let salary = LedgerAccount(name: "工资", kind: .income)
        let card = LedgerAccount(name: "Card", kind: .liability, currency: fixture.sgd, accountType: .creditCard)
        let journalCategories: [UUID] = [fixture.food.id, child.id, grandchild.id, preset.id]
        var journal: [JournalEntry] = []
        for index in 0..<120 {
            let amount = try Money(Decimal(index % 9 + 1), currency: fixture.sgd)
            let occurredAt = now.addingTimeInterval(Double(-index) * 3_600)
            journal.append(try TransactionFactory.expense(amount: amount, paidFrom: fixture.wallet.id,
                category: journalCategories[index % 4], occurredAt: occurredAt))
        }
        let duplicated: [LedgerAccount] = [fixture.wallet, fixture.food, fixture.food, fixture.wallet, preset, preset]
        let deep: [LedgerAccount] = [fixture.wallet, card, group, child, grandchild, hidden, archived, preset, salary]
        let noEntries: [JournalEntry] = []
        var shapes: [(String, [LedgerAccount], [JournalEntry])] = []
        shapes.append(("duplicated-records", duplicated, journal))
        shapes.append(("deep-hidden-archived", deep, journal))
        shapes.append(("no-categories", [fixture.wallet], noEntries))
        shapes.append(("no-accounts", [fixture.food], noEntries))
        shapes.append(("empty-book", [], noEntries))
        for (name, accounts, entries) in shapes {
            let model = fixture.model(profile: profile, accounts: accounts, entries: entries, currentDate: { now })
            for kind in QuickLogKind.allCases {
                for (scheme, size) in [(ColorScheme.light, DynamicTypeSize.large), (.dark, .accessibility3)] {
                    await capture(MainTabView(initialReportingSnapshot: snapshot, initialSection: .log)
                        .environment(model).environment(MoneyUpOverviewNavigation())
                        .environment(\.dynamicTypeSize, size).preferredColorScheme(scheme),
                        name: "log-shape-\(name)-\(kind.rawValue)-\(scheme == .light ? "light" : "dark")", recordsAttachment: false,
                        checksForRawKeys: false)
                }
                model.quickLogDraft = QuickLogDraft(kind: kind, amountText: "", destinationAmountText: "",
                    accountID: accounts.first?.id, destinationAccountID: nil, categoryID: accounts.first?.id,
                    occurredAt: now, dateWasEdited: false, payee: "", note: "", smartText: "")
            }
        }
        await fixture.store.close()
    }

    @MainActor
    private func makeFixture() async throws -> (AppModelFixture, AppModel, AppReportingSnapshot) {
        let fixture = try AppModelFixture()
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-06T04:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        let income = LedgerAccount(name: "Salary", kind: .income)
        let accounts = [fixture.wallet, fixture.usAccount, fixture.food, income]
        let entries = try [
            TransactionFactory.income(amount: Money(10_000, currency: fixture.sgd), depositedInto: fixture.wallet.id,
                category: income.id, occurredAt: now.addingTimeInterval(-86_400 * 3), payee: "Salary"),
            fixture.expense(amount: Decimal(string: "48.50")!, occurredAt: now, payee: "Fresh groceries")
        ]
        let nodes = [BudgetNode(id: fixture.food.id, name: "Food", limit: try Money(600, currency: fixture.sgd), purpose: .flexible)]
        let goal = try SavingsGoal(name: "Home reserve", kind: .savingsGoal, target: Money(6_000, currency: fixture.sgd),
            targetDate: calendar.date(byAdding: .year, value: 1, to: now)!, createdAt: now.addingTimeInterval(-86_400 * 90),
            movements: [SavingsGoalMovement(kind: .contribution, money: Money(2_000, currency: fixture.sgd), occurredAt: now.addingTimeInterval(-1), originTimeZoneIdentifier: calendar.timeZone.identifier)],
            reportingTimeZoneIdentifier: calendar.timeZone.identifier)
        let allowance = try AllowancePlan(name: "Meal benefit", amount: Money(15, currency: fixture.sgd), cadence: .daily,
            startsAt: calendar.startOfDay(for: now), timeZoneIdentifier: calendar.timeZone.identifier, eligibleCategoryIDs: [fixture.food.id])
        let snapshots = try (1...6).map { index in
            try NetWorthSnapshot(capturedAt: calendar.date(byAdding: .month, value: index - 7, to: now)!,
                amounts: [Money(Decimal(6_000 + index * 500), currency: fixture.sgd), Money(Decimal(index * 100), currency: fixture.usd)])
        }
        let draft = QuickLogDraft(kind: .expense, amountText: "18.60", destinationAmountText: "", accountID: fixture.wallet.id,
            destinationAccountID: nil, categoryID: fixture.food.id, occurredAt: now, dateWasEdited: true,
            payee: "Lunch", note: "Draft retained while switching tabs", smartText: "")
        let profile = UserProfile(baseCurrency: fixture.sgd, reportingTimeZoneIdentifier: calendar.timeZone.identifier, pinnedBudgetNodeIDs: [fixture.food.id])
        try await fixture.seed(profile: profile, accounts: accounts, entries: entries, budgetNodes: nodes, savingsGoals: [goal], allowancePlans: [allowance], quickLogDraft: draft)
        let model = fixture.model(profile: profile, accounts: accounts, entries: entries, budgetNodes: nodes, allowancePlans: [allowance],
            netWorthSnapshots: snapshots, savingsGoals: [goal], quickLogDraft: draft, currentDate: { now })
        return (fixture, model, AppReportingSnapshot(instant: now, calendar: calendar))
    }

    @MainActor
    @discardableResult
    private func capture<Content: View>(
        _ content: Content, name: String, width: CGFloat = 390, height: CGFloat = 844,
        language: AppLanguagePreference = .english, recordsAttachment: Bool = true,
        checksForRawKeys: Bool = true, expectingRawKeyCount: Int = 0
    ) async -> UIImage {
        let defaults = AppLanguagePreference.defaults
        let previous = defaults?.object(forKey: AppLanguagePreference.storageKey)
        defaults?.set(language.rawValue, forKey: AppLanguagePreference.storageKey)
        defer {
            if let previous { defaults?.set(previous, forKey: AppLanguagePreference.storageKey) }
            else { defaults?.removeObject(forKey: AppLanguagePreference.storageKey) }
        }
        // The same root tint the app applies above every screen.
        let controller = UIHostingController(rootView: content.environment(\.locale, language.locale)
            .tint(.accentColor))
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map(UIWindow.init(windowScene:))
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(800))
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        if checksForRawKeys {
            let rawKeys = Self.rawLocalizationKeys(in: Self.recognizedLines(in: image))
            XCTAssertEqual(rawKeys.count, expectingRawKeyCount, "\(name) shows text keys instead of words: \(rawKeys.sorted())")
        }
        if recordsAttachment {
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        return image
    }

    /// The text a person sees in a capture, read back from its pixels. A
    /// hosted SwiftUI view builds no accessibility tree in a unit test, so the
    /// picture itself is the honest source.
    private static func recognizedLines(in image: UIImage) -> [String] {
        guard let cgImage = image.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try? VNImageRequestHandler(cgImage: cgImage).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    private static let catalogKeys: Set<String> = {
        guard let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings",
                                        subdirectory: nil, localization: "en"),
              let table = NSDictionary(contentsOf: url) as? [String: Any] else { return [] }
        return Set(table.keys)
    }()

    /// Catalog keys shown in place of their words, such as "goal.balance".
    /// A dotted lowercase word counts when it is a catalog key, the start of
    /// one up to an underscore (which recognition can drop), or has an
    /// underscore no real word or web address would.
    private static func rawLocalizationKeys(in lines: [String]) -> Set<String> {
        let words = lines.flatMap { $0.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ":" }) }
        return Set(words.map(String.init).filter { word in
            word.wholeMatch(of: /[a-z][a-z0-9_]*(\.[a-z0-9_]+)+/) != nil
                && (word.contains("_") || catalogKeys.contains(word)
                    || catalogKeys.contains { $0.hasPrefix(word + "_") })
        })
    }
}

@MainActor @Observable private final class ReviewAppearance {
    var scheme = ColorScheme.dark
}

private struct RetainedPlanReview: View {
    let model: AppModel
    let snapshot: AppReportingSnapshot
    let navigation: MoneyUpTabNavigation
    let appearance: ReviewAppearance

    var body: some View {
        MainTabView(initialReportingSnapshot: snapshot, navigation: navigation)
            .environment(model).environment(MoneyUpOverviewNavigation())
            .preferredColorScheme(appearance.scheme)
    }
}
