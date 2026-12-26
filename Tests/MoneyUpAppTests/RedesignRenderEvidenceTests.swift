import Foundation
@testable import MoneyUp
import MoneyUpCore
import MoneyUpPersistence
import SwiftUI
import UIKit
import XCTest

/// Generates inspectable native UI evidence on the CI simulator. Attachments
/// are reviewed visually; this is not a claim of automated accessibility QA.
final class RedesignRenderEvidenceTests: XCTestCase {
    @MainActor
    func testRenderBudgetAndCategoryReviewEvidence() async throws {
        let previousPrivacy = UserDefaults.standard.object(forKey: MoneyAmountPrivacy.storageKey)
        UserDefaults.standard.set(false, forKey: MoneyAmountPrivacy.storageKey)
        defer {
            if let previousPrivacy { UserDefaults.standard.set(previousPrivacy, forKey: MoneyAmountPrivacy.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MoneyAmountPrivacy.storageKey) }
        }
        let fixture = try AppModelFixture()
        defer { fixture.removeFiles() }
        let now = Date()
        let child = LedgerAccount(name: "Groceries", kind: .expense, parentID: fixture.food.id)
        let dining = LedgerAccount(name: "Dining", kind: .expense, parentID: fixture.food.id)
        let transport = LedgerAccount(name: "Transport", kind: .expense)
        let accounts = [fixture.wallet, fixture.usAccount, fixture.food, child, dining, transport]
        let nodes = [
            BudgetNode(id: fixture.food.id, name: "Food", limit: try Money(100, currency: fixture.sgd), purpose: .flexible, allocationMode: .automatic),
            BudgetNode(id: child.id, parentID: fixture.food.id, name: child.name, limit: try Money(300, currency: fixture.sgd), purpose: .flexible, allocationMode: .automatic),
            BudgetNode(id: dining.id, parentID: fixture.food.id, name: dining.name, limit: try Money(200, currency: fixture.sgd), purpose: .flexible, allocationMode: .automatic),
            BudgetNode(id: transport.id, name: transport.name, limit: try Money(200, currency: fixture.sgd), purpose: .flexible, allocationMode: .automatic)
        ]
        let profile = UserProfile(baseCurrency: fixture.sgd, reportingTimeZoneIdentifier: "GMT")
        let entries = [try fixture.expense(amount: Decimal(string: "48.50")!, occurredAt: now, payee: "Neighbourhood café")]
        let allowance = try AllowancePlan(
            name: "Meal benefit", amount: Money(15, currency: fixture.sgd), cadence: .daily,
            fundingMode: .benefitLimit, startsAt: Calendar.current.startOfDay(for: now),
            timeZoneIdentifier: "GMT", eligibleCategoryIDs: [fixture.food.id]
        )
        try await fixture.seed(profile: profile, accounts: accounts, entries: entries, budgetNodes: nodes, allowancePlans: [allowance])
        let model = fixture.model(profile: profile, accounts: accounts, entries: entries, budgetNodes: nodes, allowancePlans: [allowance], currentDate: { now })
        let snapshot = AppReportingSnapshot(instant: now, calendar: model.reportingCalendar)
        let progress = try XCTUnwrap(model.budgetProgressThisMonthResult().value)
        await capture(PlanView().environment(model).environment(\.appReportingSnapshot, snapshot).preferredColorScheme(.light), name: "budget-light")
        await capture(PlanView().environment(model).environment(\.appReportingSnapshot, snapshot).preferredColorScheme(.dark), name: "budget-dark")
        await capture(CategoryManagementList().environment(model).environment(\.appReportingSnapshot, snapshot).preferredColorScheme(.light), name: "categories-light")
        await capture(NavigationStack { DisplaySettingsView() }.environment(model).environment(\.appReportingSnapshot, snapshot).environment(\.dynamicTypeSize, .accessibility2).preferredColorScheme(.dark), name: "display-large-text")
        await capture(BudgetCompositionView(progress: progress, onEdit: { _ in }).padding(24).background(Color.moneyUpBackground).ignoresSafeArea().preferredColorScheme(.light), name: "composition-detail", height: 280)
        await capture(PlanView(initialSection: .calendar).environment(model).environment(\.appReportingSnapshot, snapshot).preferredColorScheme(.dark), name: "calendar-dark")
        await capture(NavigationStack { HistoryView() }.environment(model).environment(\.appReportingSnapshot, snapshot).preferredColorScheme(.dark), name: "history-dark")
        await capture(DashboardView().environment(model).environment(\.appReportingSnapshot, snapshot).preferredColorScheme(.dark), name: "today-dark")
        await capture(AssetsView().environment(model).environment(\.appReportingSnapshot, snapshot).preferredColorScheme(.light), name: "assets-light")
        await capture(PlanView().environment(model).environment(\.appReportingSnapshot, snapshot).environment(\.dynamicTypeSize, .accessibility2).preferredColorScheme(.dark), name: "budget-large-text", height: 900, width: 390)
        await capture(PlanView().environment(model).environment(\.appReportingSnapshot, snapshot).environment(\.locale, Locale(identifier: "zh-Hans")).preferredColorScheme(.light), name: "budget-small-chinese", height: 740, width: 320, language: .simplifiedChinese)
        await capture(NavigationStack { HistoryView() }.environment(model).environment(\.appReportingSnapshot, snapshot).environment(\.dynamicTypeSize, .accessibility2).preferredColorScheme(.light), name: "history-large-text", height: 900)
        await fixture.store.close()
    }

    @MainActor
    func testFollowUpPersistenceAndBilingualReviewScreens() async throws {
        let previous = UserDefaults.standard.object(forKey: MoneyAmountPrivacy.storageKey)
        UserDefaults.standard.set(false, forKey: MoneyAmountPrivacy.storageKey)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: MoneyAmountPrivacy.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: MoneyAmountPrivacy.storageKey) }
        }
        let fixture = try AppModelFixture()
        defer { fixture.removeFiles() }
        let now = Date()
        let myr = try CurrencyCode("MYR")
        let bank = LedgerAccount(name: "Daily", kind: .asset, currency: myr, accountType: .bank)
        let accounts = [fixture.wallet, bank, fixture.food]
        let entries = [try fixture.expense(amount: 12, occurredAt: now, payee: "Tea")]
        let profile = UserProfile(baseCurrency: fixture.sgd, reportingTimeZoneIdentifier: "Asia/Singapore")
        try await fixture.seed(profile: profile, accounts: accounts, entries: entries)
        let model = fixture.model(profile: profile, accounts: accounts, entries: entries, currentDate: { now })
        let snapshot = AppReportingSnapshot(instant: now, calendar: model.reportingCalendar)
        let book = model.logicalBookRevision
        let revision = model.journalProjectionRevision
        let first = try PaymentFollowUp(kind: .shared, title: "Kopi Garden", price: Money(60, currency: fixture.sgd),
            debit: Money(204, currency: myr), expected: 15, friends: ["晴", "杰"], createdAt: now)
        let final = try first.recording(.settlement(person: 1, received: 68), at: now)
            .recording(.refund(original: 15, credited: Decimal(498) / 10, beneficiary: nil), at: now)
        try await model.saveFollowUp(nil, as: first, book: book)
        try await model.saveFollowUp(first, as: final, book: book)
        do {
            try await model.saveFollowUp(final, as: nil, book: book &+ 1)
            XCTFail("An old view must never write to a replacement book")
        } catch PaymentFollowUp.Issue.changed { }
        let stored = try await fixture.store.fetch(UserProfile.self, id: UserProfile.primaryRecordID, from: .profile)
        let saved = try XCTUnwrap(stored?.paymentFollowUps.items.first)
        XCTAssertEqual(saved.id, final.id)
        XCTAssertEqual(try saved.overview(), try final.overview())
        XCTAssertEqual(model.journalProjectionRevision, revision)
        XCTAssertEqual(model.entries, entries)
        XCTAssertTrue(PaymentChoiceView.canCompare(accounts))
        XCTAssertFalse(PaymentChoiceView.canCompare([fixture.wallet]))
        await capture(NavigationStack { FollowUpCenter() }.environment(model), name: "follow-ups-078")
        await capture(FollowUpDetail(id: final.id, book: book).environment(model)
            .environment(\.locale, Locale(identifier: "zh-Hans")), name: "shared-refund-078",
            height: 850, width: 375, language: .simplifiedChinese)
        await capture(NavigationStack { PaymentChoiceView(snapshot: snapshot) }.environment(model)
            .preferredColorScheme(.dark), name: "quotes-078")
        try await model.saveFollowUp(final, as: nil, book: book)
        XCTAssertEqual(model.profile?.paymentFollowUps.items.count, 0)
        XCTAssertEqual(model.entries, entries)
        await fixture.store.close()
    }

    @MainActor
    private func capture<Content: View>(_ content: Content, name: String, height: CGFloat = 844, width: CGFloat = 390, language: AppLanguagePreference = .english) async {
        let defaults = AppLanguagePreference.defaults
        let previousLanguage = defaults?.object(forKey: AppLanguagePreference.storageKey)
        defaults?.set(language.rawValue, forKey: AppLanguagePreference.storageKey)
        defer {
            if let previousLanguage { defaults?.set(previousLanguage, forKey: AppLanguagePreference.storageKey) }
            else { defaults?.removeObject(forKey: AppLanguagePreference.storageKey) }
        }
        let controller = UIHostingController(rootView: content.environment(\.locale, language.locale))
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        }
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(600))
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
