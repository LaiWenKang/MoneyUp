import SwiftUI

extension QuickLogEntryView {
    var quickLogFormChrome: some View {
        quickLogFormContent
            .modifier(QuickLogFormPresentation(
                busy: isSaving || isUndoing || isClearingDraft,
                savedEntryForEditing: $savedEntryForEditing,
                openingSavedEntryID: $openingSavedEntryID
            ))
            .navigationTitle(title)
            .moneyUpNavigationSurface()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !dismissAfterSave {
                        Button("quick_log.clear_entry") { requestDraftClear() }
                            .disabled(!hasClearableDraft || isCheckingDuplicates)
                            .accessibilityIdentifier("quick-log-clear")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    MoneyUpAmountPrivacyButton()
                }
                if dismissAfterSave {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("action.cancel") { dismiss() }
                            .disabled(isSaving)
                    }
                }
            }
    }

    /// Where the saved entry went, as a glyph; nil once its category is gone.
    var savedCategoryBadge: MoneyUpCategoryBadge? {
        guard let lastSavedCategoryID, model.accountsByID[lastSavedCategoryID] != nil else { return nil }
        return MoneyUpCategoryBadge(
            systemImage: MoneyUpCategorySymbol.symbol(for: lastSavedCategoryID, accountsByID: model.accountsByID),
            tint: MoneyUpCategorySymbol.tint(for: lastSavedCategoryID),
            size: 24
        )
    }

    /// The confirmation names the money that was just posted and offers Undo.
    func savedEntryBanner(entryID lastSavedEntryID: UUID) -> some View {
        // At accessibility sizes the confirmation takes its own line and the
        // actions follow beneath it: in one row the amount was cut to "…".
        let stacked = dynamicTypeSize >= .xxLarge
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 4))
        return VStack(alignment: .leading, spacing: 4) {
            layout {
                Label {
                    QuickLogSavedSummary(
                        title: showsUndoneConfirmation ? "quick_log.removed" : "quick_log.saved",
                        amount: lastSavedAmountLabel,
                        badge: savedCategoryBadge
                    )
                } icon: {
                    QuickLogSavedGlyph(entryID: lastSavedEntryID, isUndone: showsUndoneConfirmation)
                }
                .foregroundStyle(.primary)
                if !stacked { Spacer(minLength: 2) }
                if !showsUndoneConfirmation {
                    savedControls(id: lastSavedEntryID, stacked: stacked)
                }
            }
            if model.canReviewSpending, !showsUndoneConfirmation, expandedSaveID == lastSavedEntryID {
                Divider()
                savedEntryActions(id: lastSavedEntryID)
                    .transition(accessibilityReduceMotion ? .identity : .opacity)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        // The container (never the amount as a value) settles back to
        // full size once per new save; Reduce Motion keeps it still.
        .modifier(QuickLogSavedBannerPulse(entryID: lastSavedEntryID))
        .task(id: expandedSaveID == nil && !isNamingFavourite && openingSavedEntryID == nil
              && !showsUndoneConfirmation && !isUndoing && !isSaving ? lastSavedEntryID : nil) {
            await dismissSavedBannerIfIdle(lastSavedEntryID)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .transition(
            MoneyUpMotion.confirmationTransition(
                reduceMotion: accessibilityReduceMotion
            )
        )
    }

    private func savedControls(id: UUID, stacked: Bool) -> some View {
        let expanded = expandedSaveID == id
        return HStack(spacing: stacked ? 14 : 4) {
            if stacked { Spacer(minLength: 0) }
            Button {
                Task { await undo(entryID: id) }
            } label: {
                Text("action.undo")
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Color.accentColor)
            .accessibilityIdentifier("log-undo")
            if model.canReviewSpending {
                Button {
                    withAnimation(MoneyUpMotion.animation(for: .stateChange, reduceMotion: accessibilityReduceMotion)) {
                        expandedSaveID = expanded ? nil : id
                    }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "ellipsis")
                        .font(.body.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(Text(LocalizedStringKey(expanded ? "save_review.collapse" : "save_review.more")))
                .accessibilityIdentifier("log-saved-more")
            }
            Button {
                updateSavedEntry(nil)
            } label: {
                Image(systemName: "xmark")
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("action.close")
        }
        .buttonStyle(MoneyUpPressableButtonStyle())
        .disabled(isUndoing || isSaving || openingSavedEntryID != nil)
    }

    /// A capture made while locked that could not open automatically because
    /// this form already holds typed input. One line, two actions, gone the
    /// moment it is opened or discarded. It never appears anywhere else.
    var pendingCaptureBanner: some View {
        PendingCaptureBanner(
            count: model.pendingLockedCaptureCount,
            isBusy: isSaving || isClearingDraft || model.isWorking,
            open: { Task { await openPendingCapture() } },
            discard: { Task { await discardPendingCaptures() } }
        )
    }

    @MainActor
    func openPendingCapture() async {
        do { try await model.reviewPendingLockedCapturesForBackup() }
        catch { errorMessage = safeUserMessage(for: error, context: .save) }
    }

    @MainActor
    func discardPendingCaptures() async {
        do { try await model.discardPendingLockedCaptures() }
        catch { errorMessage = safeUserMessage(for: error, context: .save) }
    }
}

/// A concrete view type keeps SwiftUI's value copying simple for a banner
/// that carries its own confirmation dialog.
struct PendingCaptureBanner: View {
    let count: Int
    let isBusy: Bool
    let open: () -> Void
    let discard: () -> Void
    @State private var isConfirmingDiscard = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.down.fill")
                .foregroundStyle(Color.moneyUpWarning)
            Text(String(format: AppLocalization.string("capture.waiting_format"), count))
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            Button("backup.review_pending_captures", action: open)
                .fontWeight(.semibold)
                .disabled(isBusy)
                .accessibilityIdentifier("log-open-pending-capture")
            Button {
                isConfirmingDiscard = true
            } label: {
                Image(systemName: "trash")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
            .accessibilityLabel("capture.discard_pending")
            .accessibilityIdentifier("log-discard-pending-captures")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .confirmationDialog(
            "capture.discard_pending",
            isPresented: $isConfirmingDiscard,
            titleVisibility: .visible
        ) {
            Button("capture.discard_pending", role: .destructive, action: discard)
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("capture.discard_pending_detail")
        }
    }
}

/// Why Save is dimmed, said by VoiceOver with the button: a sighted person
/// sees the empty field or the placeholder, a VoiceOver user otherwise hears
/// only "dimmed".
enum QuickLogSaveBlocker: Equatable {
    case busy, smartEntry, amount, account, category, split, allowance, destination, receivedAmount

    var messageKey: String {
        switch self {
        case .busy: "quick_log.save_blocked.busy"
        case .smartEntry: "quick_log.save_blocked.smart_entry"
        case .amount: "quick_log.resolve.amount"
        case .account: "quick_log.save_blocked.account"
        case .category: "quick_log.save_blocked.category"
        case .split: "quick_log.resolve.split"
        case .allowance: "quick_log.restricted_source_rule"
        case .destination: "quick_log.resolve.destination"
        case .receivedAmount: "quick_log.resolve.receivedAmount"
        }
    }
}

/// Only a real, ongoing write can show activity. A completed or cancelled
/// write always restores the normal label, even before the delay task resets.
enum LogSavePresentation: Equatable {
    case idle, waiting, progress, stationary

    static func resolve(isSaving: Bool, delayElapsed: Bool, reduceMotion: Bool) -> Self {
        guard isSaving else { return .idle }
        guard delayElapsed else { return .waiting }
        return reduceMotion ? .stationary : .progress
    }
}

private struct LogSaveButton: View {
    @Environment(\.moneyUpReduceMotion) private var reduceMotion
    let isSaving: Bool
    let canSave: Bool
    let save: () -> Void
    @State private var delayElapsed = false

    var body: some View {
        let state = LogSavePresentation.resolve(
            isSaving: isSaving, delayElapsed: delayElapsed, reduceMotion: reduceMotion
        )
        Button(action: save) {
            // Reserve the original height, even at large Dynamic Type.
            Label("action.save", systemImage: "checkmark.circle.fill")
                .opacity(state == .progress || state == .stationary ? 0 : 1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(.moneyUpAction)
        .disabled(!canSave || isSaving)
        .accessibilityLabel("action.save")
        // The disabled button style would also dim the status glyph.
        // Keep it legible while leaving the button as the only control.
        .overlay {
            indicator(state)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .task(id: isSaving) {
            delayElapsed = false
            guard isSaving else { return }
            do {
                try await Task.sleep(for: .milliseconds(180))
                try Task.checkCancellation()
                withAnimation(MoneyUpMotion.animation(for: .press, reduceMotion: reduceMotion)) {
                    delayElapsed = true
                }
            } catch {
                // The save finished or the bar left the screen.
            }
        }
    }

    @ViewBuilder
    private func indicator(_ state: LogSavePresentation) -> some View {
        switch state {
        case .progress:
            ProgressView().controlSize(.regular).tint(.primary)
        case .stationary:
            Image(systemName: "hourglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
        case .waiting, .idle:
            EmptyView()
        }
    }
}

/// Save pinned above the keyboard, with a keyboard-dismiss control beside it
/// while a field is focused. Shared by Log and the transaction editor so the
/// primary action sits in the same thumb zone on both. The system keyboard
/// toolbar does not render in every configuration, so neither action may
/// depend on it.
struct LogSaveBar: View {
    let canSave: Bool
    var blocker: QuickLogSaveBlocker?
    let isSaving: Bool
    let showsKeyboardDismiss: Bool
    let save: () -> Void
    let dismissKeyboard: () -> Void
    /// Log keeps "log-save"; the transaction editor names its own bar so a
    /// UI test never matches the Save of a screen underneath.
    var saveIdentifier = "log-save"

    /// Spoken with the dimmed button; empty while Save is available.
    private var blockedValue: Text {
        if isSaving { return Text("action.saving") }
        guard !canSave, let blocker else { return Text(verbatim: "") }
        return Text(LocalizedStringKey(blocker.messageKey))
    }

    var body: some View {
        HStack(spacing: 10) {
            LogSaveButton(isSaving: isSaving, canSave: canSave, save: save)
                .accessibilityValue(blockedValue)
                .accessibilityIdentifier(saveIdentifier)
            if showsKeyboardDismiss {
                Button(action: dismissKeyboard) {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.body.weight(.semibold))
                        .frame(width: 50, height: 50)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("action.hide_keyboard")
                .accessibilityIdentifier("log-dismiss-keyboard")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background { Color.moneyUpBackground }
    }
}

/// What the Saved banner confirms: "Saved", the amount posted, and the
/// category glyph. One line where it fits; otherwise the amount takes a line
/// of its own and shrinks before it would ever be cut. The glyph alone says
/// where the money went: a name here would crowd out the amount.
struct QuickLogSavedSummary: View {
    let title: LocalizedStringKey
    let amount: String?
    let badge: MoneyUpCategoryBadge?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Text(title)
                if let amount {
                    Text(verbatim: "·").foregroundStyle(.moneyUpSecondary)
                    amountText(amount)
                }
                badge
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                HStack(spacing: 6) {
                    if let amount {
                        amountText(amount)
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                    }
                    badge
                }
            }
        }
    }

    private func amountText(_ amount: String) -> some View {
        // Amounts never animate: this is the exact figure posted.
        Text(maskingAmounts: amount)
            .fontWeight(.semibold)
            .monospacedDigit()
    }
}

/// The Saved banner's glyph. It bounces once for each new save, so a second
/// save in a row is visibly new, and turns into the undo arrow once the entry
/// is removed. The in-app Reduce Motion setting stops the bounce; the system
/// setting already tones symbol effects down.
struct QuickLogSavedGlyph: View {
    let entryID: UUID
    let isUndone: Bool
    @Environment(\.moneyUpReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: isUndone ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill")
            .foregroundStyle(isUndone ? Color.secondary : Color.moneyUpPositive)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? nil : entryID)
    }
}

/// The Saved banner's confirmation pulse. On each new save while the banner
/// is showing (a new entry id), the material container dips to 97% and
/// settles back to full size with the governed confirmation motion, so a
/// second save in a row is visibly new. Its first appearance is the banner's
/// own transition, so nothing pulses then. Only the container scales: the
/// amount inside is already final and is never animated as a value. Reduce
/// Motion (the system setting or MoneyUp's own) holds it at full size.
struct QuickLogSavedBannerPulse: ViewModifier {
    static let settledScale: CGFloat = 1
    static let pulseScale: CGFloat = 0.97

    let entryID: UUID
    @Environment(\.moneyUpReduceMotion) private var reduceMotion

    static func scale(isPulsing: Bool, reduceMotion: Bool) -> CGFloat {
        isPulsing && !reduceMotion ? pulseScale : settledScale
    }

    func body(content: Content) -> some View {
        content.phaseAnimator([false, true], trigger: entryID) { banner, isPulsing in
            banner.scaleEffect(Self.scale(isPulsing: isPulsing, reduceMotion: reduceMotion))
        } animation: { _ in
            MoneyUpMotion.animation(for: .confirmation, reduceMotion: reduceMotion)
        }
    }
}
