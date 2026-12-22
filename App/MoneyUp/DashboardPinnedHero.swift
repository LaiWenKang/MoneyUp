import MoneyUpCore
import SwiftUI

/// Lead with today's share only when every pinned category can be paced.
/// Otherwise lead with the month. Shown only when every pinned category
/// reports in the same currency, so the figure is never a mixed sum.
struct PinnedRemainingHero: Equatable {
    let remaining: Money
    let today: Money?
    let categoryCount: Int

    static func make(_ summaries: [PinnedBudgetSummary]) -> PinnedRemainingHero? {
        let remaining = summaries.compactMap(\.remaining)
        guard !remaining.isEmpty, remaining.count == summaries.count,
              let currency = remaining.first?.currency,
              remaining.allSatisfy({ $0.currency == currency }) else { return nil }
        var total = Money.zero(currency: currency)
        var todayTotal = Money.zero(currency: currency)
        var complete = true
        for summary in summaries {
            guard let value = summary.remaining, let sum = try? total.adding(value) else { return nil }
            total = sum
            if summary.purpose == .flexible, value.amount > 0,
               let day = summary.spread?.daily.available, day.currency == currency,
               day.amount >= 0, day.amount <= value.amount,
               let daySum = try? todayTotal.adding(day) {
                todayTotal = daySum
            } else {
                complete = false
            }
        }
        // Today's share is honest only when every pinned category is flexible
        // spending with money left: an overspent one has no share to net, and
        // bills or goals are commitments, not a daily allowance.
        return PinnedRemainingHero(
            remaining: total, today: complete ? todayTotal : nil, categoryCount: summaries.count
        )
    }

    /// Over budget is said in words, as the rows below and Plan say it: with
    /// amounts hidden the figure is only a mask, so the title alone must tell
    /// which side of the limit the month is on.
    var isOver: Bool { remaining.amount < .zero }

    var titleKeyString: String { isOver ? "today.hero.over_month" : "today.hero.left_month" }

    var title: LocalizedStringKey { LocalizedStringKey(titleKeyString) }

    /// How far under or over, never a negative "left".
    var shownAmount: Money { isOver ? remaining.negated : remaining }

    /// Names the figure's scope: Plan's total spans every budget category,
    /// so an unqualified "Left this month" here read as a second answer.
    static func scopeText(categoryCount: Int, language: AppLanguagePreference = .current) -> String {
        categoryCount == 1
            ? AppLocalization.string("today.hero.pinned_scope_one", language: language)
            : String(
                format: AppLocalization.string("today.hero.pinned_scope_other", language: language),
                categoryCount
            )
    }
}

extension DashboardView {
    @ViewBuilder
    var pinnedRemainingHero: some View {
        if case let .available(summaries) = model.pinnedBudgetSummariesResult(asOf: reportingDate),
           let hero = PinnedRemainingHero.make(summaries) {
            let allowDaily = summaries.count == model.pinnedBudgetNodes.count && summaries.allSatisfy {
                model.displayPreferences.showsGuidance(for: $0.id)
            }
            let daily = allowDaily ? hero.today : nil
            MoneyUpCard(isHero: true) {
                VStack(alignment: .leading, spacing: 7) {
                    Label {
                        if daily == nil {
                            Text(hero.title)
                                .foregroundStyle(hero.isOver ? Color.moneyUpDanger : Color.primary)
                        } else {
                            // Fit the phrase as a whole or use the shorter
                            // caption. Never hyphenate it beside the icon.
                            ViewThatFits(in: .horizontal) {
                                Text("today.hero.daily_budget").fixedSize(horizontal: true, vertical: true)
                                Text("today.hero.today_share").lineLimit(1).minimumScaleFactor(0.75)
                            }
                            .foregroundStyle(Color.primary)
                            .accessibilityLabel(Text("today.hero.daily_budget"))
                        }
                    } icon: {
                        Image(systemName: daily == nil
                              ? (hero.isOver ? "exclamationmark.circle.fill" : "leaf.fill") : "sun.max.fill")
                            .foregroundStyle(hero.isOver ? Color.moneyUpDanger : Color.accentColor)
                    }
                    .font(.subheadline.weight(.semibold))
                    Text(maskingHeroAmount: formattedMoney(daily ?? hero.shownAmount))
                        .moneyUpFinancialValue(.hero)
                        .foregroundStyle(hero.isOver ? Color.moneyUpDanger : .primary)
                    Text(PinnedRemainingHero.scopeText(categoryCount: hero.categoryCount))
                        .font(.footnote)
                        .foregroundStyle(.moneyUpSecondary)
                    if daily != nil {
                        Divider().padding(.vertical, 3)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                Text(hero.title)
                                Spacer(minLength: 4)
                                remainingLabel(hero.shownAmount)
                            }.fixedSize(horizontal: false, vertical: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hero.title)
                                remainingLabel(hero.shownAmount).lineLimit(1).minimumScaleFactor(0.5)
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.moneyUpSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("today-pinned-hero")
            }
        }
    }

    private func remainingLabel(_ amount: Money) -> some View {
        Text(maskingAmounts: formattedMoney(amount))
            .fontWeight(.semibold)
            .monospacedDigit()
    }
}

/// A new book's whole to-do list in one card: log something, set a budget.
/// Each step ticks off as it happens, and the card leaves once both are done,
/// so Today never shows the same "set a budget" prompt twice.
struct TodayFirstRunChecklist: View {
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    let hasTransactions: Bool
    let hasBudget: Bool
    let onOpenLog: () -> Void
    let onOpenPlan: () -> Void

    private var completed: Int { (hasTransactions ? 1 : 0) + (hasBudget ? 1 : 0) }

    var body: some View {
        MoneyUpCard(style: .floating) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("today.start.title")
                            .font(.title3.weight(.semibold))
                        Text(String(format: AppLocalization.string("today.start.progress"), completed, 2))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.moneyUpSecondary)
                        ProgressView(value: Double(completed), total: 2)
                            .tint(.moneyUpPositive)
                            .animation(MoneyUpMotion.animation(for: .stateChange, reduceMotion: reduceMotion), value: completed)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    MoneyUpIllustration("MoneyUpMoneyWorld", role: .inline)
                }
                .accessibilityElement(children: .combine)
                step("dashboard.log_first", systemImage: "plus.circle.fill", isDone: hasTransactions, action: onOpenLog)
                step("dashboard.set_budget", systemImage: "chart.pie.fill", isDone: hasBudget, action: onOpenPlan)
            }
        }
        .accessibilityIdentifier("today-first-run-checklist")
    }

    private func step(
        _ title: LocalizedStringKey, systemImage: String, isDone: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isDone ? "checkmark.circle.fill" : systemImage)
                    .font(.title3)
                    .foregroundStyle(isDone ? Color.moneyUpPositive : Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28)
                Text(title)
                    .font(.body.weight(isDone ? .regular : .semibold))
                    .foregroundStyle(isDone ? .secondary : .primary)
                    .strikethrough(isDone, color: .secondary)
                Spacer(minLength: 8)
                if !isDone {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(
                (isDone ? Color.clear : Color.accentColor.opacity(0.08)),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MoneyUpPressableButtonStyle())
        .disabled(isDone)
        .accessibilityValue(isDone ? "state.done" : "state.not_done")
    }
}
