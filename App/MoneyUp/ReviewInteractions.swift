import MoneyUpCore
import SwiftUI

struct BankSearchField: View {
    @Environment(\.moneyUpReduceMotion) private var reduced
    @Binding var text: String
    @Binding var expanded: Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            if expanded {
                TextField("history.search", text: $text)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .transition(reduced ? .identity : .move(edge: .leading).combined(with: .opacity))
                Button("action.cancel") {
                    text = ""
                    expanded = false
                }
            } else {
                Button { expanded = true } label: {
                    Label("history.search", systemImage: "magnifyingglass")
                }
            }
        }
        .clipped()
        .animation(MoneyUpMotion.animation(for: .disclosure, reduceMotion: reduced), value: expanded)
        .onChange(of: expanded) { _, value in focused = value }
    }
}

struct HoldToClearButton: View {
    @Environment(\.moneyUpReduceMotion) private var reduced
    @State private var pressing = false
    @State private var confirming = false
    let clear: () -> Void

    var body: some View {
        Button(role: .destructive) { confirming = true } label: {
            Label("banks.clear", systemImage: "trash")
                .frame(minHeight: 44)
                .overlay(alignment: .bottomLeading) {
                    Capsule().frame(height: 2)
                        .scaleEffect(x: pressing ? 1 : 0, anchor: .leading)
                        .animation(pressing && !reduced ? .linear(duration: 0.9) : nil, value: pressing)
                        .accessibilityHidden(true)
                }
        }
        .buttonStyle(.borderless)
        .accessibilityHint("banks.hold")
        .onLongPressGesture(minimumDuration: 0.9, maximumDistance: 12) {
            clear()
        } onPressingChanged: { pressing = $0 }
        .confirmationDialog("banks.clear", isPresented: $confirming) {
            Button("banks.clear", role: .destructive, action: clear)
            Button("action.cancel", role: .cancel) {}
        } message: { Text("banks.no_delete") }
    }
}

/// Only the image moves. The button and its accessibility target stay put.
struct MagneticCameraGlyph: View {
    @Environment(\.moneyUpReduceMotion) private var reduced
    @GestureState private var offset: CGSize = .zero

    var body: some View {
        Image(systemName: "camera").font(.title3)
            .offset(reduced ? .zero : offset)
            .animation(MoneyUpMotion.animation(for: .press, reduceMotion: reduced), value: offset)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($offset) { point, value, _ in
                value = CGSize(width: min(3, max(-3, (point.location.x - 22) / 6)),
                               height: min(3, max(-3, (point.location.y - 22) / 6)))
            })
    }
}

/// Measure the card's motion without installing a competing drag gesture.
struct BudgetMotionSurface: View {
    @Environment(\.moneyUpReduceMotion) private var reduced
    @State private var last = Date.distantPast
    @State private var angle = 0.0

    var body: some View {
        MoneyUpHeroSurface()
            .rotation3DEffect(.degrees(reduced ? 0 : angle), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { old, new in
                guard !reduced else { return }
                let now = Date()
                let elapsed = now.timeIntervalSince(last)
                last = now
                guard elapsed > 0, elapsed < 0.2 else { return }
                angle = min(2.2, max(-2.2, Double(new - old) / elapsed / 700))
            }
            .task(id: angle) {
                guard angle != 0 else { return }
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                withAnimation(MoneyUpMotion.animation(for: .press, reduceMotion: reduced)) { angle = 0 }
            }
    }
}

struct GoalWatermark: View {
    @Environment(\.moneyUpReduceMotion) private var reduced
    @State private var shifted = false
    let fraction: Double

    var body: some View {
        ZStack {
            Image(systemName: "heart.fill").foregroundStyle(.tint.opacity(0.14))
            GeometryReader { proxy in
                let height = proxy.size.height * CGFloat(min(1, max(0, fraction)))
                let wave = min(2, height, proxy.size.height - height)
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * 3, height: proxy.size.height * 3)
                    .offset(x: -proxy.size.width, y: proxy.size.height - height)
                    .rotationEffect(.degrees(reduced ? 0 : shifted ? 5 : -5), anchor: .top)
                    .offset(y: reduced ? 0 : wave * 0.2)
                    .animation(MoneyUpMotion.animation(for: .disclosure, reduceMotion: reduced), value: shifted)
            }
            .mask { Image(systemName: "heart.fill") }
        }
        .font(.system(size: 26))
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
        .onAppear { shifted = true }
        .onChange(of: fraction) { _, _ in shifted.toggle() }
    }
}

struct GoalPace: View {
    let goal: SavingsGoal
    let summary: SavingsGoalSummary

    private var calendar: Calendar {
        FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: goal.reportingTimeZoneIdentifier)
    }

    private func projection() throws -> GoalContributionProjection? {
        guard !goal.isArchived, goal.resetRule == .never, !summary.isComplete,
              let start = calendar.date(byAdding: .month, value: -1, to: summary.asOf),
              start >= summary.periodStart else { return nil }
        var net = Money.zero(currency: summary.target.currency)
        for movement in goal.movements where movement.occurredAt > start && movement.occurredAt <= summary.asOf {
            net = try movement.kind == .contribution ? net.adding(movement.money) : net.subtracting(movement.money)
        }
        guard net.amount > 0 else { return nil }
        return try GoalContributionProjection.make(
            balance: summary.balance, target: summary.target, contribution: net,
            cadence: .monthly, asOf: summary.asOf, calendar: calendar
        )
    }

    var body: some View {
        if let preview = try? projection() {
            LabeledContent("month.goal") {
                Text(preview.completionDate.formattedForReporting(.dateTime.year().month().day(), calendar: calendar))
            }
            if preview.completionDate > summary.targetDate {
                Label("goal.simulator.after_target", systemImage: "exclamationmark.triangle").font(.caption)
            }
        }
    }
}
