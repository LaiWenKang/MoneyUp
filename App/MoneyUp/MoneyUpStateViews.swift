import SwiftUI

/// One visual language for "nothing here yet", "all clear", "could not load",
/// and "working on it" across every screen: a large symbol badge, one short
/// title, one supporting line, and at most one action. The badge carries the
/// mood; the text carries the meaning, so color is never the only signal.
struct MoneyUpStatePlaceholder<Actions: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.moneyUpShowsIllustrations) private var showsIllustrations
    let systemImage: String
    let tint: Color
    let title: Text
    let detail: Text?
    let illustration: String?
    let actions: Actions

    init(
        systemImage: String,
        tint: Color = .accentColor,
        title: LocalizedStringKey,
        detail: LocalizedStringKey? = nil,
        illustration: String? = nil,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.title = Text(title)
        self.detail = detail.map { Text($0) }
        self.illustration = illustration
        self.actions = actions()
    }

    /// For titles that are already resolved strings, such as a filter summary.
    init(
        systemImage: String,
        tint: Color = .accentColor,
        title: Text,
        detail: Text? = nil,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.title = title
        self.detail = detail
        self.illustration = nil
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 12) {
            // The badge and copy read as one announcement; the action stays
            // its own element so VoiceOver can activate it directly.
            VStack(spacing: 12) {
                if let illustration, showsIllustrations {
                    MoneyUpIllustration(illustration, role: .empty)
                } else {
                    MoneyUpStateBadge(systemImage: systemImage, tint: tint)
                }
                VStack(spacing: 4) {
                    title
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    if let detail {
                        detail
                            .font(.subheadline)
                            .foregroundStyle(.moneyUpSecondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 320)
            }
            .accessibilityElement(children: .combine)
            actions
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 16)
    }
}

/// A larger, softer version of `MoneyUpSymbolBadge` for state placeholders.
struct MoneyUpStateBadge: View {
    let systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.10))
            Circle()
                .stroke(tint.opacity(0.18), lineWidth: 1)
                .padding(6)
            Image(systemName: systemImage)
                .font(.title2.weight(.semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 64, height: 64)
        .accessibilityHidden(true)
    }
}

/// Inline progress with a label, sized like a placeholder so a screen does not
/// jump when loading resolves into content or an empty state. The spinner and
/// label wait a quarter second, so a fast load never flashes them.
struct MoneyUpLoadingPlaceholder: View {
    let title: LocalizedStringKey
    var showsTransactionRows = false
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 12) {
            if showsTransactionRows {
                MoneyUpTransactionSkeleton()
            } else {
                ProgressView()
                    .controlSize(.large)
            }
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.moneyUpSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .opacity(isVisible ? 1 : 0)
        .animation(
            MoneyUpMotion.animation(for: .stateChange, reduceMotion: reduceMotion || !showsTransactionRows),
            value: isVisible
        )
        .accessibilityElement(children: .combine)
        .task {
            do {
                try await Task.sleep(for: .milliseconds(250))
                isVisible = true
            } catch {
                // Content arrived first.
            }
        }
    }
}

/// A hint of the incoming row layout. No invented amounts, merchant names
/// or endlessly repeating shimmer. Real rows appear immediately when ready.
private struct MoneyUpTransactionSkeleton: View {
    var body: some View {
        VStack(spacing: 18) {
            ForEach(0..<3) { row in
                HStack(spacing: 12) {
                    Circle().frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 7) {
                        Capsule().frame(maxWidth: row == 1 ? 84 : 112).frame(height: 10)
                        Capsule().frame(maxWidth: 58).frame(height: 7)
                    }
                    Spacer(minLength: 8)
                    Capsule().frame(maxWidth: 62).frame(height: 12)
                }
            }
        }
        .foregroundStyle(.moneyUpSecondary)
        .opacity(0.18)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Content kept on screen while newer content loads, instead of blanking to a
/// spinner. It stops taking taps at once and dims only if the load is slow
/// enough to notice, so a quick refresh changes nothing visually.
struct MoneyUpStaleContent: ViewModifier {
    let isStale: Bool
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    @State private var isDimmed = false

    func body(content: Content) -> some View {
        content
            .opacity(isDimmed ? 0.5 : 1)
            .allowsHitTesting(!isStale)
            .task(id: isStale) {
                let animation = MoneyUpMotion.animation(for: .stateChange, reduceMotion: reduceMotion)
                guard isStale else {
                    withAnimation(animation) { isDimmed = false }
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(180))
                    withAnimation(animation) { isDimmed = true }
                } catch {
                    // Fresh content arrived first.
                }
            }
    }
}

/// A section title with its explanation one glyph away, on the same line, so
/// the explainer never floats alone under a card.
struct MoneyUpSectionHeader: View {
    let title: LocalizedStringKey
    let explanation: LocalizedStringKey

    init(_ title: LocalizedStringKey, explanation: LocalizedStringKey) {
        self.title = title
        self.explanation = explanation
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            MoneyUpExplainer(explanation)
                .textCase(nil)
                .font(.footnote)
        }
    }
}
