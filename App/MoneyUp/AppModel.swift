import Foundation
import MoneyUpCore
import MoneyUpPersistence
import Observation
import SwiftUI
import UIKit
import WidgetKit

struct PreparedJournalReports: Sendable {
    let reports: [ReportPeriod: PeriodReport]
    let previousMonthToDateExpense: Money?
    let currentMonthToDateExpense: Money?
    let monthToDateHasUnconvertedActivity: Bool
}

/// Complete closed-month budget actuals prepared from the normalized journal
/// index. The tags prevent a month rollover or reporting-zone change from
/// silently reusing civil-month totals produced under different boundaries.
struct ClosedMonthBudgetProjection: Sendable {
    let reportingTimeZoneIdentifier: String
    let currentMonthStart: Date
    let coverageStart: Date
    let currency: CurrencyCode
    let monthlySpending: [MonthlyBudgetSpending]
}

struct BudgetPurposeOverview: Equatable {
    let effectivePurposeByID: [UUID: BudgetPurpose]
    let reviewCount: Int
}

@MainActor
@Observable
final class AppModel {
    enum State: Equatable {
        case launching
        case locked
        case onboarding
        case ready
        case failed(String)
    }
    enum StartupFailureKind: Equatable, Sendable {
        case missingDeviceBoundKey
    }

    struct MonthToDateExpenseComparison: Sendable {
        let previous: Money
        let current: Money
        let holdsUnconvertedActivity: Bool
    }

    struct EstimatedNetWorth: Equatable, Sendable {
        let total: Money
        let conversionAsOf: Date
        let conversionAsOfDayKey: Int
        let evidence: [NetWorthConversionEvidence]
    }

    struct TransactionImportResult: Equatable {
        let imported: Int
        let duplicates: Int
        let skipped: Int
        let categoriesCreated: Int
    }

    struct HistoryPageResult: Sendable {
        let entries: [JournalEntry]
        let nextCursor: JournalEntryPageCursor?
        let attachmentMatchesByEntryID: [UUID: ReceiptAttachmentSearchMatch]

        init(
            entries: [JournalEntry],
            nextCursor: JournalEntryPageCursor?,
            attachmentMatchesByEntryID: [UUID: ReceiptAttachmentSearchMatch] = [:]
        ) {
            self.entries = entries
            self.nextCursor = nextCursor
            self.attachmentMatchesByEntryID = attachmentMatchesByEntryID
        }
    }

    enum InvestmentOpeningTreatment: String, CaseIterable, Identifiable {
        case deductFromCash
        case cashAlreadyExcludesPosition

        var id: String { rawValue }
    }

    struct PendingQuickLogCommit {
        let id: UUID
        let generation: Int
        let task: Task<Void, Error>
    }

    struct EditableMoneySnapshot {
        let source: Money
        let destination: Money?
    }

    enum BookLoadMode {
        /// Normal unlock/recovery keeps readable records available and reports
        /// damaged rows for the recovery UI.
        case recovering
        /// Restore validation never repairs or discards a convenience record.
        /// It is all-or-nothing unless a confirmed preview keeps damaged rows.
        case restoreValidation(RestoreDamagePolicy)
        /// Rebuilds UI state after the original snapshot is put back without
        /// allowing recovery conveniences to rewrite any restored byte.
        case rollbackRecovery

        var updatesPreferences: Bool {
            switch self {
            case .recovering: return true
            case .restoreValidation, .rollbackRecovery: return false
            }
        }

        var rejectsRecoveryIssues: Bool {
            switch self {
            case let .restoreValidation(damage): return damage == .reject
            case .recovering, .rollbackRecovery: return false
            }
        }

        var removesMalformedDraft: Bool {
            switch self {
            case .recovering: return true
            case .restoreValidation, .rollbackRecovery: return false
            }
        }

        var observesCancellationWhileLoading: Bool {
            switch self {
            case .recovering, .restoreValidation: return true
            case .rollbackRecovery: return false
            }
        }

        var persistsBudgetTimelineMigration: Bool {
            switch self {
            case .recovering, .restoreValidation: return true
            case .rollbackRecovery: return false
            }
        }

        var loadsCompleteBudgetAttributions: Bool {
            switch self {
            case .restoreValidation: return true
            case .recovering, .rollbackRecovery: return false
            }
        }
    }

    struct BudgetTreeCacheEntry {
        let currency: CurrencyCode
        let month: BudgetMonth
        let revision: UInt64
        let result: Result<BudgetTree, Error>
    }

    let services: AppModelServices
    var cloudBackupController: CloudBackupController? = CloudBackupController.configured()

    var state: State = .launching {
        // A closed, failed or relaunching book is never merely covered.
        didSet { if state != .ready { endScreenLock() } }
    }
    /// Semantic startup failure used to expose only the recovery operations
    /// that are safe without a live SQLCipher key.
    var startupFailureKind: StartupFailureKind?
    /// One generic, non-financial completion queued when restore replaces a
    /// recovery hierarchy. The surviving ready hierarchy consumes it once
    /// after appearance so a root transition cannot preempt it.
    var pendingRestoreCompletionAnnouncement: String? = nil
    /// Keeps decoded financial UI opaque while an auto-lock request waits for
    /// an atomic mutation to reach its durable boundary. Once the mutation
    /// drains, `lock()` clears decoded state before removing this cover.
    var requiresAuthenticationPrivacyCover = false
    /// The auto-lock delay covers the open book instead of closing it
    /// (AppModelScreenLock.swift). Manual Lock still closes the book.
    var isScreenLocked = false
    /// While covered, a widget, control or Shortcut request opens Log alone.
    var isLogOnlyAccess = false
    @ObservationIgnored var isScreenAuthenticationInProgress = false
    @ObservationIgnored let reportingCalendarCache = ReportingCalendarCache()
    @ObservationIgnored var screenAuthenticator: any ScreenAuthenticating = DeviceOwnerScreenAuthenticator()
    var profile: UserProfile? {
        didSet {
            if !Self.preservesFinancialProjection(previous: oldValue, updated: profile) {
                journalProjectionRevision &+= 1
                journalDerivedRefreshIssue = nil
                budgetProjectionIssue = nil
                if oldValue?.baseCurrency != profile?.baseCurrency
                    || oldValue?.reportingTimeZoneIdentifier != profile?.reportingTimeZoneIdentifier {
                    closedMonthBudgetProjection = nil
                }
                invalidateDerivedData()
                budgetTreeCache = nil
            }
            refreshMoneyDisplayPolicy()
            refreshBudgetWidgetSnapshot()
        }
    }
    var accounts: [LedgerAccount] {
        get { services.ledger.accounts }
        set {
            let oldShape = services.ledger.accounts.map(Self.ledgerShape).sorted()
            services.ledger.accounts = newValue
            journalProjectionRevision &+= 1
            let newShape = newValue.map(Self.ledgerShape).sorted()
            if oldShape != newShape { closedMonthBudgetProjection = nil }
            services.ledger.accountsByID = Dictionary(
                newValue.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            invalidateDerivedData()
            refreshMoneyDisplayPolicy()
        }
    }
    /// Maintained once per account mutation so transaction rows and other hot
    /// view paths never rebuild an O(accounts) lookup table per rendered row.
    var accountsByID: [UUID: LedgerAccount] {
        get { services.ledger.accountsByID }
        set { services.ledger.accountsByID = newValue }
    }
    /// A deliberately bounded recent-activity cache. Production startup never
    /// fills this with the complete journal; History and Calendar query the
    /// encrypted chronological index directly.
    var entries: [JournalEntry] {
        get { services.ledger.entries }
        set {
            services.ledger.entries = newValue
            if retainsCompleteJournal { invalidateDerivedData() }
            refreshBudgetWidgetSnapshot()
        }
    }
    var journalEntryCount: Int {
        get { services.ledger.journalEntryCount }
        set { services.ledger.journalEntryCount = newValue }
    }
    /// Qualifies both the bounded `entries` cache and `journalEntryCount`.
    /// False means callers must present an unavailable/loading state rather
    /// than interpreting an empty cache as an empty durable journal.
    var journalRecentEntriesAreCurrent: Bool {
        get { services.ledger.journalRecentEntriesAreCurrent }
        set { services.ledger.journalRecentEntriesAreCurrent = newValue }
    }
    var budgetNodes: [BudgetNode] {
        get { services.planning.budgetNodes }
        set {
            services.planning.budgetNodes = newValue
            budgetNodesRevision &+= 1
            budgetTreeCache = nil
            refreshBudgetWidgetSnapshot()
        }
    }
    var scheduledTransactions: [ScheduledTransaction] {
        get { services.planning.scheduledTransactions }
        set {
            services.planning.scheduledTransactions = newValue
            refreshBudgetWidgetSnapshot()
        }
    }
    var investmentHoldings: [InvestmentHolding] {
        get { services.assets.investmentHoldings }
        set {
            services.assets.investmentHoldings = newValue
            refreshMoneyDisplayPolicy()
        }
    }
    var savingsGoals: [SavingsGoal] {
        get { services.planning.savingsGoals }
        set { services.planning.savingsGoals = newValue }
    }
    var loanPlans: [LoanPlan] {
        get { services.planning.loanPlans }
        set { services.planning.loanPlans = newValue }
    }
    var allowancePlans: [AllowancePlan] {
        get { services.planning.allowancePlans }
        set {
            services.planning.allowancePlans = newValue
            refreshBudgetWidgetSnapshot()
        }
    }
    /// Blob-free attachment inventory. Image bytes are never retained by the
    /// application model and are fetched only for a selected History row.
    var receiptAttachmentMetadata: [ReceiptAttachmentMetadata] {
        get { services.capture.receiptAttachmentMetadata }
        set { services.capture.receiptAttachmentMetadata = newValue }
    }
    var exchangeRates: [DatedExchangeRate] {
        get { services.assets.exchangeRates }
        set {
            services.assets.exchangeRates = newValue
            refreshMoneyDisplayPolicy()
        }
    }
    var netWorthSnapshots: [NetWorthSnapshot] {
        get { services.assets.netWorthSnapshots }
        set { services.assets.netWorthSnapshots = newValue }
    }
    var isWorking = false
    /// True only while an archive may replace the authoritative book. Model
    /// setters can decode candidate state behind this boundary without
    /// publishing mixed widget or deep-link state to another process/view.
    var isBookReplacementInProgress = false
    private(set) var requestedQuickLogRequest: QuickLogRouteRequest? = nil {
        // While covered, a widget, control or Shortcut request opens Log alone.
        didSet { if requestedQuickLogRequest != nil { beginLogOnlyAccess() } }
    }
    var presentedQuickLogRequest: QuickLogRouteRequest? = nil
    private var nextQuickLogRequestID: UInt64 = 0
    var requestedQuickLogMode: QuickLogLaunchMode? {
        get { services.capture.requestedQuickLogMode }
        set {
            guard newValue == nil
                    || !quickActionRouteBroker.isAuthoritativeBoundaryActive else {
                return
            }
            services.capture.requestedQuickLogMode = newValue
            guard let newValue else {
                requestedQuickLogRequest = nil
                presentedQuickLogRequest = nil
                return
            }
            nextQuickLogRequestID &+= 1
            requestedQuickLogRequest = QuickLogRouteRequest(
                id: nextQuickLogRequestID,
                ingressToken: quickActionRouteBroker.activeIngressToken ?? UUID(),
                requiresIngressAcknowledgement:
                    quickActionRouteBroker.activeIngressToken != nil,
                generation: quickActionRouteBroker.handoffGeneration,
                mode: newValue
            )
        }
    }
    var quickLogDraft: QuickLogDraft? {
        get { services.capture.quickLogDraft }
        set { services.capture.quickLogDraft = newValue }
    }
    var recoveryIssues: [String] {
        get { services.portability.recoveryIssues }
        set { services.portability.recoveryIssues = newValue }
    }
    var pendingLockedCaptureCount: Int {
        get { services.capture.pendingLockedCaptureCount }
        set { services.capture.pendingLockedCaptureCount = newValue }
    }

    var ledgerService: any LedgerServicing { services.ledger }
    var planningService: any PlanningServicing { services.planning }
    var assetsService: any AssetsServicing { services.assets }
    var portabilityService: any PortabilityServicing { services.portability }
    var captureService: any CaptureServicing { services.capture }
    var intelligenceService: IntelligenceService { services.intelligence }

    static func ledgerShape(_ account: LedgerAccount) -> String {
        "\(account.id.uuidString)|\(account.currency?.value ?? "-")"
    }

    var store: EncryptedRecordStore?
    let lockedCaptureStore: any LockedCaptureStoring
    /// Opt-in locked favourite labels; injected like the capture inbox so
    /// tests and restore validation never touch the process Keychain.
    let lockedFavouriteStore: any LockedFavouriteShortcutStoring
    let receiptRecognizer: ReceiptLineRecognizer
    let lifecycleHooks: AppModelLifecycleHooks
    let usesSharedPaymentInbox: Bool
    let databaseURLForErase: URL?
    let deleteDatabaseKey: @Sendable () throws -> Void
    let dataEraseIntent: DataEraseIntentAccess
    let quickActionRouteBroker: MoneyUpQuickActionRouteBroker
    let openDatabaseStore: DatabaseStoreOpener
    let openDatabaseStoreWithKey: DatabaseStoreWithKeyOpener
    let keyCliffRecoveryKeyAccess: KeyCliffRecoveryKeyAccess
    let keyCliffRecoveryResidueScavenger: @Sendable (URL) -> Void
    let restartAfterErase: Bool
    let budgetWidgetSnapshotStore: BudgetWidgetSnapshotStore
    let currentDate: @Sendable () -> Date
    @ObservationIgnored var unlockToFirstUsefulContentInterval:
        MoneyUpPerformanceInterval?
    let savingsGoalMutationSerializer = SavingsGoalMutationSerializer()
    let profileMutationSerializer = ProfileMutationSerializer()
    var quickLogDraftWriteTask: Task<Void, Never>?
    var quickLogCommit: PendingQuickLogCommit?
    var standaloneJournalMutationsInProgress = 0
    var scheduleMutationsInProgress = Set<UUID>()
    var scheduleEntryMatchesInProgress = Set<UUID>()
    var investmentMutationsInProgress = Set<UUID>()
    var lockedCapturePromotionInProgress = false
    var storeCloseTask: Task<Void, Never>?
    var autoLockTask: Task<Void, Never>?
    var automaticUnlockIsPending = true
    var quickLogPreparationRevision: UInt64 = 0
    @ObservationIgnored var widgetLifecycleRefresh = WidgetLifecycleRefreshState()
    /// First instant the scene stopped being active. iOS normally sends
    /// `.inactive` before `.background`; retaining the first instant prevents
    /// the second transition from silently extending the lock deadline.
    var leftActiveAt: Date?
    var storeGeneration = 0
    /// Monotonic authority epoch for the logical book held by `store`.
    ///
    /// A normal restore replaces the contents of the same store actor, so its
    /// physical generation alone cannot reject a read that began against the
    /// old book. Every book-scoped reader captures this revision and validates
    /// it again after each suspension before returning or publishing data.
    var logicalBookRevision: UInt64 = 0
    var lockAfterStart = false
    var isLifecycleMutationInProgress = false
    var manualJournalMutationIsActive = false
    var widgetSnapshotRefreshWasDeferred = false
    var lockAfterLifecycleMutation = false
    var lockAfterDisplayPreferenceWrite = false
    var goalMutationsInProgress = 0
    var goalMutationBarrierClosed = false
    var goalMutationDrainWaiters: [CheckedContinuation<Void, Never>] = []
    var isStarting = false
    var reportCache: [ReportPeriod: DerivedValue<PeriodReport>] = [:]
    var reportCacheDay: Date?
    var monthToDateComparisonCache: DerivedValue<MonthToDateExpenseComparison>?
    var monthToDateComparisonCacheDay: Date?
    var balanceCache: DerivedValue<[UUID: [CurrencyCode: Money]]>?
    var journalReferenceCounts: [UUID: Int] = [:]
    var journalReferenceCountsAreCurrent = false
    var invalidJournalEntryIDs = Set<UUID>()
    var investmentLinkedEntriesByID: [UUID: JournalEntry] = [:]
    var existingScheduledLinkedEntryIDs = Set<UUID>()
    var journalStoredEntryCount = 0
    var retainsCompleteJournal = false
    var journalDerivedRefreshTask: Task<Void, Never>?
    var journalDerivedRefreshTaskToken: UUID?
    var journalDerivedRefreshWasDeferred = false
    var journalDerivedRefreshIssue: DerivedValueIssue?
    var budgetProjectionIssue: DerivedValueIssue?
    var journalProjectionRevision: UInt64 = 0
    var widgetIntelligencePublication = WidgetIntelligencePublicationState()
    var exchangeRateMutationIsActive = false
    var exchangeRateMutationWaiters: [CheckedContinuation<Void, Never>] = []
    var budgetNodesRevision: UInt64 = 0
    var pendingDisplayPreferences: MoneyUpDisplayPreferences?
    var displayPreferenceRequest: UInt64 = 0
    var displayPreferenceWriteTask: Task<Void, Never>?
    var displayPreferenceFailure: Error?
    var budgetTreeCache: BudgetTreeCacheEntry?
    var budgetConfigurationTimeline: BudgetConfigurationTimeline?
    var budgetConfigurationTimelineInvalid = false
    var budgetConfigurationTimelineIssue: DerivedValueIssue?
    var budgetEntryAttributions: [UUID: BudgetEntryAttribution] = [:]
    var budgetAttributionCacheIsComplete = false
    var closedMonthBudgetProjection: ClosedMonthBudgetProjection?
    var budgetTreeCacheBuildCount = 0
    /// Test-visible evidence that a lazy mutation materialized the complete
    /// journal specifically to replay a later opening-carry checkpoint.
    var budgetJournalReplayReadCount = 0

    var isJournalMutationInProgress: Bool {
        manualJournalMutationIsActive
            || lockedCapturePromotionInProgress
            || (quickLogCommit?.generation == storeGeneration)
            || !scheduleMutationsInProgress.isEmpty
            || !scheduleEntryMatchesInProgress.isEmpty
            || !investmentMutationsInProgress.isEmpty
            || standaloneJournalMutationsInProgress > 0
    }

    init(
        dataEraseIntent: DataEraseIntentAccess = .production,
        quickActionRouteBroker: MoneyUpQuickActionRouteBroker = .shared
    ) {
        usesSharedPaymentInbox = true
        services = AppModelServices()
        lockedCaptureStore = LockedCaptureStore()
        lockedFavouriteStore = LockedFavouriteShortcutStore()
        receiptRecognizer = { data in
            try await ReceiptDocumentReader.recognize(data)
        }
        lifecycleHooks = .none
        databaseURLForErase = nil
        deleteDatabaseKey = { try DatabaseKeyStore.deleteKey() }
        self.dataEraseIntent = dataEraseIntent
        self.quickActionRouteBroker = quickActionRouteBroker
        openDatabaseStore = DatabaseStoreOpeners.production
        openDatabaseStoreWithKey = DatabaseStoreOpeners.productionWithKey
        keyCliffRecoveryKeyAccess = .production
        keyCliffRecoveryResidueScavenger = {
            KeyCliffRecoveryTransaction.scavengeUncommittedCandidate(for: $0)
        }
        restartAfterErase = true
        retainsCompleteJournal = false
        budgetWidgetSnapshotStore = BudgetWidgetSnapshotStore()
        currentDate = Date.init
    }

    /// Dependency-injected construction for app-level tests and previews.
    /// Production startup still owns key access, store opening, and recovery.
    init(
        store: EncryptedRecordStore,
        profile: UserProfile?,
        accounts: [LedgerAccount],
        entries: [JournalEntry] = [],
        budgetNodes: [BudgetNode] = [],
        scheduledTransactions: [ScheduledTransaction] = [],
        investmentHoldings: [InvestmentHolding] = [],
        receiptAttachments: [ReceiptAttachment] = [],
        exchangeRates: [DatedExchangeRate] = [],
        netWorthSnapshots: [NetWorthSnapshot] = [],
        savingsGoals: [SavingsGoal] = [],
        loanPlans: [LoanPlan] = [],
        allowancePlans: [AllowancePlan] = [],
        quickLogDraft: QuickLogDraft? = nil,
        lockedCaptureStore: any LockedCaptureStoring = LockedCaptureStore(),
        lockedFavouriteStore: any LockedFavouriteShortcutStoring = InMemoryLockedFavouriteShortcutStore(),
        receiptRecognizer: @escaping ReceiptLineRecognizer = { data in
            try await ReceiptDocumentReader.recognize(data)
        },
        lifecycleHooks: AppModelLifecycleHooks = .none,
        databaseURLForErase: URL? = nil,
        deleteDatabaseKey: @escaping @Sendable () throws -> Void = {},
        dataEraseIntent: DataEraseIntentAccess = .none,
        quickActionRouteBroker: MoneyUpQuickActionRouteBroker =
            MoneyUpQuickActionRouteBroker(),
        openDatabaseStore: @escaping DatabaseStoreOpener =
            DatabaseStoreOpeners.production,
        openDatabaseStoreWithKey: @escaping DatabaseStoreWithKeyOpener =
            DatabaseStoreOpeners.productionWithKey,
        keyCliffRecoveryKeyAccess: KeyCliffRecoveryKeyAccess = .unavailable,
        keyCliffRecoveryResidueScavenger: @escaping @Sendable (URL) -> Void = {
            KeyCliffRecoveryTransaction.scavengeUncommittedCandidate(for: $0)
        },
        restartAfterErase: Bool = false,
        retainsCompleteJournal: Bool = true,
        budgetWidgetSnapshotStore: BudgetWidgetSnapshotStore = BudgetWidgetSnapshotStore(),
        budgetConfigurationTimeline: BudgetConfigurationTimeline? = nil,
        budgetEntryAttributions: [UUID: BudgetEntryAttribution] = [:],
        currentDate: @escaping @Sendable () -> Date = Date.init,
        services: AppModelServices? = nil
    ) {
        usesSharedPaymentInbox = false
        self.services = services ?? AppModelServices()
        self.lockedCaptureStore = lockedCaptureStore
        self.lockedFavouriteStore = lockedFavouriteStore
        self.receiptRecognizer = receiptRecognizer
        self.lifecycleHooks = lifecycleHooks
        self.databaseURLForErase = databaseURLForErase
        self.deleteDatabaseKey = deleteDatabaseKey
        self.dataEraseIntent = dataEraseIntent
        self.quickActionRouteBroker = quickActionRouteBroker
        self.openDatabaseStore = openDatabaseStore
        self.openDatabaseStoreWithKey = openDatabaseStoreWithKey
        self.keyCliffRecoveryKeyAccess = keyCliffRecoveryKeyAccess
        self.keyCliffRecoveryResidueScavenger = keyCliffRecoveryResidueScavenger
        self.restartAfterErase = restartAfterErase
        self.budgetWidgetSnapshotStore = budgetWidgetSnapshotStore
        self.currentDate = currentDate
        self.budgetConfigurationTimeline = budgetConfigurationTimeline
        self.budgetEntryAttributions = budgetEntryAttributions
        budgetAttributionCacheIsComplete = retainsCompleteJournal
        self.store = store
        storeGeneration = 1
        self.profile = profile
        self.accounts = accounts
        accountsByID = Dictionary(
            accounts.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.entries = entries.sorted { $0.occurredAt > $1.occurredAt }
        investmentLinkedEntriesByID = Dictionary(
            uniqueKeysWithValues: entries.map { ($0.id, $0) }
        )
        existingScheduledLinkedEntryIDs = Set(entries.map(\.id))
        journalEntryCount = entries.count
        journalStoredEntryCount = entries.count
        self.retainsCompleteJournal = retainsCompleteJournal
        journalRecentEntriesAreCurrent = retainsCompleteJournal
        self.budgetNodes = budgetNodes
        self.scheduledTransactions = scheduledTransactions
        self.investmentHoldings = investmentHoldings
        receiptAttachmentMetadata = receiptAttachments.map(ReceiptAttachmentMetadata.init)
        self.exchangeRates = exchangeRates
        self.netWorthSnapshots = netWorthSnapshots.sorted { $0.capturedAt > $1.capturedAt }
        self.savingsGoals = savingsGoals
        self.loanPlans = loanPlans
        self.allowancePlans = allowancePlans
        self.quickLogDraft = quickLogDraft
        if profile == nil {
            state = .onboarding
            disableBudgetWidgetSnapshot()
        } else {
            state = .ready
            refreshBudgetWidgetSnapshot()
        }
    }

    /// A side-effect-free model used only to run the same domain load as the
    /// live app against a disposable encrypted database. In particular, it
    /// does not touch UserDefaults, Keychain, the capture inbox, or the live
    /// store while a restore candidate is being evaluated.
    init(
        restoreValidationStore: EncryptedRecordStore,
        lockedCaptureStore: any LockedCaptureStoring,
        receiptRecognizer: @escaping ReceiptLineRecognizer
    ) {
        usesSharedPaymentInbox = false
        services = AppModelServices()
        self.lockedCaptureStore = lockedCaptureStore
        self.lockedFavouriteStore = InMemoryLockedFavouriteShortcutStore()
        self.receiptRecognizer = receiptRecognizer
        lifecycleHooks = .none
        databaseURLForErase = nil
        deleteDatabaseKey = {}
        dataEraseIntent = .none
        quickActionRouteBroker = MoneyUpQuickActionRouteBroker()
        openDatabaseStore = DatabaseStoreOpeners.production
        openDatabaseStoreWithKey = DatabaseStoreOpeners.productionWithKey
        keyCliffRecoveryKeyAccess = .unavailable
        keyCliffRecoveryResidueScavenger = {
            KeyCliffRecoveryTransaction.scavengeUncommittedCandidate(for: $0)
        }
        restartAfterErase = false
        budgetWidgetSnapshotStore = BudgetWidgetSnapshotStore(defaults: nil)
        currentDate = Date.init
        store = restoreValidationStore
        storeGeneration = 1
        retainsCompleteJournal = false
    }
}

extension AppModel {
    var userAccounts: [LedgerAccount] {
        accounts.filter {
            ($0.kind == .asset || $0.kind == .liability)
                && $0.systemRole == nil
                && !$0.isArchived
        }
    }

    var hasJournalEntries: Bool {
        journalRecentEntriesAreCurrent && journalEntryCount > 0
    }

    var recoveryIssueCount: Int { recoveryIssues.count }

    var lockedCaptureInboxIsUnrecoverable: Bool {
        recoveryIssues.contains("locked_captures/unrecoverable")
    }

    /// Compatibility/read-only inventory for app tests and count badges. The
    /// value intentionally contains metadata only, never image bytes.
    var receiptAttachments: [ReceiptAttachmentMetadata] {
        receiptAttachmentMetadata
    }

    var recoveryIssueSummaries: [String] {
        safeRecoveryIssueSummaries(recoveryIssues)
    }

    /// Includes archived financial accounts for balances, net worth, and
    /// historical explanations. New-entry/default pickers use `userAccounts`.
    var allUserAccounts: [LedgerAccount] {
        accounts.filter { $0.kind == .asset || $0.kind == .liability }
    }

    var expenseCategories: [LedgerAccount] {
        accounts.filter { $0.kind == .expense && !$0.isArchived }
    }

    var incomeCategories: [LedgerAccount] {
        accounts.filter { $0.kind == .income && !$0.isArchived }
    }

    var manageableLedgerItems: [LedgerAccount] {
        accounts.filter {
            $0.systemRole == nil
                && ($0.kind == .asset
                    || $0.kind == .liability
                    || $0.kind == .expense
                    || $0.kind == .income)
        }
    }

    var reportingCalendar: Calendar {
        reportingCalendarCache.calendar(
            timeZoneIdentifier: profile?.reportingTimeZoneIdentifier
                ?? TimeZone.current.identifier
        )
    }

    /// User-authored timestamps are displayed and edited in the device's
    /// current civil time. Reporting boundaries remain independently fixed by
    /// `reportingCalendar`, so travel never rewrites historical instants.
    var captureCalendar: Calendar {
        FinancialPeriodBoundary.gregorianCalendar(
            timeZoneIdentifier: TimeZone.autoupdatingCurrent.identifier
        )
    }
}

/// Month grids and list rows read the reporting calendar per cell; building a
/// time-zone calendar each time was measurable. One calendar per zone.
@MainActor
final class ReportingCalendarCache {
    private var identifier: String?
    private var calendar = Calendar(identifier: .gregorian)

    func calendar(timeZoneIdentifier: String) -> Calendar {
        if identifier != timeZoneIdentifier {
            calendar = FinancialPeriodBoundary.gregorianCalendar(timeZoneIdentifier: timeZoneIdentifier)
            identifier = timeZoneIdentifier
        }
        return calendar
    }
}
