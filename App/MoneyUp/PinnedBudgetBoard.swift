import MoneyUpCore
import SwiftUI

/// The Today board of categories the user chose to watch.
///
/// It replaces the general-purpose "flexible today" hero with the specific
/// categories a person actually steers by, and states each one's remaining
/// balance for the month alongside the even split of that balance across the
/// coming week and the current day.
struct PinnedBudgetBoard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// One switch for the whole board rather than one per category: the
    /// question "how am I doing against the limit" is asked of every pinned
    /// row at once, or of none.
    @AppStorage(MoneyUpDisclosureSection.todayPinnedDetail.rawValue)
    private var showsDetail = false
    let reportingDate: Date
    let monthElapsed: Double
    let onOpenPlan: () -> Void
    @Binding var isEditingPins: Bool

    var body: some View {
        MoneyUpCard {
            VStack(alignment: .leading, spacing: 14) {
                header

                switch model.pinnedBudgetSummariesResult(asOf: reportingDate) {
                case let .available(summaries) where summaries.isEmpty:
                    emptyState
                case let .available(summaries):
                    ForEach(summaries) { summary in
                        PinnedBudgetRow(
                            summary: summary,
                            monthElapsed: monthElapsed,
                            showsDetail: showsDetail
                        )
                        if summary.id != summaries.last?.id { Divider() }
                    }
                    if summaries.count < model.pinnedBudgetNodes.count {
                        Text("today.pinned.missing_categories")
                            .font(.footnote)
                            .foregroundStyle(.moneyUpSecondary)
                    }
                case let .unavailable(issue):
                    DerivedValueUnavailableView(issue: issue, prominent: true)
                    if issue.needsBudgetHistoryReview {
                        NavigationLink { DataSafetyView() } label: { Text("backup.data_safety") }
                    } else {
                        Button("action.retry") { model.retryUnavailableJournalProjection() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // The title takes the row's width under the glyph and the menu:
            // beside them it broke mid-word at the largest sizes.
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "pin.fill")
                        .font(.headline)
                        .accessibilityHidden(true)
                    Spacer(minLength: 8)
                    boardMenu
                }
                Text("today.pinned.title")
                    .font(.headline)
            }
            .font(.subheadline)
        } else {
            HStack(alignment: .center, spacing: 12) {
                Label("today.pinned.title", systemImage: "pin.fill")
                    .font(.headline)
                Spacer(minLength: 8)
                boardMenu
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder
    private var boardMenu: some View {
        if !model.pinnedBudgetNodes.isEmpty {
            // One control for the board's two occasional settings keeps
            // the header to a title and a single glyph.
            Menu {
                Toggle(isOn: $showsDetail.animation(
                    MoneyUpMotion.animation(for: .disclosure, reduceMotion: reduceMotion)
                )) {
                    Label("today.pinned.toggle_detail", systemImage: "text.alignleft")
                }
                Button {
                    isEditingPins = true
                } label: {
                    Label("today.pinned.edit", systemImage: "pin")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.tint)
            .accessibilityLabel("display.details")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.budgetNodes.isEmpty {
            Text("today.pinned.needs_budget")
                .font(.subheadline)
                .foregroundStyle(.moneyUpSecondary)
            Button {
                onOpenPlan()
            } label: {
                Label("dashboard.set_budget", systemImage: "chart.pie.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.moneyUpAction)
        } else {
            Text("today.pinned.empty_detail")
                .font(.subheadline)
                .foregroundStyle(.moneyUpSecondary)
            Button {
                isEditingPins = true
            } label: {
                Label("today.pinned.choose", systemImage: "pin")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.moneyUpAction)
        }
    }
}

/// One pinned category: what is left this month, and how that divides across
/// the shorter horizons, in a deliberately quieter type size.
struct PinnedBudgetRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Masking is decided while each figure is formatted; observing the
    /// preference makes the row redraw the moment amounts are hidden.
    @AppStorage(MoneyAmountPrivacy.storageKey)
    private var hidesAmounts = MoneyAmountPrivacy.defaultHidesAmounts
    let summary: PinnedBudgetSummary
    let monthElapsed: Double
    /// Board-wide: the purpose chip and the spent-against-limit split are a
    /// periodic check, not part of reading what is left.
    let showsDetail: Bool

    private var ratio: DerivedValue<Double>? {
        guard let limit = summary.effectiveLimit else { return nil }
        return moneyUpPaceRatio(
            spent: summary.spent.amount,
            limit: limit.amount,
            operation: "pinned-budget-row-ratio"
        )
    }

    var body: some View {
        let _ = hidesAmounts
        VStack(alignment: .leading, spacing: 7) {
            headline
            if case let .available(value)? = ratio {
                MoneyUpPaceBar(
                    ratio: value,
                    elapsed: monthElapsed,
                    announcesStatus: false
                )
                if Self.shouldWarn(used: value, elapsed: monthElapsed, purpose: summary.purpose),
                   !hidesAmounts, model.displayPreferences.showsGuidance(for: summary.id) {
                    Label("today.pinned.running_low", systemImage: "exclamationmark.circle")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color.moneyUpWarning)
                }
            } else if case let .unavailable(issue)? = ratio {
                DerivedValueUnavailableView(issue: issue)
            }
            if model.displayPreferences.showsGuidance(for: summary.id) { cadences }
            if showsDetail { footnote }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    // At least 90% used, ten percentage points ahead of the calendar.
    // An exhausted budget already has its own exact status.
    static func shouldWarn(used: Double, elapsed: Double, purpose: BudgetPurpose) -> Bool {
        purpose == .flexible && (0.9..<1).contains(used)
            && (0...1).contains(elapsed) && used >= elapsed + 0.1
    }

    @ViewBuilder
    private var headline: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Name and figure each take the row's width: side by side at the
            // largest sizes the name was cut and the figure broke mid-number.
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 10) {
                    badge
                    name
                }
                figure(alignment: .leading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                badge
                name
                    .lineLimit(2)
                Spacer(minLength: 8)
                figure(alignment: .trailing)
            }
        }
    }

    private var badge: some View {
        MoneyUpCategoryBadge(
            systemImage: MoneyUpCategorySymbol.symbol(
                for: summary.node.id, accountsByID: model.accountsByID
            ),
            tint: MoneyUpCategorySymbol.tint(for: summary.node.id),
            size: 30
        )
    }

    private var name: some View {
        Text(summary.node.name)
            .font(.subheadline.weight(.semibold))
    }

    @ViewBuilder
    private func figure(alignment: HorizontalAlignment) -> some View {
        if let remaining = summary.remaining {
            VStack(alignment: alignment, spacing: 1) {
                Text(
                    maskingAmounts: formattedMoney(
                        summary.isOverspent ? remaining.negated : remaining
                    )
                )
                .font(.title3.monospacedDigit().weight(.semibold))
                .foregroundStyle(summary.isOverspent ? Color.moneyUpDanger : Color.primary)
                Text(summary.isOverspent ? "plan.over" : "plan.left")
                    .font(.caption2)
                    .foregroundStyle(.moneyUpSecondary)
            }
        } else {
            Text(maskingAmounts: formattedMoney(summary.spent))
                .font(.title3.monospacedDigit().weight(.semibold))
        }
    }

    @ViewBuilder
    private var cadences: some View {
        if let spread = summary.spread {
            if !showsDetail {
                switch model.displayPreferences.preferredGuidanceCadence {
                case .daily: cadence("today.pinned.day", spread.daily.available)
                case .weekly: cadence("today.pinned.week", spread.weekly.available)
                case .monthly: cadence("today.pinned.month", spread.monthly.available)
                }
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 3) {
                    cadence("today.pinned.month", spread.monthly.available)
                    cadence("today.pinned.week", spread.weekly.available)
                    cadence("today.pinned.day", spread.daily.available)
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    cadence("today.pinned.month", spread.monthly.available)
                    cadence("today.pinned.week", spread.weekly.available)
                    cadence("today.pinned.day", spread.daily.available)
                }
            }
        }
    }

    @ViewBuilder
    private func cadence(_ titleKey: LocalizedStringKey, _ money: Money) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            // The figure goes under its label when one line cannot hold both,
            // instead of breaking mid-number.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    cadenceTitle(titleKey)
                    cadenceFigure(money)
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 2) {
                    cadenceTitle(titleKey)
                    cadenceFigure(money)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            let layout = !showsDetail
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            layout {
                cadenceTitle(titleKey)
                cadenceFigure(money)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private func cadenceTitle(_ titleKey: LocalizedStringKey) -> some View {
        Text(titleKey).font(.caption2).foregroundStyle(.moneyUpSecondary)
    }

    private func cadenceFigure(_ money: Money) -> some View {
        Text(maskingAmounts: formattedMoney(money))
            .font(.caption.monospacedDigit().weight(.semibold))
    }

    /// Names the category's purpose beside the spend so an even split shown for
    /// a commitment is never mistaken for discretionary money.
    private var footnote: some View {
        HStack(spacing: 8) {
            Label(summary.purpose.titleKey, systemImage: summary.purpose.systemImage)
                .foregroundStyle(
                    summary.purpose == .unclassified
                        ? Color.moneyUpWarning
                        : Color.accentColor
                )
            if let limit = summary.effectiveLimit {
                Text(
                    maskingAmounts: String(
                        format: AppLocalization.string("plan.spent_of_limit"),
                        formattedMoney(summary.spent),
                        formattedMoney(limit)
                    )
                )
                .foregroundStyle(.moneyUpSecondary)
            } else {
                Text("today.pinned.no_limit")
                    .foregroundStyle(.moneyUpSecondary)
            }
            Spacer(minLength: 0)
        }
        .font(.caption2)
    }
}
