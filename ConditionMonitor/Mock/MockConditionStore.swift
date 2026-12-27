import Foundation
import Observation
import OSLog
import SwiftData

@Observable
final class MockConditionStore {
    nonisolated private static let logger = Logger(subsystem: "org.example.ConditionMonitor", category: "ConditionStore")

    private enum DefaultsKey {
        static let initialDisplayMode = "condition_monitor.initial_display_mode"
        static let displayMode = "condition_monitor.display_mode"
        static let nameTagDisplayMode = "condition_monitor.nametag_display_mode"
        static let sleepGoalHours = "condition_monitor.sleep_goal_hours"
        static let selectedCasualMessageId = "condition_monitor.casual.selected_id"
        static let isManualCasualMessage = "condition_monitor.casual.is_manual"
        static let lastAutoMessageId = "condition_monitor.casual.last_auto_id"
        static let lastStateKey = "condition_monitor.casual.last_state_key"
        static let lastAutoSelectedAt = "condition_monitor.casual.last_auto_selected_at"
        static let hasCompletedOnboarding = "condition_monitor.onboarding.completed"
        static let hasRequestedHealthKitAuthorization = "condition_monitor.healthkit.has_requested_auth"
        static let lastAutoRefreshAttemptAt = "condition_monitor.healthkit.last_auto_refresh_attempt_at"
        static let lastSuccessfulHealthKitFetchAt = "condition_monitor.healthkit.last_successful_fetch_at"
        static let lastObserverNotificationAt = "condition_monitor.healthkit.last_observer_notification_at"
        static let lastObserverRefreshAt = "condition_monitor.healthkit.last_observer_refresh_at"
        static let lastObserverRefreshSucceeded = "condition_monitor.healthkit.last_observer_refresh_succeeded"
        static let lastObserverRefreshErrorMessage = "condition_monitor.healthkit.last_observer_refresh_error"
        static let observerNotificationCount = "condition_monitor.healthkit.observer_notification_count"
        static let previousSleepCycleBoundaryMinutes = "condition_monitor.scoring.prev_cycle_boundary_minutes"
        static let nameTagServerHost = "condition_monitor.nametag.wifi_host"
        static let nameTagFallbackHost = "condition_monitor.nametag.wifi_fallback_host"
        static let lastReachableNameTagHost = "condition_monitor.nametag.last_reachable_host"
        static let nameTagServerPort = "condition_monitor.nametag.wifi_port"
        static let nameTagAuthToken = "condition_monitor.nametag.wifi_auth_token"
        static let lastNameTagConnectionTestSucceeded = "condition_monitor.nametag.last_connection_test_succeeded"
        static let lastNameTagConnectionTestDate = "condition_monitor.nametag.last_connection_test_date"
        static let lastNameTagConnectionTestMessage = "condition_monitor.nametag.last_connection_test_message"
        static let lastNameTagSendDate = "condition_monitor.nametag.last_send_date"
        static let lastNameTagSendSucceeded = "condition_monitor.nametag.last_send_succeeded"
        static let lastNameTagSendResultMessage = "condition_monitor.nametag.last_send_result_message"
        static let nameTagAutoSyncEnabled = "condition_monitor.nametag.auto_sync_enabled"
        static let nameTagAutoSyncScope = "condition_monitor.nametag.auto_sync_scope"
        static let lastSentNameTagFingerprintData = "condition_monitor.nametag.last_sent_fingerprint"
        static let lastNameTagAutoSyncDate = "condition_monitor.nametag.last_auto_sync_date"
        static let lastNameTagAutoSyncSucceeded = "condition_monitor.nametag.last_auto_sync_succeeded"
        static let lastNameTagAutoSyncResultMessage = "condition_monitor.nametag.last_auto_sync_result_message"
        static let lastSuccessfulNameTagPostDate = "condition_monitor.nametag.last_successful_post_date"
    }

    nonisolated static let defaultAutoRefreshInterval: TimeInterval = 30 * 60
    nonisolated static let defaultNameTagAutoSyncCooldown: TimeInterval = 5 * 60

    private let userDefaults: UserDefaults
    private let tokenVault: any NameTagTokenVault
    private let modelContainer: ModelContainer
    private let modelContext: ModelContext
    private let healthDataProvider: any HealthDataProviderProtocol
    private let wifiSession: any WiFiNameTagHTTPSessionProtocol
    private var isResettingData = false
    private var dataResetGeneration: Int = 0
    private var hasPendingObserverFollowUpRefresh = false
    private var pendingObserverCompletionBoxes: [OnceCompletionBox] = []
    private var isHandlingObserverFollowUp = false
    private var isEnablingBackgroundDelivery = false

    var initialDisplayMode: DisplayMode {
        didSet {
            userDefaults.set(initialDisplayMode.rawValue, forKey: DefaultsKey.initialDisplayMode)
        }
    }

    var displayMode: DisplayMode {
        didSet {
            userDefaults.set(displayMode.rawValue, forKey: DefaultsKey.displayMode)
        }
    }

    var nameTagDisplayMode: DisplayMode {
        didSet {
            userDefaults.set(nameTagDisplayMode.rawValue, forKey: DefaultsKey.nameTagDisplayMode)
        }
    }

    var sleepGoalHours: Double {
        didSet {
            userDefaults.set(sleepGoalHours, forKey: DefaultsKey.sleepGoalHours)
            if !isResettingData, let snapshot = healthDataSnapshot, snapshot.overallErrorMessage == nil {
                recalculateFromExistingSnapshot(
                    snapshot,
                    evaluationDate: lastEvaluatedAt ?? .now,
                    calendar: .current,
                    saveToHistory: false,
                    trigger: lastSuccessfulRefreshTrigger
                )
            }
        }
    }

    private(set) var profile: UserProfile

    var lastUpdatedAt: Date
    var dataStatusSummary: String

    // Stage 3〜5: HealthKit 実データ取得・推定状態・オンボーディング・自動更新
    var healthDataSnapshot: HealthDataSnapshot?
    var isLoadingHealthKit: Bool = false
    var isAutoRefreshing: Bool = false
    var lastRefreshTrigger: RefreshTrigger?
    private(set) var lastSuccessfulRefreshTrigger: RefreshTrigger?
    var hasRequestedHealthKitAuthorization: Bool = false {
        didSet {
            if !isResettingData {
                userDefaults.set(hasRequestedHealthKitAuthorization, forKey: DefaultsKey.hasRequestedHealthKitAuthorization)
            }
        }
    }
    var lastHealthKitFetchDate: Date?
    var lastAutoRefreshAttemptDate: Date?
    var healthKitErrorMessage: String?

    // Stage 6: HealthKit Observer & Background Delivery 状態
    private(set) var observationSnapshot: HealthKitObservationSnapshot
    private(set) var lastObserverNotificationDate: Date?
    private(set) var lastObserverRefreshDate: Date?
    private(set) var lastObserverRefreshSucceeded: Bool?
    private(set) var lastObserverRefreshErrorMessage: String?
    private(set) var observerNotificationCount: Int = 0

    var hasCompletedOnboarding: Bool {
        didSet {
            userDefaults.set(hasCompletedOnboarding, forKey: DefaultsKey.hasCompletedOnboarding)
        }
    }

    private(set) var personalBaseline: PersonalBaselineSummary
    private(set) var currentSleepCycleBoundary: SleepCycleBoundaryResult?
    private var previousSleepCycleBoundaryMinutes: Double?
    private(set) var lastEvaluatedAt: Date?
    private(set) var currentEvaluationTargetDate: Date?
    private(set) var evaluationErrorMessage: String?
    private(set) var hasFreshEvaluationResult: Bool = false

    var hasAnyFetchedHealthSample: Bool {
        guard let snapshot = healthDataSnapshot else { return false }
        return snapshot.metricSummaries.contains { summary in
            if case .available = summary.status {
                return true
            }
            return false
        }
    }

    private(set) var fatigueSnapshot: MetricSnapshot
    private(set) var sleepinessSnapshot: MetricSnapshot
    private(set) var recentFatigueTrend: RecentFatigueTrendSnapshot
    private(set) var estimateHistory: [ConditionEstimateHistoryItem]
    private(set) var dailyHistory: [DailyScorePoint]
    var correctionHistory: [CorrectionHistoryItem]

    var casualMessages: [CasualMessageItem]
    var autoSelectedCasualMessageId: String
    var selectedCasualMessageId: String {
        didSet {
            userDefaults.set(selectedCasualMessageId, forKey: DefaultsKey.selectedCasualMessageId)
        }
    }
    var isManualCasualMessage: Bool {
        didSet {
            userDefaults.set(isManualCasualMessage, forKey: DefaultsKey.isManualCasualMessage)
        }
    }

    private(set) var lastStateKey: String?
    private(set) var lastAutoSelectedAt: Date?

    let placeholderNameTagTransport: NameTagTransportProtocol = PlaceholderNameTagTransport()

    var nameTagServerHost: String {
        didSet {
            guard !isResettingData else { return }
            userDefaults.set(nameTagServerHost, forKey: DefaultsKey.nameTagServerHost)
            if oldValue != nameTagServerHost {
                clearNameTagConnectionTestState()
            }
        }
    }

    var nameTagFallbackHost: String {
        didSet {
            guard !isResettingData else { return }
            userDefaults.set(nameTagFallbackHost, forKey: DefaultsKey.nameTagFallbackHost)
            if oldValue != nameTagFallbackHost {
                clearNameTagConnectionTestState()
            }
        }
    }

    var nameTagFallbackHostValidationError: String? {
        NameTagWiFiConfiguration.validationErrorMessage(for: nameTagFallbackHost, allowEmpty: true)
    }

    var nameTagServerPort: Int {
        didSet {
            guard !isResettingData else { return }
            if (1...65535).contains(nameTagServerPort) {
                nameTagPortValidationError = nil
            } else {
                nameTagPortValidationError = "ポート番号は 1〜65535 の範囲で入力してください。"
            }
            userDefaults.set(nameTagServerPort, forKey: DefaultsKey.nameTagServerPort)
            if oldValue != nameTagServerPort {
                clearNameTagConnectionTestState()
            }
        }
    }

    private(set) var nameTagPortValidationError: String?

    @discardableResult
    func updateNameTagPortInput(_ rawText: String) -> String {
        let digits = rawText.filter(\.isNumber)
        if let parsed = Int(digits), (1...65535).contains(parsed) {
            nameTagPortValidationError = nil
            nameTagServerPort = parsed
        } else {
            nameTagPortValidationError = "ポート番号は 1〜65535 の範囲で入力してください。"
            clearNameTagConnectionTestState()
        }
        return digits
    }

    var nameTagAuthToken: String {
        didSet {
            guard !isResettingData else { return }
            do {
                try tokenVault.write(nameTagAuthToken)
                userDefaults.removeObject(forKey: DefaultsKey.nameTagAuthToken)
                nameTagTokenStorageError = nil
            } catch {
                nameTagTokenStorageError = error.localizedDescription
            }
            if oldValue != nameTagAuthToken {
                clearNameTagConnectionTestState()
            }
        }
    }

    private(set) var nameTagTokenStorageError: String?
    private(set) var lastNameTagConnectionTestSucceeded: Bool?
    private(set) var lastNameTagConnectionTestDate: Date?
    private(set) var lastNameTagConnectionTestMessage: String?
    private(set) var lastNameTagSendDate: Date?
    private(set) var lastNameTagSendSucceeded: Bool?
    private(set) var lastNameTagSendResultMessage: String?
    private(set) var isTestingNameTagConnection: Bool = false
    private(set) var isSendingNameTag: Bool = false
    var isNameTagAutoSyncEnabled: Bool {
        didSet {
            guard !isResettingData else { return }
            userDefaults.set(isNameTagAutoSyncEnabled, forKey: DefaultsKey.nameTagAutoSyncEnabled)
        }
    }
    var nameTagAutoSyncScope: NameTagAutoSyncScope {
        didSet {
            guard !isResettingData else { return }
            userDefaults.set(nameTagAutoSyncScope.rawValue, forKey: DefaultsKey.nameTagAutoSyncScope)
        }
    }
    private(set) var lastNameTagAutoSyncDate: Date?
    private(set) var lastNameTagAutoSyncSucceeded: Bool?
    private(set) var lastNameTagAutoSyncResultMessage: String?
    private(set) var isAutoSyncingNameTag: Bool = false
    private(set) var lastSentNameTagFingerprint: NameTagPayloadFingerprint?
    private(set) var lastSuccessfulNameTagPostDate: Date?
    private(set) var lastReachableNameTagHost: String?

    var nameTagWiFiConfiguration: NameTagWiFiConfiguration {
        NameTagWiFiConfiguration(
            host: nameTagServerHost,
            fallbackHost: nameTagFallbackHost,
            port: nameTagServerPort,
            authToken: nameTagAuthToken
        )
    }

    var wifiNameTagTransport: WiFiNameTagTransport {
        WiFiNameTagTransport(
            configuration: nameTagWiFiConfiguration,
            defaultProfile: profile,
            lastConnectionSucceeded: lastNameTagConnectionTestSucceeded,
            preferredHost: lastReachableNameTagHost,
            session: wifiSession
        )
    }

    var nameTagTransport: NameTagTransportProtocol {
        wifiNameTagTransport
    }

    init(
        userDefaults: UserDefaults = .standard,
        tokenVault: any NameTagTokenVault = KeychainNameTagTokenVault(),
        modelContainer: ModelContainer? = nil,
        healthDataProvider: (any HealthDataProviderProtocol)? = nil,
        wifiSession: (any WiFiNameTagHTTPSessionProtocol)? = nil,
        now: Date = .now
    ) {
        self.userDefaults = userDefaults
        self.tokenVault = tokenVault
        let resolvedProvider = healthDataProvider ?? HealthKitService()
        self.healthDataProvider = resolvedProvider
        self.wifiSession = wifiSession ?? URLSession.shared
        self.observationSnapshot = resolvedProvider.currentObservationSnapshot()

        let resolvedContainer: ModelContainer
        if let modelContainer {
            resolvedContainer = modelContainer
        } else if let inMemory = try? ConditionModelContainerFactory.makeInMemory() {
            resolvedContainer = inMemory
        } else {
            fatalError("Failed to initialize ModelContainer")
        }
        self.modelContainer = resolvedContainer
        self.modelContext = ModelContext(resolvedContainer)

        let savedInitialMode = DisplayMode(rawValue: userDefaults.string(forKey: DefaultsKey.initialDisplayMode) ?? "") ?? .business
        self.initialDisplayMode = savedInitialMode

        if let savedDisplayRaw = userDefaults.string(forKey: DefaultsKey.displayMode),
           let savedDisplay = DisplayMode(rawValue: savedDisplayRaw) {
            self.displayMode = savedDisplay
        } else {
            self.displayMode = savedInitialMode
        }

        self.nameTagDisplayMode = DisplayMode(rawValue: userDefaults.string(forKey: DefaultsKey.nameTagDisplayMode) ?? "") ?? .business

        self.nameTagServerHost = userDefaults.string(forKey: DefaultsKey.nameTagServerHost) ?? ""
        self.nameTagFallbackHost = userDefaults.string(forKey: DefaultsKey.nameTagFallbackHost) ?? ""
        self.lastReachableNameTagHost = userDefaults.string(forKey: DefaultsKey.lastReachableNameTagHost)
        let savedPort = userDefaults.object(forKey: DefaultsKey.nameTagServerPort) as? Int
        self.nameTagServerPort = (savedPort != nil && (1...65535).contains(savedPort!))
            ? savedPort!
            : NameTagWiFiConfiguration.defaultPort
        do {
            if let stored = try tokenVault.read() {
                self.nameTagAuthToken = stored
                userDefaults.removeObject(forKey: DefaultsKey.nameTagAuthToken)
            } else if let legacy = userDefaults.string(forKey: DefaultsKey.nameTagAuthToken), !legacy.isEmpty {
                try tokenVault.write(legacy)
                self.nameTagAuthToken = legacy
                userDefaults.removeObject(forKey: DefaultsKey.nameTagAuthToken)
            } else {
                self.nameTagAuthToken = ""
            }
            self.nameTagTokenStorageError = nil
        } catch {
            self.nameTagAuthToken = ""
            self.nameTagTokenStorageError = error.localizedDescription
        }

        if userDefaults.object(forKey: DefaultsKey.lastNameTagConnectionTestSucceeded) != nil {
            self.lastNameTagConnectionTestSucceeded = userDefaults.bool(forKey: DefaultsKey.lastNameTagConnectionTestSucceeded)
        } else {
            self.lastNameTagConnectionTestSucceeded = nil
        }
        self.lastNameTagConnectionTestDate = userDefaults.object(forKey: DefaultsKey.lastNameTagConnectionTestDate) as? Date
        self.lastNameTagConnectionTestMessage = userDefaults.string(forKey: DefaultsKey.lastNameTagConnectionTestMessage)
        let savedSendDate = userDefaults.object(forKey: DefaultsKey.lastNameTagSendDate) as? Date
        self.lastNameTagSendDate = savedSendDate
        if userDefaults.object(forKey: DefaultsKey.lastNameTagSendSucceeded) != nil {
            self.lastNameTagSendSucceeded = userDefaults.bool(forKey: DefaultsKey.lastNameTagSendSucceeded)
        } else {
            self.lastNameTagSendSucceeded = nil
        }
        self.lastNameTagSendResultMessage = userDefaults.string(forKey: DefaultsKey.lastNameTagSendResultMessage)
        self.isNameTagAutoSyncEnabled = userDefaults.bool(forKey: DefaultsKey.nameTagAutoSyncEnabled)
        self.nameTagAutoSyncScope = NameTagAutoSyncScope(
            rawValue: userDefaults.string(forKey: DefaultsKey.nameTagAutoSyncScope) ?? ""
        ) ?? .casualOnly
        if let fpData = userDefaults.data(forKey: DefaultsKey.lastSentNameTagFingerprintData),
           let decodedFP = try? JSONDecoder().decode(NameTagPayloadFingerprint.self, from: fpData) {
            self.lastSentNameTagFingerprint = decodedFP
        } else {
            self.lastSentNameTagFingerprint = nil
        }
        let savedAutoSyncDate = userDefaults.object(forKey: DefaultsKey.lastNameTagAutoSyncDate) as? Date
        self.lastNameTagAutoSyncDate = savedAutoSyncDate
        let savedAutoSyncSucceeded: Bool? = (userDefaults.object(forKey: DefaultsKey.lastNameTagAutoSyncSucceeded) != nil)
            ? userDefaults.bool(forKey: DefaultsKey.lastNameTagAutoSyncSucceeded)
            : nil
        self.lastNameTagAutoSyncSucceeded = savedAutoSyncSucceeded
        self.lastNameTagAutoSyncResultMessage = userDefaults.string(forKey: DefaultsKey.lastNameTagAutoSyncResultMessage)
        self.lastSuccessfulNameTagPostDate = userDefaults.object(forKey: DefaultsKey.lastSuccessfulNameTagPostDate) as? Date
            ?? [savedSendDate, savedAutoSyncSucceeded == true ? savedAutoSyncDate : nil]
                .compactMap { $0 }
                .max()

        let savedSleepGoal = userDefaults.object(forKey: DefaultsKey.sleepGoalHours) as? Double
        let resolvedSleepGoal = savedSleepGoal ?? 8.0
        self.sleepGoalHours = resolvedSleepGoal

        // SwiftData からプロフィール・お気に入り・本人補正履歴・推定履歴を読み込む
        let loadedProfile = Self.loadProfile(from: modelContext)
        self.profile = loadedProfile
        let loadedCorrectionHistory = Self.loadCorrectionHistory(from: modelContext)
        self.correctionHistory = loadedCorrectionHistory
        let loadedEstimateHistory = Self.loadEstimateHistory(from: modelContext)
        self.estimateHistory = loadedEstimateHistory

        var resolvedHasRequestedAuth = userDefaults.bool(forKey: DefaultsKey.hasRequestedHealthKitAuthorization)
        self.previousSleepCycleBoundaryMinutes = userDefaults.object(forKey: DefaultsKey.previousSleepCycleBoundaryMinutes) as? Double
        self.lastAutoRefreshAttemptDate = userDefaults.object(forKey: DefaultsKey.lastAutoRefreshAttemptAt) as? Date
        let savedLastFetchDate = userDefaults.object(forKey: DefaultsKey.lastSuccessfulHealthKitFetchAt) as? Date
        self.lastObserverNotificationDate = userDefaults.object(forKey: DefaultsKey.lastObserverNotificationAt) as? Date
        self.lastObserverRefreshDate = userDefaults.object(forKey: DefaultsKey.lastObserverRefreshAt) as? Date
        if userDefaults.object(forKey: DefaultsKey.lastObserverRefreshSucceeded) != nil {
            self.lastObserverRefreshSucceeded = userDefaults.bool(forKey: DefaultsKey.lastObserverRefreshSucceeded)
        } else {
            self.lastObserverRefreshSucceeded = nil
        }
        self.lastObserverRefreshErrorMessage = userDefaults.string(forKey: DefaultsKey.lastObserverRefreshErrorMessage)
        self.observerNotificationCount = userDefaults.integer(forKey: DefaultsKey.observerNotificationCount)

        if userDefaults.object(forKey: DefaultsKey.hasRequestedHealthKitAuthorization) == nil,
           !loadedEstimateHistory.isEmpty {
            resolvedHasRequestedAuth = true
            userDefaults.set(true, forKey: DefaultsKey.hasRequestedHealthKitAuthorization)
        }
        self.hasRequestedHealthKitAuthorization = resolvedHasRequestedAuth

        if userDefaults.object(forKey: DefaultsKey.hasCompletedOnboarding) != nil {
            self.hasCompletedOnboarding = userDefaults.bool(forKey: DefaultsKey.hasCompletedOnboarding)
        } else {
            let hasExistingStage4UserData =
                !loadedProfile.trimmedName.isEmpty ||
                !loadedEstimateHistory.isEmpty ||
                !loadedCorrectionHistory.isEmpty ||
                userDefaults.object(forKey: DefaultsKey.displayMode) != nil ||
                userDefaults.object(forKey: DefaultsKey.initialDisplayMode) != nil ||
                userDefaults.object(forKey: DefaultsKey.sleepGoalHours) != nil ||
                userDefaults.object(forKey: DefaultsKey.selectedCasualMessageId) != nil
            self.hasCompletedOnboarding = hasExistingStage4UserData
            if hasExistingStage4UserData {
                userDefaults.set(true, forKey: DefaultsKey.hasCompletedOnboarding)
            }
        }

        let calendar = Calendar.current
        let dailyPoints = Self.buildDailyHistory(from: loadedEstimateHistory, referenceDate: now, calendar: calendar)
        self.dailyHistory = dailyPoints
        let recent7Days = Array(dailyPoints.suffix(7))

        self.personalBaseline = PersonalBaselineSummary.empty(
            targetDay: calendar.startOfDay(for: now),
            calendar: calendar
        )

        if let latestRecord = loadedEstimateHistory.first {
            self.lastEvaluatedAt = latestRecord.evaluatedAt
            self.currentEvaluationTargetDate = latestRecord.targetDate
            self.lastUpdatedAt = latestRecord.evaluatedAt
            self.lastHealthKitFetchDate = latestRecord.healthKitFetchedAt ?? savedLastFetchDate
            self.hasFreshEvaluationResult = false
            self.dataStatusSummary = "前回の保存済み評価（\(latestRecord.evaluatedAt.formatted(date: .numeric, time: .shortened))）を表示中"

            let restored = Self.makeSnapshotsFromHistoryItem(
                latestRecord,
                allHistory: loadedEstimateHistory,
                weeklySeries: recent7Days,
                sleepGoalHours: resolvedSleepGoal,
                referenceDate: now,
                isHealthKitAvailable: resolvedProvider.isHealthDataAvailable,
                hasRequestedAuthorization: resolvedHasRequestedAuth
            )
            self.fatigueSnapshot = restored.fatigue
            self.sleepinessSnapshot = restored.sleepiness
            self.recentFatigueTrend = latestRecord.asRecentFatigueTrendSnapshot
        } else {
            self.lastEvaluatedAt = nil
            self.currentEvaluationTargetDate = nil
            self.lastUpdatedAt = now
            self.lastHealthKitFetchDate = savedLastFetchDate
            self.hasFreshEvaluationResult = false
            self.dataStatusSummary = "未取得（更新ボタンから HealthKit データを取得してください）"

            let initialEmpty = Self.makeInitialSnapshots(
                weeklySeries: recent7Days,
                sleepGoalHours: resolvedSleepGoal,
                referenceDate: now,
                calendar: calendar,
                isHealthDataAvailable: resolvedProvider.isHealthDataAvailable,
                hasRequestedAuthorization: resolvedHasRequestedAuth
            )
            self.fatigueSnapshot = initialEmpty.fatigue
            self.sleepinessSnapshot = initialEmpty.sleepiness
            self.recentFatigueTrend = RecentFatigueTrendSnapshot.indeterminate(
                reasonText: "まだ HealthKit データを取得していないため、最近の傾向を判定できません。"
            )
        }

        let favoriteMap = Self.loadFavoriteMap(from: modelContext)
        let catalog = Self.makeCasualMessageCatalog(favoriteMap: favoriteMap)
        self.casualMessages = catalog

        self.lastStateKey = userDefaults.string(forKey: DefaultsKey.lastStateKey)
        self.lastAutoSelectedAt = userDefaults.object(forKey: DefaultsKey.lastAutoSelectedAt) as? Date
        let savedAutoId = userDefaults.string(forKey: DefaultsKey.lastAutoMessageId)
        let resolvedAutoId = savedAutoId ?? catalog.first?.id ?? "msg_collecting_data"
        self.autoSelectedCasualMessageId = resolvedAutoId
        self.selectedCasualMessageId = userDefaults.string(forKey: DefaultsKey.selectedCasualMessageId) ?? resolvedAutoId
        self.isManualCasualMessage = userDefaults.bool(forKey: DefaultsKey.isManualCasualMessage)

        // 初回または状態変化時のみ自動メッセージを更新（同状態では変更しない）
        updateAutoCasualMessageIfNeeded(
            fatigueScore: fatigueSnapshot.score,
            sleepinessScore: sleepinessSnapshot.score,
            at: now
        )
    }

    // MARK: - Computed Properties

    var activeCasualMessage: CasualMessageItem {
        let targetId = isManualCasualMessage ? selectedCasualMessageId : autoSelectedCasualMessageId
        return casualMessages.first(where: { $0.id == targetId }) ?? casualMessages[0]
    }

    var favoriteCasualMessagesCount: Int {
        casualMessages.filter(\.isFavorite).count
    }

    var currentStateKey: String {
        Self.stateKey(fatigueScore: fatigueSnapshot.score, sleepinessScore: sleepinessSnapshot.score)
    }

    var isHealthKitAvailableOnDevice: Bool {
        healthDataProvider.isHealthDataAvailable
    }

    var healthKitSettingsRowSummary: String {
        if !isHealthKitAvailableOnDevice {
            return "この端末では利用不可"
        }
        if isLoadingHealthKit {
            return "取得中..."
        }
        if healthKitErrorMessage != nil {
            return "データを取得できませんでした"
        }
        guard let snapshot = healthDataSnapshot else {
            return "未取得"
        }
        let availableMetricsCount = snapshot.metricSummaries.filter { summary in
            if case .available = summary.status {
                return true
            }
            return false
        }.count
        if availableMetricsCount > 0 {
            return "取得済み（\(availableMetricsCount)/\(HealthKitMetricKind.allCases.count)指標）"
        }
        if !snapshot.metricErrors.isEmpty {
            return "一部取得エラー"
        }
        return "該当データなし"
    }

    var shouldShowOnboardingOnLaunch: Bool {
        !hasCompletedOnboarding
    }

    func completeOnboarding() {
        hasCompletedOnboarding = true
    }

    // MARK: - Stage 5 自動更新判定

    func shouldPerformAutoRefresh(
        at now: Date = .now,
        interval: TimeInterval = MockConditionStore.defaultAutoRefreshInterval
    ) -> Bool {
        guard hasCompletedOnboarding else { return false }
        guard isHealthKitAvailableOnDevice else { return false }
        guard !isLoadingHealthKit && !isAutoRefreshing else { return false }
        guard hasRequestedHealthKitAuthorization else { return false }

        let latestReference = [lastHealthKitFetchDate, lastAutoRefreshAttemptDate]
            .compactMap { $0 }
            .max()
        guard let latestReference else {
            return true
        }
        return now.timeIntervalSince(latestReference) >= interval
    }

    @MainActor
    @discardableResult
    func performAutoRefreshIfNeeded(
        now: Date = .now,
        calendar: Calendar = .current,
        interval: TimeInterval = MockConditionStore.defaultAutoRefreshInterval
    ) async -> Bool {
        guard shouldPerformAutoRefresh(at: now, interval: interval) else {
            return false
        }
        await refreshConditionData(
            referenceDate: now,
            calendar: calendar,
            trigger: .automatic
        )
        return true
    }

    // MARK: - Stage 6 HealthKit Observer & Background Delivery

    @MainActor
    func startHealthKitBackgroundObservation() {
        let updatedSnapshot = healthDataProvider.startObservingChanges { [weak self] kind, error, completion in
            let completionBox = OnceCompletionBox(completion)
            Task { @MainActor [weak self] in
                guard let self else {
                    completionBox.completeOnce()
                    return
                }
                await self.handleHealthKitObserverNotification(
                    for: kind,
                    error: error,
                    completion: {
                        completionBox.completeOnce()
                    }
                )
            }
        }
        observationSnapshot = updatedSnapshot

        if hasRequestedHealthKitAuthorization && isHealthKitAvailableOnDevice {
            Task { @MainActor [weak self] in
                await self?.enableHealthKitBackgroundDeliveryIfNeeded()
            }
        }
    }

    @MainActor
    func ensureHealthKitObserversRegistered() {
        startHealthKitBackgroundObservation()
    }

    @MainActor
    @discardableResult
    func enableHealthKitBackgroundDelivery(
        frequency: HealthKitUpdateFrequency = .hourly
    ) async -> HealthKitObservationSnapshot {
        let startingGeneration = dataResetGeneration
        let updated = await healthDataProvider.enableBackgroundDelivery(frequency: frequency)
        if dataResetGeneration == startingGeneration {
            observationSnapshot = updated
        }
        return updated
    }

    @MainActor
    @discardableResult
    func disableHealthKitBackgroundDelivery() async -> HealthKitObservationSnapshot {
        let startingGeneration = dataResetGeneration
        let authAtStart = hasRequestedHealthKitAuthorization
        let updated = await healthDataProvider.disableBackgroundDelivery()
        if dataResetGeneration == startingGeneration && hasRequestedHealthKitAuthorization == authAtStart {
            observationSnapshot = updated
        }
        return updated
    }

    @MainActor
    func enableHealthKitBackgroundDeliveryIfNeeded(
        frequency: HealthKitUpdateFrequency = .hourly
    ) async {
        guard !isEnablingBackgroundDelivery,
              hasRequestedHealthKitAuthorization,
              isHealthKitAvailableOnDevice,
              observationSnapshot.isBackgroundDeliveryEntitlementAvailable else { return }
        let alreadyAllEnabled = observationSnapshot.orderedMetricStates.allSatisfy { state in
            if case .enabled = state.backgroundDeliveryStatus {
                return true
            }
            return false
        }
        guard !alreadyAllEnabled else { return }
        let startingGeneration = dataResetGeneration
        isEnablingBackgroundDelivery = true
        defer { isEnablingBackgroundDelivery = false }
        let updated = await healthDataProvider.enableBackgroundDelivery(frequency: frequency)
        if dataResetGeneration == startingGeneration && hasRequestedHealthKitAuthorization {
            observationSnapshot = updated
        }
    }

    @MainActor
    func handleHealthKitObserverNotification(
        for kind: HealthKitMetricKind,
        error: Error?,
        receivedAt: Date = .now,
        calendar: Calendar = .current,
        completion: @escaping @Sendable () -> Void
    ) async {
        let completionBox = OnceCompletionBox(completion)

        guard hasCompletedOnboarding || hasRequestedHealthKitAuthorization else {
            Self.logger.debug("observerNotification ignored before onboarding/auth kind=\(kind.rawValue, privacy: .public)")
            completionBox.completeOnce()
            return
        }

        observerNotificationCount += 1
        userDefaults.set(observerNotificationCount, forKey: DefaultsKey.observerNotificationCount)
        lastObserverNotificationDate = receivedAt
        userDefaults.set(receivedAt, forKey: DefaultsKey.lastObserverNotificationAt)
        Self.logger.info("observerNotification received kind=\(kind.rawValue, privacy: .public) count=\(self.observerNotificationCount, privacy: .public) hasError=\(error != nil, privacy: .public)")

        var updatedMetricStates = observationSnapshot.metricStates
        if var metricState = updatedMetricStates[kind] {
            metricState.lastNotifiedAt = receivedAt
            metricState.observerErrorMessage = error?.localizedDescription
            updatedMetricStates[kind] = metricState
        }
        observationSnapshot = HealthKitObservationSnapshot(
            observerState: observationSnapshot.observerState,
            isBackgroundDeliveryEntitlementAvailable: observationSnapshot.isBackgroundDeliveryEntitlementAvailable,
            backgroundDeliveryCapabilityDescription: observationSnapshot.backgroundDeliveryCapabilityDescription,
            metricStates: updatedMetricStates,
            lastRegisteredAt: observationSnapshot.lastRegisteredAt
        )

        if let error {
            recordObserverRefreshOutcome(
                succeeded: false,
                errorMessage: error.localizedDescription,
                at: receivedAt
            )
            completionBox.completeOnce()
            return
        }

        guard isHealthKitAvailableOnDevice else {
            recordObserverRefreshOutcome(
                succeeded: false,
                errorMessage: HealthKitServiceError.healthDataUnavailable.localizedDescription,
                at: receivedAt
            )
            completionBox.completeOnce()
            return
        }

        if isLoadingHealthKit {
            // 同時実行制御：取得中に届いた複数通知は 1 回の追加更新にまとめる（無制限キューイングしない）
            hasPendingObserverFollowUpRefresh = true
            pendingObserverCompletionBoxes.append(completionBox)
            Self.logger.info("observerNotification coalesced while fetch in flight kind=\(kind.rawValue, privacy: .public)")
            return
        }

        defer {
            Self.logger.debug("observerNotification completion invoked kind=\(kind.rawValue, privacy: .public)")
            completionBox.completeOnce()
        }

        await refreshConditionData(
            referenceDate: receivedAt,
            calendar: calendar,
            trigger: .healthKitObserver
        )
    }

    private func recordObserverRefreshOutcome(
        succeeded: Bool,
        errorMessage: String?,
        at date: Date
    ) {
        lastObserverRefreshDate = date
        lastObserverRefreshSucceeded = succeeded
        lastObserverRefreshErrorMessage = errorMessage
        userDefaults.set(date, forKey: DefaultsKey.lastObserverRefreshAt)
        userDefaults.set(succeeded, forKey: DefaultsKey.lastObserverRefreshSucceeded)
        if let errorMessage {
            userDefaults.set(errorMessage, forKey: DefaultsKey.lastObserverRefreshErrorMessage)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastObserverRefreshErrorMessage)
        }
    }

    // MARK: - Stage 4 コンディション更新・再計算処理（§14の手順順）

    /// 手動更新・自動更新（HealthKit権限未要求時は要求 → 取得 → 基準値算出 → 疲労度 → 眠気リスク → 充足度 → 保存 → 表示更新 → 履歴更新）
    @MainActor
    func refreshConditionData(
        referenceDate: Date = .now,
        calendar: Calendar = .current,
        trigger: RefreshTrigger = .manual
    ) async {
        guard !isLoadingHealthKit else { return }

        guard isHealthKitAvailableOnDevice else {
            handleFetchFailure(
                message: HealthKitServiceError.healthDataUnavailable.localizedDescription,
                isHealthDataAvailable: false,
                referenceDate: referenceDate,
                calendar: calendar,
                trigger: trigger
            )
            return
        }

        let generation = dataResetGeneration
        lastRefreshTrigger = trigger
        if trigger == .automatic {
            isAutoRefreshing = true
            lastAutoRefreshAttemptDate = referenceDate
            userDefaults.set(referenceDate, forKey: DefaultsKey.lastAutoRefreshAttemptAt)
        }

        isLoadingHealthKit = true
        healthKitErrorMessage = nil
        evaluationErrorMessage = nil
        var didEvaluateSuccessfully = false

        do {
            // 1. HealthKit から最新データを取得
            let needsAuth = !hasRequestedHealthKitAuthorization
            if needsAuth {
                try await healthDataProvider.requestReadAuthorization()
                guard generation == dataResetGeneration else {
                    isLoadingHealthKit = false
                    isAutoRefreshing = false
                    return
                }
                hasRequestedHealthKitAuthorization = true
            }
            let snapshot = try await healthDataProvider.fetchHealthData(
                referenceDate: referenceDate,
                calendar: calendar
            )
            guard generation == dataResetGeneration else {
                isLoadingHealthKit = false
                isAutoRefreshing = false
                return
            }
            // 2. HealthDataSnapshot を更新し、3〜10 を実行
            applyEvaluatedSnapshot(
                snapshot,
                evaluationDate: referenceDate,
                calendar: calendar,
                saveToHistory: true,
                trigger: trigger
            )
            didEvaluateSuccessfully = true
            if needsAuth || observationSnapshot.observerState != .registered {
                ensureHealthKitObserversRegistered()
            }
            if needsAuth || trigger == .manual {
                await enableHealthKitBackgroundDeliveryIfNeeded()
            }
            Self.logger.info(
                "refreshConditionData finished trigger=\(trigger.rawValue, privacy: .public) historyCount=\(self.estimateHistory.count, privacy: .public) hasFatigue=\(self.fatigueSnapshot.score != nil, privacy: .public) hasSleepiness=\(self.sleepinessSnapshot.score != nil, privacy: .public)"
            )
        } catch {
            Self.logger.error("refreshConditionData failed trigger=\(trigger.rawValue, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            if generation == dataResetGeneration {
                handleFetchFailure(
                    message: error.localizedDescription,
                    isHealthDataAvailable: isHealthKitAvailableOnDevice,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    trigger: trigger
                )
            }
        }

        isLoadingHealthKit = false
        isAutoRefreshing = false

        if didEvaluateSuccessfully && generation == dataResetGeneration {
            await performNameTagAutoSyncAfterEvaluationIfNeeded(now: referenceDate)
        }
        await drainPendingObserverFollowUp(calendar: calendar)
    }

    @MainActor
    private func drainPendingObserverFollowUp(calendar: Calendar) async {
        if !isHandlingObserverFollowUp && hasPendingObserverFollowUpRefresh {
            isHandlingObserverFollowUp = true
            hasPendingObserverFollowUpRefresh = false
            let coalescedBoxes = pendingObserverCompletionBoxes
            pendingObserverCompletionBoxes.removeAll()
            defer {
                isHandlingObserverFollowUp = false
                for box in coalescedBoxes {
                    box.completeOnce()
                }
                while !pendingObserverCompletionBoxes.isEmpty {
                    pendingObserverCompletionBoxes.removeFirst().completeOnce()
                }
            }
            await refreshConditionData(
                referenceDate: .now,
                calendar: calendar,
                trigger: .healthKitObserver
            )
        }
    }

    /// 推定基準設定画面「基準値を再計算」操作
    @MainActor
    func recalculateBaselineAndScores(
        fetchFromHealthKitIfPossible: Bool = true,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) async {
        if fetchFromHealthKitIfPossible && isHealthKitAvailableOnDevice {
            await refreshConditionData(
                referenceDate: referenceDate,
                calendar: calendar,
                trigger: .baselineRecalculation
            )
            return
        }

        if let existing = healthDataSnapshot, existing.overallErrorMessage == nil {
            recalculateFromExistingSnapshot(
                existing,
                evaluationDate: referenceDate,
                calendar: calendar,
                saveToHistory: true,
                trigger: .baselineRecalculation
            )
        } else {
            evaluationErrorMessage = "再計算に必要な HealthKit データがまだ取得されていません。"
        }
    }

    // MARK: - HealthKit Data Retrieval (Stage 3互換 + Stage 4推定連動)

    @MainActor
    func requestHealthKitAuthorizationAndFetch(
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) async {
        guard !isLoadingHealthKit else { return }

        guard isHealthKitAvailableOnDevice else {
            handleFetchFailure(
                message: HealthKitServiceError.healthDataUnavailable.localizedDescription,
                isHealthDataAvailable: false,
                referenceDate: referenceDate,
                calendar: calendar,
                trigger: .manual
            )
            return
        }

        let generation = dataResetGeneration
        lastRefreshTrigger = .manual
        isLoadingHealthKit = true
        healthKitErrorMessage = nil
        evaluationErrorMessage = nil

        do {
            try await healthDataProvider.requestReadAuthorization()
            guard generation == dataResetGeneration else {
                isLoadingHealthKit = false
                return
            }
            hasRequestedHealthKitAuthorization = true
            let snapshot = try await healthDataProvider.fetchHealthData(
                referenceDate: referenceDate,
                calendar: calendar
            )
            guard generation == dataResetGeneration else {
                isLoadingHealthKit = false
                return
            }
            applyEvaluatedSnapshot(
                snapshot,
                evaluationDate: referenceDate,
                calendar: calendar,
                saveToHistory: true,
                trigger: .manual
            )
            ensureHealthKitObserversRegistered()
            await enableHealthKitBackgroundDeliveryIfNeeded()
        } catch {
            if generation == dataResetGeneration {
                handleFetchFailure(
                    message: error.localizedDescription,
                    isHealthDataAvailable: isHealthKitAvailableOnDevice,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    trigger: .manual
                )
            }
        }

        isLoadingHealthKit = false
        await drainPendingObserverFollowUp(calendar: calendar)
    }

    @MainActor
    func refreshHealthData(
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) async {
        guard !isLoadingHealthKit else { return }

        guard isHealthKitAvailableOnDevice else {
            handleFetchFailure(
                message: HealthKitServiceError.healthDataUnavailable.localizedDescription,
                isHealthDataAvailable: false,
                referenceDate: referenceDate,
                calendar: calendar,
                trigger: .manual
            )
            return
        }

        let generation = dataResetGeneration
        lastRefreshTrigger = .manual
        isLoadingHealthKit = true
        healthKitErrorMessage = nil
        evaluationErrorMessage = nil

        do {
            let snapshot = try await healthDataProvider.fetchHealthData(
                referenceDate: referenceDate,
                calendar: calendar
            )
            guard generation == dataResetGeneration else {
                isLoadingHealthKit = false
                return
            }
            applyEvaluatedSnapshot(
                snapshot,
                evaluationDate: referenceDate,
                calendar: calendar,
                saveToHistory: true,
                trigger: .manual
            )
        } catch {
            if generation == dataResetGeneration {
                handleFetchFailure(
                    message: error.localizedDescription,
                    isHealthDataAvailable: isHealthKitAvailableOnDevice,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    trigger: .manual
                )
            }
        }

        isLoadingHealthKit = false
        await drainPendingObserverFollowUp(calendar: calendar)
    }

    private func applyEvaluatedSnapshot(
        _ snapshot: HealthDataSnapshot,
        evaluationDate: Date,
        calendar: Calendar,
        saveToHistory: Bool,
        trigger: RefreshTrigger = .manual
    ) {
        healthDataSnapshot = snapshot
        healthKitErrorMessage = snapshot.overallErrorMessage

        if let overallError = snapshot.overallErrorMessage {
            // 全指標が失敗した場合は前回結果を今回の結果として上書き・保存しない
            hasFreshEvaluationResult = false
            evaluationErrorMessage = overallError
            if trigger == .healthKitObserver {
                recordObserverRefreshOutcome(
                    succeeded: false,
                    errorMessage: overallError,
                    at: evaluationDate
                )
            }
            if let lastEvaluatedAt {
                dataStatusSummary = "取得エラーのため前回の評価（\(lastEvaluatedAt.formatted(date: .numeric, time: .shortened))）を表示中"
            } else {
                dataStatusSummary = "HealthKit データの取得に失敗したため評価未実施"
            }
            refreshSnapshotFreshnessAfterError(at: evaluationDate)
            return
        }

        lastHealthKitFetchDate = snapshot.fetchedAt
        userDefaults.set(snapshot.fetchedAt, forKey: DefaultsKey.lastSuccessfulHealthKitFetchAt)

        recalculateFromExistingSnapshot(
            snapshot,
            evaluationDate: evaluationDate,
            calendar: calendar,
            saveToHistory: saveToHistory,
            trigger: trigger
        )
    }

    private func recalculateFromExistingSnapshot(
        _ snapshot: HealthDataSnapshot,
        evaluationDate: Date,
        calendar: Calendar,
        saveToHistory: Bool,
        trigger: RefreshTrigger? = .manual
    ) {
        // 3〜7. 睡眠サイクル境界・個人基準値計算・ローリング疲労度・眠気リスク・充足度評価
        let evaluation = ConditionScoringEngine.evaluate(
            snapshot: snapshot,
            sleepGoalHours: sleepGoalHours,
            evaluationDate: evaluationDate,
            calendar: calendar,
            previousBoundaryMinutes: previousSleepCycleBoundaryMinutes
        )

        self.personalBaseline = evaluation.baseline
        self.currentSleepCycleBoundary = evaluation.sleepCycleBoundary
        if let boundary = evaluation.sleepCycleBoundary, !boundary.isFallback {
            self.previousSleepCycleBoundaryMinutes = boundary.boundaryMinutesFromMidnight
            userDefaults.set(boundary.boundaryMinutesFromMidnight, forKey: DefaultsKey.previousSleepCycleBoundaryMinutes)
        }
        self.lastEvaluatedAt = evaluation.evaluatedAt
        self.currentEvaluationTargetDate = evaluation.targetDate
        self.lastUpdatedAt = evaluation.evaluatedAt
        self.lastSuccessfulRefreshTrigger = trigger ?? self.lastSuccessfulRefreshTrigger
        self.hasFreshEvaluationResult = true
        self.evaluationErrorMessage = snapshot.metricErrors.isEmpty
            ? nil
            : "一部の指標でデータを取得できませんでした（取得できたデータで評価しています）。"

        // 8. 推定結果を SwiftData へ追記保存
        // 自動更新・バックグラウンド検知時に同日かつ内容が完全に同一であれば重複レコードの大量生成を抑制する
        let isAutoOrObserverTrigger = (trigger == .automatic || trigger == .healthKitObserver)
        let shouldInsertRecord = saveToHistory && (
            !isAutoOrObserverTrigger ||
            !isDuplicateAutoRefreshEvaluation(evaluation, calendar: calendar)
        )

        if trigger == .healthKitObserver {
            recordObserverRefreshOutcome(
                succeeded: true,
                errorMessage: nil,
                at: evaluation.evaluatedAt
            )
        }

        if shouldInsertRecord {
            let targetDayKey = ConditionEstimateHistoryItem.localDayKey(for: evaluation.targetDate, calendar: calendar)
            let record = ConditionEstimateRecord(
                evaluatedAt: evaluation.evaluatedAt,
                targetDate: evaluation.targetDate,
                targetDayKey: targetDayKey,
                fatigueScore: evaluation.fatigue.score,
                sleepinessScore: evaluation.sleepiness.score,
                fatigueLevelRaw: evaluation.fatigue.scoreLevel?.rawValue,
                sleepinessLevelRaw: evaluation.sleepiness.scoreLevel?.rawValue,
                fatigueOverallStatusRaw: evaluation.fatigue.overallStatus.rawValue,
                sleepinessOverallStatusRaw: evaluation.sleepiness.overallStatus.rawValue,
                fatigueSufficiencyPercent: evaluation.fatigue.sufficiencyPercent,
                sleepinessSufficiencyPercent: evaluation.sleepiness.sufficiencyPercent,
                fatigueMissingItems: evaluation.fatigue.missingItems,
                sleepinessMissingItems: evaluation.sleepiness.missingItems,
                baselineSummaryText: evaluation.baseline.summaryDescription,
                fatigueReasonText: evaluation.fatigue.reasonText,
                sleepinessReasonText: evaluation.sleepiness.reasonText,
                dataSummary: evaluation.dataSummary,
                healthKitFetchedAt: evaluation.healthKitFetchedAt,
                latestSourceDataDate: evaluation.latestSourceDataDate,
                recentTrendStatusRaw: evaluation.recentTrend.status.rawValue,
                recentTrendReasonText: evaluation.recentTrend.reasonText
            )
            modelContext.insert(record)
            try? modelContext.save()

            estimateHistory.insert(record.asHistoryItem, at: 0)
        }

        // 10. 履歴を更新（最新7日・30日系列）
        let updatedDaily = Self.buildDailyHistory(
            from: estimateHistory,
            referenceDate: evaluationDate,
            calendar: calendar
        )
        self.dailyHistory = updatedDaily
        let recent7Days = Array(updatedDaily.suffix(7))

        let hasSample = snapshot.metricSummaries.contains { summary in
            if case .available = summary.status { return true }
            return false
        }

        // 9. BUSINESS / CASUAL 表示を更新（参考値・鮮度判定を含む）
        self.recentFatigueTrend = evaluation.recentTrend.asSnapshot
        let fatigueRef = evaluation.fatigue.score.map {
            RetainedReferenceScore(
                score: $0,
                scoreLevel: ScoreLevel(score: $0),
                evaluatedAt: evaluation.evaluatedAt,
                latestSourceDataDate: evaluation.fatigue.latestSourceDataDate ?? evaluation.latestSourceDataDate,
                overallStatusAtCalculation: evaluation.fatigue.overallStatus,
                retentionInterval: ScoreFreshnessEvaluator.retentionInterval(for: .fatigue)
            )
        } ?? Self.latestRetainedReference(for: .fatigue, in: estimateHistory)

        self.fatigueSnapshot = Self.buildEvaluatedMetricSnapshot(
            kind: .fatigue,
            score: evaluation.fatigue.score,
            overallStatus: evaluation.fatigue.overallStatus,
            sufficiencyPercent: evaluation.fatigue.sufficiencyPercent,
            missingItems: evaluation.fatigue.missingItems,
            shortDescription: evaluation.fatigue.shortDescription,
            reasonText: evaluation.fatigue.reasonText,
            elements: evaluation.fatigue.elements,
            weeklySeries: recent7Days,
            evaluatedAt: evaluation.evaluatedAt,
            latestSourceDataDate: evaluation.fatigue.latestSourceDataDate ?? evaluation.latestSourceDataDate,
            retainedReference: fatigueRef,
            hasFreshEvaluationResult: true,
            isHealthKitAvailable: snapshot.isHealthDataAvailable,
            hasRequestedAuthorization: hasRequestedHealthKitAuthorization,
            isLoadingHealthKit: false,
            hasAnyFetchedSample: hasSample,
            hasFetchError: snapshot.overallErrorMessage != nil,
            lastFetchDate: snapshot.fetchedAt
        )

        let sleepinessRef = evaluation.sleepiness.score.map {
            RetainedReferenceScore(
                score: $0,
                scoreLevel: ScoreLevel(score: $0),
                evaluatedAt: evaluation.evaluatedAt,
                latestSourceDataDate: evaluation.sleepiness.latestSourceDataDate ?? evaluation.latestSourceDataDate,
                overallStatusAtCalculation: evaluation.sleepiness.overallStatus,
                retentionInterval: ScoreFreshnessEvaluator.retentionInterval(for: .sleepiness)
            )
        } ?? Self.latestRetainedReference(for: .sleepiness, in: estimateHistory)

        self.sleepinessSnapshot = Self.buildEvaluatedMetricSnapshot(
            kind: .sleepiness,
            score: evaluation.sleepiness.score,
            overallStatus: evaluation.sleepiness.overallStatus,
            sufficiencyPercent: evaluation.sleepiness.sufficiencyPercent,
            missingItems: evaluation.sleepiness.missingItems,
            shortDescription: evaluation.sleepiness.shortDescription,
            reasonText: evaluation.sleepiness.reasonText,
            elements: evaluation.sleepiness.elements,
            weeklySeries: recent7Days,
            evaluatedAt: evaluation.evaluatedAt,
            latestSourceDataDate: evaluation.sleepiness.latestSourceDataDate ?? evaluation.latestSourceDataDate,
            retainedReference: sleepinessRef,
            hasFreshEvaluationResult: true,
            isHealthKitAvailable: snapshot.isHealthDataAvailable,
            hasRequestedAuthorization: hasRequestedHealthKitAuthorization,
            isLoadingHealthKit: false,
            hasAnyFetchedSample: hasSample,
            hasFetchError: snapshot.overallErrorMessage != nil,
            lastFetchDate: snapshot.fetchedAt
        )

        self.dataStatusSummary = buildStatusSummary(from: evaluation, snapshot: snapshot)

        updateAutoCasualMessageIfNeeded(
            fatigueScore: evaluation.fatigue.score,
            sleepinessScore: evaluation.sleepiness.score,
            at: evaluation.evaluatedAt
        )
    }

    private func isDuplicateAutoRefreshEvaluation(
        _ evaluation: ConditionEvaluationResult,
        calendar: Calendar
    ) -> Bool {
        guard let latest = estimateHistory.first else { return false }
        let evaluationDayKey = ConditionEstimateHistoryItem.localDayKey(for: evaluation.targetDate, calendar: calendar)
        return latest.belongsToDay(evaluation.targetDate, dayKey: evaluationDayKey, calendar: calendar)
            && latest.fatigueScore == evaluation.fatigue.score
            && latest.sleepinessScore == evaluation.sleepiness.score
            && latest.fatigueOverallStatus == evaluation.fatigue.overallStatus
            && latest.sleepinessOverallStatus == evaluation.sleepiness.overallStatus
            && latest.fatigueSufficiencyPercent == evaluation.fatigue.sufficiencyPercent
            && latest.sleepinessSufficiencyPercent == evaluation.sleepiness.sufficiencyPercent
            && latest.fatigueMissingItems == evaluation.fatigue.missingItems
            && latest.sleepinessMissingItems == evaluation.sleepiness.missingItems
            && latest.baselineSummaryText == evaluation.baseline.summaryDescription
            && latest.fatigueReasonText == evaluation.fatigue.reasonText
            && latest.sleepinessReasonText == evaluation.sleepiness.reasonText
            && latest.dataSummary == evaluation.dataSummary
            && latest.recentTrendStatus == evaluation.recentTrend.status
            && latest.recentTrendReasonText == evaluation.recentTrend.reasonText
    }

    private func handleFetchFailure(
        message: String,
        isHealthDataAvailable: Bool,
        referenceDate: Date,
        calendar: Calendar,
        trigger: RefreshTrigger = .manual
    ) {
        healthKitErrorMessage = message
        evaluationErrorMessage = message
        hasFreshEvaluationResult = false
        healthDataSnapshot = HealthDataSnapshot.empty(
            isHealthDataAvailable: isHealthDataAvailable,
            fetchedAt: referenceDate,
            calendar: calendar,
            overallErrorMessage: message
        )
        // エラー時は過去の結果を今回の結果として保存・上書きせず、前回日時を明示する
        if trigger == .healthKitObserver {
            recordObserverRefreshOutcome(
                succeeded: false,
                errorMessage: message,
                at: referenceDate
            )
        }
        let prefix: String
        switch trigger {
        case .automatic:
            prefix = "自動更新エラー"
        case .healthKitObserver:
            prefix = "バックグラウンド検知エラー"
        case .manual, .onboarding, .baselineRecalculation:
            prefix = "更新エラー"
        }
        if let lastEvaluatedAt {
            dataStatusSummary = "\(prefix)・前回の評価（\(lastEvaluatedAt.formatted(date: .numeric, time: .shortened))）を表示中"
        } else {
            dataStatusSummary = "データ取得エラーのため評価未実施"
        }
        refreshSnapshotFreshnessAfterError(at: referenceDate)
    }

    private func refreshSnapshotFreshnessAfterError(at referenceDate: Date) {
        let hasSample = hasAnyFetchedHealthSample
        let isHKAvail = isHealthKitAvailableOnDevice

        fatigueSnapshot = Self.updateSnapshotFreshnessOnError(
            fatigueSnapshot,
            fallbackRef: Self.latestRetainedReference(for: .fatigue, in: estimateHistory),
            at: referenceDate,
            isHealthKitAvailable: isHKAvail,
            hasRequestedAuthorization: hasRequestedHealthKitAuthorization,
            hasAnyFetchedSample: hasSample,
            lastFetchDate: lastHealthKitFetchDate
        )
        sleepinessSnapshot = Self.updateSnapshotFreshnessOnError(
            sleepinessSnapshot,
            fallbackRef: Self.latestRetainedReference(for: .sleepiness, in: estimateHistory),
            at: referenceDate,
            isHealthKitAvailable: isHKAvail,
            hasRequestedAuthorization: hasRequestedHealthKitAuthorization,
            hasAnyFetchedSample: hasSample,
            lastFetchDate: lastHealthKitFetchDate
        )
    }

    private static func updateSnapshotFreshnessOnError(
        _ snapshot: MetricSnapshot,
        fallbackRef: RetainedReferenceScore?,
        at referenceDate: Date,
        isHealthKitAvailable: Bool,
        hasRequestedAuthorization: Bool,
        hasAnyFetchedSample: Bool,
        lastFetchDate: Date?
    ) -> MetricSnapshot {
        let ref = snapshot.retainedReference ?? snapshot.score.map {
            RetainedReferenceScore(
                score: $0,
                scoreLevel: ScoreLevel(score: $0),
                evaluatedAt: snapshot.evaluatedAt ?? referenceDate,
                latestSourceDataDate: snapshot.latestSourceDataDate,
                overallStatusAtCalculation: snapshot.overallStatus,
                retentionInterval: ScoreFreshnessEvaluator.retentionInterval(for: snapshot.kind)
            )
        } ?? fallbackRef

        let freshness = ScoreFreshnessEvaluator.evaluateFreshness(
            kind: snapshot.kind,
            currentScore: nil,
            hasFreshEvaluationResult: false,
            retainedReference: ref,
            now: referenceDate
        )
        let keptScore: Int? = (freshness == .reference) ? snapshot.score : nil
        let status = ScoreFreshnessEvaluator.resolveDisplayStatus(
            kind: snapshot.kind,
            currentScore: nil,
            overallStatus: snapshot.overallStatus,
            freshnessState: freshness,
            isHealthKitAvailable: isHealthKitAvailable,
            hasRequestedHealthKitAuthorization: hasRequestedAuthorization,
            isLoadingHealthKit: false,
            hasAnyFetchedSample: hasAnyFetchedSample,
            hasFetchError: true,
            lastHealthKitFetchDate: lastFetchDate
        )
        return snapshot.withFreshnessUpdate(
            score: keptScore,
            freshnessState: freshness,
            displayStatus: status,
            retainedReference: ref
        )
    }

    func resolvedDisplayStatus(for kind: MetricKind, at now: Date = .now) -> ConditionDisplayStatus {
        snapshot(for: kind).resolvedDisplayStatus(
            relativeTo: now,
            hasFreshEvaluationResult: hasFreshEvaluationResult,
            isHealthKitAvailable: isHealthKitAvailableOnDevice,
            hasRequestedHealthKitAuthorization: hasRequestedHealthKitAuthorization,
            isLoadingHealthKit: isLoadingHealthKit,
            hasAnyFetchedSample: hasAnyFetchedHealthSample,
            hasFetchError: (evaluationErrorMessage ?? healthKitErrorMessage) != nil,
            lastHealthKitFetchDate: lastHealthKitFetchDate
        )
    }

    func resolvedFreshnessState(for kind: MetricKind, at now: Date = .now) -> ScoreFreshnessState {
        snapshot(for: kind).resolvedFreshnessState(
            relativeTo: now,
            hasFreshEvaluationResult: hasFreshEvaluationResult
        )
    }

    private func buildStatusSummary(
        from evaluation: ConditionEvaluationResult,
        snapshot: HealthDataSnapshot
    ) -> String {
        let statusLabel = combinedOverallStatusLabel(for: evaluation)
        if !snapshot.metricErrors.isEmpty {
            return "\(statusLabel)（一部指標に取得エラー）"
        }
        return "\(statusLabel)・\(evaluation.baseline.summaryDescription)"
    }

    private func combinedOverallStatusLabel(for evaluation: ConditionEvaluationResult) -> String {
        let fStatus = evaluation.fatigue.overallStatus
        let sStatus = evaluation.sleepiness.overallStatus
        if fStatus == .normal && sStatus == .normal {
            return OverallEvaluationStatus.normal.displayLabel
        }
        if fStatus == .buildingBaseline && sStatus == .buildingBaseline {
            return OverallEvaluationStatus.buildingBaseline.displayLabel
        }
        return OverallEvaluationStatus.provisional.displayLabel
    }

    func snapshot(for kind: MetricKind) -> MetricSnapshot {
        switch kind {
        case .fatigue:
            return fatigueSnapshot
        case .sleepiness:
            return sleepinessSnapshot
        }
    }

    func estimateHistory(for day: Date, calendar: Calendar = .current) -> [ConditionEstimateHistoryItem] {
        let dayKey = ConditionEstimateHistoryItem.localDayKey(for: day, calendar: calendar)
        return estimateHistory.filter { $0.belongsToDay(day, dayKey: dayKey, calendar: calendar) }
    }

    func correctionHistory(for day: Date, calendar: Calendar = .current) -> [CorrectionHistoryItem] {
        let dayKey = ConditionEstimateHistoryItem.localDayKey(for: day, calendar: calendar)
        return correctionHistory.filter { $0.belongsToDay(day, dayKey: dayKey, calendar: calendar) }
    }

    // MARK: - Profile Persistence (SwiftData)

    @discardableResult
    func saveProfile(_ candidate: UserProfile) -> Bool {
        let normalized = UserProfile(
            name: candidate.name.trimmingCharacters(in: .whitespacesAndNewlines),
            company: candidate.company.trimmingCharacters(in: .whitespacesAndNewlines),
            department: candidate.department.trimmingCharacters(in: .whitespacesAndNewlines),
            title: candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard normalized.isValid else {
            return false
        }

        let descriptor = FetchDescriptor<UserProfileRecord>(
            predicate: #Predicate { $0.id == "primary" }
        )
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.name = normalized.name
            existing.company = normalized.company
            existing.department = normalized.department
            existing.title = normalized.title
            existing.updatedAt = .now
        } else {
            let record = UserProfileRecord(
                id: "primary",
                name: normalized.name,
                company: normalized.company,
                department: normalized.department,
                title: normalized.title,
                updatedAt: .now
            )
            modelContext.insert(record)
        }
        try? modelContext.save()
        profile = normalized
        return true
    }

    // MARK: - Mode Helpers

    func applyInitialDisplayModeAsCurrent() {
        displayMode = initialDisplayMode
    }

    // MARK: - Corrections (SwiftData)

    func recordCorrection(
        for kind: MetricKind,
        choice: CorrectionChoice,
        at now: Date = .now,
        calendar: Calendar = .current
    ) {
        let currentScore = snapshot(for: kind).score
        let targetDate = currentEvaluationTargetDate ?? calendar.startOfDay(for: now)
        let targetDayKey = ConditionEstimateHistoryItem.localDayKey(for: targetDate, calendar: calendar)
        let item = CorrectionHistoryItem(
            id: UUID(),
            date: targetDate,
            targetDayKey: targetDayKey,
            metricKind: kind,
            estimatedScoreAtResponse: currentScore,
            choice: choice,
            respondedAt: now
        )
        let record = UserCorrectionRecord(
            id: item.id,
            targetDate: targetDate,
            targetDayKey: targetDayKey,
            metricKindRaw: kind.rawValue,
            estimatedScoreAtResponse: currentScore,
            choiceRaw: choice.rawValue,
            respondedAt: now
        )
        modelContext.insert(record)
        try? modelContext.save()

        // 実測データ・過去の推定値は書き換えず、本人補正履歴として別保存する
        correctionHistory.insert(item, at: 0)
    }

    // MARK: - CASUAL Message Selection & Stability

    static func stateKey(fatigueScore: Int?, sleepinessScore: Int?) -> String {
        let fatigueBand = ConditionBand(score: fatigueScore)
        let sleepinessBand = ConditionBand(score: sleepinessScore)
        if fatigueBand == .insufficient || sleepinessBand == .insufficient {
            return "insufficient"
        }
        return "\(fatigueBand.rawValue)_\(sleepinessBand.rawValue)"
    }

    /// 同じコンディション状態の間は自動メッセージを変更せず維持する（scoring_design.md §6.2）
    func updateAutoCasualMessageIfNeeded(
        fatigueScore: Int?,
        sleepinessScore: Int?,
        at date: Date = .now
    ) {
        let newStateKey = Self.stateKey(fatigueScore: fatigueScore, sleepinessScore: sleepinessScore)

        if let existingStateKey = lastStateKey,
           existingStateKey == newStateKey,
           casualMessages.contains(where: { $0.id == autoSelectedCasualMessageId }) {
            // 同一状態継続中は変更しない
            if !isManualCasualMessage {
                selectedCasualMessageId = autoSelectedCasualMessageId
            }
            return
        }

        let candidates = casualMessages.filter { $0.stateKey == newStateKey }
        let chosen = candidates.first(where: { $0.isFavorite })
            ?? candidates.first
            ?? casualMessages[0]

        autoSelectedCasualMessageId = chosen.id
        lastStateKey = newStateKey
        lastAutoSelectedAt = date

        userDefaults.set(chosen.id, forKey: DefaultsKey.lastAutoMessageId)
        userDefaults.set(newStateKey, forKey: DefaultsKey.lastStateKey)
        userDefaults.set(date, forKey: DefaultsKey.lastAutoSelectedAt)

        if !isManualCasualMessage {
            selectedCasualMessageId = chosen.id
        }
    }

    func selectManualMessage(_ id: String) {
        guard casualMessages.contains(where: { $0.id == id }) else { return }
        selectedCasualMessageId = id
        isManualCasualMessage = true
    }

    func resetToAutoMessage() {
        isManualCasualMessage = false
        selectedCasualMessageId = autoSelectedCasualMessageId
    }

    func toggleFavorite(messageId: String) {
        guard let index = casualMessages.firstIndex(where: { $0.id == messageId }) else { return }
        casualMessages[index].isFavorite.toggle()
        let newState = casualMessages[index].isFavorite

        let descriptor = FetchDescriptor<CasualMessagePreferenceRecord>(
            predicate: #Predicate { $0.messageId == messageId }
        )
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.isFavorite = newState
            existing.updatedAt = .now
        } else {
            let record = CasualMessagePreferenceRecord(
                messageId: messageId,
                isFavorite: newState,
                updatedAt: .now
            )
            modelContext.insert(record)
        }
        try? modelContext.save()
    }

    // MARK: - Name Tag Preview (Phase 2 Ready)

    func buildNameTagPayload() -> NameTagPayload {
        buildNameTagPayload(displayMode: nameTagDisplayMode)
    }

    func buildNameTagPayload(displayMode: DisplayMode) -> NameTagPayload {
        NameTagPayload(
            displayMode: displayMode,
            name: profile.trimmedName,
            optionalAffiliationLines: profile.visibleOptionalFields,
            fatigueScore: displayMode == .business ? fatigueSnapshot.score : nil,
            fatigueLevelText: displayMode == .business ? fatigueSnapshot.scoreLevel?.rawValue : nil,
            sleepinessScore: displayMode == .business ? sleepinessSnapshot.score : nil,
            sleepinessLevelText: displayMode == .business ? sleepinessSnapshot.scoreLevel?.rawValue : nil,
            casualMessageText: activeCasualMessage.text,
            updatedAt: lastUpdatedAt
        )
    }

    func buildNameTagWirePayload(displayMode: DisplayMode? = nil) -> NameTagWirePayload {
        let payload = buildNameTagPayload(displayMode: displayMode ?? nameTagDisplayMode)
        return NameTagWirePayload.make(from: payload, profile: profile)
    }

    /// ユーザーの明示操作時のみ実行する（HealthKit 更新・推定更新では自動送信しない）。
    @MainActor
    @discardableResult
    func testNameTagConnection(now: Date = .now) async -> Bool {
        guard !isTestingNameTagConnection else { return false }
        if let portError = nameTagPortValidationError {
            lastNameTagConnectionTestSucceeded = false
            lastNameTagConnectionTestDate = now
            lastNameTagConnectionTestMessage = portError
            persistConnectionTestOutcome()
            return false
        }
        isTestingNameTagConnection = true
        defer { isTestingNameTagConnection = false }

        do {
            let healthResult = try await wifiNameTagTransport.testConnectionWithHost()
            let health = healthResult.value
            recordReachableNameTagHost(healthResult.host)
            let backendLabel = health.displayBackend ?? "display"
            let touchLabel = (health.touchAvailable == true) ? "タッチ有効" : "タッチ待機/未接続"
            lastNameTagConnectionTestSucceeded = true
            lastNameTagConnectionTestDate = now
            lastNameTagConnectionTestMessage = "接続成功（\(healthResult.host)・\(backendLabel)・\(touchLabel)）"
            persistConnectionTestOutcome()
            return true
        } catch {
            lastNameTagConnectionTestSucceeded = false
            lastNameTagConnectionTestDate = now
            lastNameTagConnectionTestMessage = error.localizedDescription
            persistConnectionTestOutcome()
            return false
        }
    }

    /// ユーザーの明示操作時のみ実行する（送信前確認を経由して呼び出す）。
    @MainActor
    @discardableResult
    func sendCurrentNameTagPayload(
        displayMode: DisplayMode? = nil,
        now: Date = .now
    ) async -> Bool {
        guard !isSendingNameTag, !isAutoSyncingNameTag else { return false }
        if let portError = nameTagPortValidationError {
            lastNameTagConnectionTestSucceeded = false
            lastNameTagConnectionTestDate = now
            lastNameTagSendDate = now
            lastNameTagSendSucceeded = false
            lastNameTagSendResultMessage = "送信失敗: \(portError)"
            persistConnectionTestOutcome()
            persistNameTagSendOutcome()
            return false
        }
        isSendingNameTag = true
        defer { isSendingNameTag = false }

        let targetMode = displayMode ?? nameTagDisplayMode
        let payload = NameTagDemo.payload(mode: targetMode, now: now)

        do {
            let sendResult = try await wifiNameTagTransport.sendNameTagPayloadWithHost(payload, profile: nil)
            recordReachableNameTagHost(sendResult.host)
            lastNameTagConnectionTestSucceeded = true
            lastNameTagConnectionTestDate = now
            lastNameTagSendDate = now
            lastNameTagSendSucceeded = true
            lastNameTagSendResultMessage = "\(targetMode.label) モードで送信しました（\(sendResult.host)・\(now.formatted(date: .numeric, time: .shortened))）"
            recordSentNameTagFingerprint(payload.contentFingerprint, postedAt: now)
            persistConnectionTestOutcome()
            persistNameTagSendOutcome()
            return true
        } catch {
            if case WiFiNameTagTransportError.unauthorized = error {
                lastNameTagConnectionTestSucceeded = false
            } else if case WiFiNameTagTransportError.timedOut = error {
                lastNameTagConnectionTestSucceeded = false
            } else if case WiFiNameTagTransportError.unreachable = error {
                lastNameTagConnectionTestSucceeded = false
            }
            lastNameTagSendDate = now
            lastNameTagSendSucceeded = false
            lastNameTagSendResultMessage = "送信失敗: \(error.localizedDescription)"
            persistConnectionTestOutcome()
            persistNameTagSendOutcome()
            return false
        }
    }

    // MARK: - NameTag Auto-Sync (2-A Recovery + 1-A Evaluation Diff)

    /// アプリ起動・フォアグラウンド復帰時に HealthKit 自動更新（1-A）と Pi 待機/鮮度復旧（2-A）を重複 POST なしで連携実行する。
    @MainActor
    func handleAppActivation(
        now: Date = .now,
        calendar: Calendar = .current,
        autoSyncCooldown: TimeInterval = MockConditionStore.defaultNameTagAutoSyncCooldown
    ) async {
        let postTimeBeforeActivation = lastSuccessfulNameTagPostDate
        _ = await performAutoRefreshIfNeeded(now: now, calendar: calendar)
        // HealthKit 再評価に連動した 1-A がこの起動/復帰内で既に POST 済みなら 2-A を重複実行しない
        if let afterPost = lastSuccessfulNameTagPostDate,
           afterPost != postTimeBeforeActivation {
            return
        }
        await performNameTagAutoRecoveryIfNeeded(now: now, cooldown: autoSyncCooldown)
    }

    /// 2-A：起動・復帰時に Pi の状態を確認し、待機画面（hasPayload == false）または鮮度超過（isStale）のときのみ自動復帰送信する。
    @MainActor
    @discardableResult
    func performNameTagAutoRecoveryIfNeeded(
        now: Date = .now,
        cooldown: TimeInterval = MockConditionStore.defaultNameTagAutoSyncCooldown
    ) async -> Bool {
        await executeNameTagAutoSync(
            allowRecoveryWhenUnchanged: true,
            now: now,
            cooldown: cooldown
        )
    }

    /// 1-A：HealthKit 評価更新完了後、前回送信済み内容との差分があり、かつクールダウン経過後のみ自動更新する。
    @MainActor
    @discardableResult
    func performNameTagAutoSyncAfterEvaluationIfNeeded(
        now: Date = .now,
        cooldown: TimeInterval = MockConditionStore.defaultNameTagAutoSyncCooldown
    ) async -> Bool {
        await executeNameTagAutoSync(
            allowRecoveryWhenUnchanged: false,
            now: now,
            cooldown: cooldown
        )
    }

    @MainActor
    private func executeNameTagAutoSync(
        allowRecoveryWhenUnchanged: Bool,
        now: Date,
        cooldown: TimeInterval
    ) async -> Bool {
        guard isNameTagAutoSyncEnabled, hasCompletedOnboarding else { return false }
        guard !isResettingData, !isSendingNameTag, !isTestingNameTagConnection, !isAutoSyncingNameTag else {
            return false
        }
        guard nameTagPortValidationError == nil,
              (try? nameTagWiFiConfiguration.validatedCandidateURLs(
                requireAuthToken: true,
                preferredHost: lastReachableNameTagHost
              )) != nil else {
            return false
        }

        let targetMode = nameTagDisplayMode
        if nameTagAutoSyncScope == .casualOnly && targetMode != .casual {
            recordNameTagAutoSyncOutcome(
                succeeded: nil,
                message: "CASUAL のみ自動更新設定のため、BUSINESS モード中は自動送信しませんでした",
                at: now
            )
            return false
        }

        let payload = NameTagDemo.payload(mode: targetMode, now: now)
        let currentFingerprint = payload.contentFingerprint
        let hasContentChanged = (lastSentNameTagFingerprint != currentFingerprint)

        if !allowRecoveryWhenUnchanged {
            guard hasContentChanged else { return false }
            if let lastPost = lastSuccessfulNameTagPostDate,
               now.timeIntervalSince(lastPost) < cooldown {
                recordNameTagAutoSyncOutcome(
                    succeeded: nil,
                    message: "クールダウン中のため自動送信を待機しています",
                    at: now
                )
                return false
            }
        }

        let generation = dataResetGeneration
        isAutoSyncingNameTag = true
        defer { isAutoSyncingNameTag = false }

        do {
            let statusResult = try await wifiNameTagTransport.fetchStatusWithHost()
            let status = statusResult.value
            recordReachableNameTagHost(statusResult.host)
            guard generation == dataResetGeneration, !isResettingData else { return false }

            if status.localModeOverride {
                recordNameTagAutoSyncOutcome(
                    succeeded: nil,
                    message: "名札側で一時表示切替中のため自動上書きを保留しました",
                    at: now
                )
                return false
            }

            let needsRecovery = !status.hasPayload || status.isStale
            let shouldPost: Bool
            if allowRecoveryWhenUnchanged {
                shouldPost = needsRecovery
            } else {
                shouldPost = hasContentChanged || needsRecovery
            }

            guard shouldPost else { return false }

            let sendResult = try await wifiNameTagTransport.sendNameTagPayloadWithHost(payload, profile: nil)
            recordReachableNameTagHost(sendResult.host)
            guard generation == dataResetGeneration, !isResettingData else { return false }

            recordSentNameTagFingerprint(currentFingerprint, postedAt: now)
            let reasonLabel = (!status.hasPayload)
                ? "待機画面から自動復帰"
                : (status.isStale ? "鮮度期限超過から自動更新" : "評価更新を自動反映")
            recordNameTagAutoSyncOutcome(
                succeeded: true,
                message: "\(reasonLabel)（\(targetMode.label)・\(sendResult.host)・\(now.formatted(date: .numeric, time: .shortened))）",
                at: now
            )
            Self.logger.info("nameTagAutoSync succeeded reason=\(reasonLabel, privacy: .public) mode=\(targetMode.rawValue, privacy: .public)")
            return true
        } catch {
            guard generation == dataResetGeneration, !isResettingData else { return false }
            Self.logger.debug("nameTagAutoSync skipped or unreachable error=\(error.localizedDescription, privacy: .public)")
            recordNameTagAutoSyncOutcome(
                succeeded: false,
                message: "ローカル Wi-Fi 未接続または通信タイムアウトのため保留（\(now.formatted(date: .omitted, time: .shortened))）",
                at: now
            )
            return false
        }
    }

    private func recordSentNameTagFingerprint(_ fingerprint: NameTagPayloadFingerprint, postedAt: Date) {
        lastSentNameTagFingerprint = fingerprint
        lastSuccessfulNameTagPostDate = postedAt
        if let encoded = try? JSONEncoder().encode(fingerprint) {
            userDefaults.set(encoded, forKey: DefaultsKey.lastSentNameTagFingerprintData)
        }
        userDefaults.set(postedAt, forKey: DefaultsKey.lastSuccessfulNameTagPostDate)
    }

    private func recordNameTagAutoSyncOutcome(succeeded: Bool?, message: String?, at date: Date) {
        lastNameTagAutoSyncDate = date
        lastNameTagAutoSyncSucceeded = succeeded
        lastNameTagAutoSyncResultMessage = message
        userDefaults.set(date, forKey: DefaultsKey.lastNameTagAutoSyncDate)
        if let succeeded {
            userDefaults.set(succeeded, forKey: DefaultsKey.lastNameTagAutoSyncSucceeded)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagAutoSyncSucceeded)
        }
        if let message {
            userDefaults.set(message, forKey: DefaultsKey.lastNameTagAutoSyncResultMessage)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagAutoSyncResultMessage)
        }
    }

    private func recordReachableNameTagHost(_ host: String) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if lastReachableNameTagHost?.caseInsensitiveCompare(trimmed) != .orderedSame {
            lastReachableNameTagHost = trimmed
            userDefaults.set(trimmed, forKey: DefaultsKey.lastReachableNameTagHost)
        }
    }

    private func clearNameTagConnectionTestState() {
        lastNameTagConnectionTestSucceeded = nil
        lastNameTagConnectionTestDate = nil
        lastNameTagConnectionTestMessage = nil
        lastReachableNameTagHost = nil
        userDefaults.removeObject(forKey: DefaultsKey.lastNameTagConnectionTestSucceeded)
        userDefaults.removeObject(forKey: DefaultsKey.lastNameTagConnectionTestDate)
        userDefaults.removeObject(forKey: DefaultsKey.lastNameTagConnectionTestMessage)
        userDefaults.removeObject(forKey: DefaultsKey.lastReachableNameTagHost)
    }

    private func persistConnectionTestOutcome() {
        if let succeeded = lastNameTagConnectionTestSucceeded {
            userDefaults.set(succeeded, forKey: DefaultsKey.lastNameTagConnectionTestSucceeded)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagConnectionTestSucceeded)
        }
        if let date = lastNameTagConnectionTestDate {
            userDefaults.set(date, forKey: DefaultsKey.lastNameTagConnectionTestDate)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagConnectionTestDate)
        }
        if let message = lastNameTagConnectionTestMessage {
            userDefaults.set(message, forKey: DefaultsKey.lastNameTagConnectionTestMessage)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagConnectionTestMessage)
        }
    }

    private func persistNameTagSendOutcome() {
        if let date = lastNameTagSendDate {
            userDefaults.set(date, forKey: DefaultsKey.lastNameTagSendDate)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagSendDate)
        }
        if let succeeded = lastNameTagSendSucceeded {
            userDefaults.set(succeeded, forKey: DefaultsKey.lastNameTagSendSucceeded)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagSendSucceeded)
        }
        if let message = lastNameTagSendResultMessage {
            userDefaults.set(message, forKey: DefaultsKey.lastNameTagSendResultMessage)
        } else {
            userDefaults.removeObject(forKey: DefaultsKey.lastNameTagSendResultMessage)
        }
    }

    // MARK: - Data Deletion (Local App Data Only; Does Not Touch HealthKit)

    func deleteAllAppData() {
        if let profiles = try? modelContext.fetch(FetchDescriptor<UserProfileRecord>()) {
            profiles.forEach { modelContext.delete($0) }
        }
        if let preferences = try? modelContext.fetch(FetchDescriptor<CasualMessagePreferenceRecord>()) {
            preferences.forEach { modelContext.delete($0) }
        }
        if let corrections = try? modelContext.fetch(FetchDescriptor<UserCorrectionRecord>()) {
            corrections.forEach { modelContext.delete($0) }
        }
        if let estimates = try? modelContext.fetch(FetchDescriptor<ConditionEstimateRecord>()) {
            estimates.forEach { modelContext.delete($0) }
        }
        try? modelContext.save()

        let keysToClear = [
            DefaultsKey.initialDisplayMode,
            DefaultsKey.displayMode,
            DefaultsKey.nameTagDisplayMode,
            DefaultsKey.sleepGoalHours,
            DefaultsKey.selectedCasualMessageId,
            DefaultsKey.isManualCasualMessage,
            DefaultsKey.lastAutoMessageId,
            DefaultsKey.lastStateKey,
            DefaultsKey.lastAutoSelectedAt,
            DefaultsKey.hasCompletedOnboarding,
            DefaultsKey.hasRequestedHealthKitAuthorization,
            DefaultsKey.lastAutoRefreshAttemptAt,
            DefaultsKey.lastSuccessfulHealthKitFetchAt,
            DefaultsKey.lastObserverNotificationAt,
            DefaultsKey.lastObserverRefreshAt,
            DefaultsKey.lastObserverRefreshSucceeded,
            DefaultsKey.lastObserverRefreshErrorMessage,
            DefaultsKey.observerNotificationCount,
            DefaultsKey.previousSleepCycleBoundaryMinutes,
            DefaultsKey.nameTagServerHost,
            DefaultsKey.nameTagFallbackHost,
            DefaultsKey.lastReachableNameTagHost,
            DefaultsKey.nameTagServerPort,
            DefaultsKey.nameTagAuthToken,
            DefaultsKey.lastNameTagConnectionTestSucceeded,
            DefaultsKey.lastNameTagConnectionTestDate,
            DefaultsKey.lastNameTagConnectionTestMessage,
            DefaultsKey.lastNameTagSendDate,
            DefaultsKey.lastNameTagSendSucceeded,
            DefaultsKey.lastNameTagSendResultMessage,
            DefaultsKey.nameTagAutoSyncEnabled,
            DefaultsKey.nameTagAutoSyncScope,
            DefaultsKey.lastSentNameTagFingerprintData,
            DefaultsKey.lastNameTagAutoSyncDate,
            DefaultsKey.lastNameTagAutoSyncSucceeded,
            DefaultsKey.lastNameTagAutoSyncResultMessage,
            DefaultsKey.lastSuccessfulNameTagPostDate
        ]
        keysToClear.forEach { userDefaults.removeObject(forKey: $0) }

        let now = Date.now
        let calendar = Calendar.current
        dataResetGeneration += 1
        isResettingData = true
        sleepGoalHours = 8.0
        hasRequestedHealthKitAuthorization = false
        nameTagServerHost = ""
        nameTagFallbackHost = ""
        lastReachableNameTagHost = nil
        nameTagServerPort = NameTagWiFiConfiguration.defaultPort
        nameTagPortValidationError = nil
        nameTagAuthToken = ""
        do {
            try tokenVault.delete()
            nameTagTokenStorageError = nil
        } catch {
            nameTagTokenStorageError = error.localizedDescription
        }
        isNameTagAutoSyncEnabled = false
        nameTagAutoSyncScope = .casualOnly
        isResettingData = false

        hasCompletedOnboarding = false
        userDefaults.removeObject(forKey: DefaultsKey.hasCompletedOnboarding)
        isAutoRefreshing = false
        lastRefreshTrigger = nil
        lastSuccessfulRefreshTrigger = nil
        lastAutoRefreshAttemptDate = nil
        lastObserverNotificationDate = nil
        lastObserverRefreshDate = nil
        lastObserverRefreshSucceeded = nil
        lastObserverRefreshErrorMessage = nil
        observerNotificationCount = 0
        lastNameTagConnectionTestSucceeded = nil
        lastNameTagConnectionTestDate = nil
        lastNameTagConnectionTestMessage = nil
        lastNameTagSendDate = nil
        lastNameTagSendSucceeded = nil
        lastNameTagSendResultMessage = nil
        isTestingNameTagConnection = false
        isSendingNameTag = false
        isAutoSyncingNameTag = false
        lastSentNameTagFingerprint = nil
        lastSuccessfulNameTagPostDate = nil
        lastNameTagAutoSyncDate = nil
        lastNameTagAutoSyncSucceeded = nil
        lastNameTagAutoSyncResultMessage = nil
        hasPendingObserverFollowUpRefresh = false
        isHandlingObserverFollowUp = false
        while !pendingObserverCompletionBoxes.isEmpty {
            pendingObserverCompletionBoxes.removeFirst().completeOnce()
        }
        observationSnapshot = healthDataProvider.currentObservationSnapshot()
        Task { @MainActor [weak self] in
            await self?.disableHealthKitBackgroundDelivery()
        }

        profile = UserProfile(name: "", company: "", department: "", title: "")
        initialDisplayMode = .business
        displayMode = .business
        nameTagDisplayMode = .business
        correctionHistory = []
        estimateHistory = []
        let emptyDaily = Self.buildDailyHistory(from: [], referenceDate: now, calendar: calendar)
        dailyHistory = emptyDaily
        personalBaseline = PersonalBaselineSummary.empty(
            targetDay: calendar.startOfDay(for: now),
            calendar: calendar
        )
        currentSleepCycleBoundary = nil
        previousSleepCycleBoundaryMinutes = nil
        casualMessages = Self.makeCasualMessageCatalog(favoriteMap: [:])
        isManualCasualMessage = false
        lastStateKey = nil
        lastAutoSelectedAt = nil
        healthDataSnapshot = nil
        isLoadingHealthKit = false
        lastHealthKitFetchDate = nil
        healthKitErrorMessage = nil
        lastEvaluatedAt = nil
        currentEvaluationTargetDate = nil
        evaluationErrorMessage = nil
        hasFreshEvaluationResult = false
        lastUpdatedAt = now
        dataStatusSummary = "未取得（更新ボタンから HealthKit データを取得してください）"

        let initial = Self.makeInitialSnapshots(
            weeklySeries: Array(emptyDaily.suffix(7)),
            sleepGoalHours: sleepGoalHours,
            referenceDate: now,
            calendar: calendar,
            isHealthDataAvailable: healthDataProvider.isHealthDataAvailable,
            hasRequestedAuthorization: false
        )
        fatigueSnapshot = initial.fatigue
        sleepinessSnapshot = initial.sleepiness
        recentFatigueTrend = RecentFatigueTrendSnapshot.indeterminate(
            reasonText: "まだ HealthKit データを取得していないため、最近の傾向を判定できません。"
        )

        updateAutoCasualMessageIfNeeded(
            fatigueScore: fatigueSnapshot.score,
            sleepinessScore: sleepinessSnapshot.score,
            at: now
        )
    }

    // MARK: - Private Loaders & Helpers

    private static func loadProfile(from context: ModelContext) -> UserProfile {
        let descriptor = FetchDescriptor<UserProfileRecord>(
            predicate: #Predicate { $0.id == "primary" }
        )
        if let record = try? context.fetch(descriptor).first {
            return record.asUserProfile
        }
        return UserProfile(name: "", company: "", department: "", title: "")
    }

    private static func loadCorrectionHistory(from context: ModelContext) -> [CorrectionHistoryItem] {
        let descriptor = FetchDescriptor<UserCorrectionRecord>(
            sortBy: [SortDescriptor(\.respondedAt, order: .reverse)]
        )
        guard let records = try? context.fetch(descriptor) else { return [] }
        return records.compactMap(\.asHistoryItem)
    }

    private static func loadEstimateHistory(from context: ModelContext) -> [ConditionEstimateHistoryItem] {
        let descriptor = FetchDescriptor<ConditionEstimateRecord>(
            sortBy: [SortDescriptor(\.evaluatedAt, order: .reverse)]
        )
        guard let records = try? context.fetch(descriptor) else { return [] }
        return records.map(\.asHistoryItem)
    }

    private static func loadFavoriteMap(from context: ModelContext) -> [String: Bool] {
        guard let records = try? context.fetch(FetchDescriptor<CasualMessagePreferenceRecord>()) else {
            return [:]
        }
        var map: [String: Bool] = [:]
        for record in records {
            map[record.messageId] = record.isFavorite
        }
        return map
    }

    private static func buildDailyHistory(
        from items: [ConditionEstimateHistoryItem],
        referenceDate: Date,
        calendar: Calendar
    ) -> [DailyScorePoint] {
        let days = HealthDataProcessor.localDayWindow(referenceDate: referenceDate, days: 30, calendar: calendar)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d"

        return days.map { day in
            let dayKey = ConditionEstimateHistoryItem.localDayKey(for: day, calendar: calendar)
            let dayRecords = items.filter { $0.belongsToDay(day, dayKey: dayKey, calendar: calendar) }
            if let latest = dayRecords.first {
                let note: String?
                if dayRecords.count > 1 {
                    note = "同日 \(dayRecords.count)回更新（最新評価時刻：\(latest.evaluatedAt.formatted(date: .omitted, time: .shortened))）"
                } else {
                    note = "評価時刻：\(latest.evaluatedAt.formatted(date: .omitted, time: .shortened))"
                }
                return DailyScorePoint(
                    id: day,
                    date: day,
                    shortLabel: formatter.string(from: day),
                    fatigueScore: latest.fatigueScore,
                    sleepinessScore: latest.sleepinessScore,
                    dataSummary: latest.dataSummary,
                    note: note,
                    evaluationCount: dayRecords.count,
                    latestEvaluatedAt: latest.evaluatedAt
                )
            } else {
                return DailyScorePoint(
                    id: day,
                    date: day,
                    shortLabel: formatter.string(from: day),
                    fatigueScore: nil,
                    sleepinessScore: nil,
                    dataSummary: "未評価・データ未記録（欠測日を0として扱わない）",
                    note: "この日の評価記録はありません",
                    evaluationCount: 0,
                    latestEvaluatedAt: nil
                )
            }
        }
    }

    private static func latestRetainedReference(
        for kind: MetricKind,
        in history: [ConditionEstimateHistoryItem]
    ) -> RetainedReferenceScore? {
        for item in history {
            let maybeScore = (kind == .fatigue) ? item.fatigueScore : item.sleepinessScore
            if let score = maybeScore {
                let status = (kind == .fatigue) ? item.fatigueOverallStatus : item.sleepinessOverallStatus
                return RetainedReferenceScore(
                    score: score,
                    scoreLevel: ScoreLevel(score: score),
                    evaluatedAt: item.evaluatedAt,
                    latestSourceDataDate: item.latestSourceDataDate ?? item.healthKitFetchedAt ?? item.evaluatedAt,
                    overallStatusAtCalculation: status,
                    retentionInterval: ScoreFreshnessEvaluator.retentionInterval(for: kind)
                )
            }
        }
        return nil
    }

    private static func buildEvaluatedMetricSnapshot(
        kind: MetricKind,
        score: Int?,
        overallStatus: OverallEvaluationStatus,
        sufficiencyPercent: Int,
        missingItems: [String],
        shortDescription: String,
        reasonText: String,
        elements: [MetricElementSample],
        weeklySeries: [DailyScorePoint],
        evaluatedAt: Date,
        latestSourceDataDate: Date?,
        retainedReference: RetainedReferenceScore?,
        hasFreshEvaluationResult: Bool,
        isHealthKitAvailable: Bool,
        hasRequestedAuthorization: Bool,
        isLoadingHealthKit: Bool,
        hasAnyFetchedSample: Bool,
        hasFetchError: Bool,
        lastFetchDate: Date?
    ) -> MetricSnapshot {
        let freshness = ScoreFreshnessEvaluator.evaluateFreshness(
            kind: kind,
            currentScore: score,
            hasFreshEvaluationResult: hasFreshEvaluationResult,
            retainedReference: retainedReference,
            now: evaluatedAt
        )
        let displayStatus = ScoreFreshnessEvaluator.resolveDisplayStatus(
            kind: kind,
            currentScore: score,
            overallStatus: overallStatus,
            freshnessState: freshness,
            isHealthKitAvailable: isHealthKitAvailable,
            hasRequestedHealthKitAuthorization: hasRequestedAuthorization,
            isLoadingHealthKit: isLoadingHealthKit,
            hasAnyFetchedSample: hasAnyFetchedSample,
            hasFetchError: hasFetchError,
            lastHealthKitFetchDate: lastFetchDate
        )
        return MetricSnapshot(
            kind: kind,
            score: score,
            overallStatus: overallStatus,
            sufficiencyPercent: sufficiencyPercent,
            missingItems: missingItems,
            shortDescription: shortDescription,
            reasonText: reasonText,
            elements: elements,
            weeklySeries: weeklySeries,
            freshnessState: freshness,
            displayStatus: displayStatus,
            evaluatedAt: evaluatedAt,
            latestSourceDataDate: latestSourceDataDate,
            retainedReference: retainedReference
        )
    }

    private static func makeInitialSnapshots(
        weeklySeries: [DailyScorePoint],
        sleepGoalHours: Double,
        referenceDate: Date,
        calendar: Calendar,
        isHealthDataAvailable: Bool,
        hasRequestedAuthorization: Bool = false
    ) -> (fatigue: MetricSnapshot, sleepiness: MetricSnapshot) {
        let empty = HealthDataSnapshot.empty(
            isHealthDataAvailable: isHealthDataAvailable,
            fetchedAt: referenceDate,
            calendar: calendar
        )
        let eval = ConditionScoringEngine.evaluate(
            snapshot: empty,
            sleepGoalHours: sleepGoalHours,
            evaluationDate: referenceDate,
            calendar: calendar
        )
        let initialDisplayStatus: ConditionDisplayStatus =
            (!isHealthDataAvailable || !hasRequestedAuthorization)
            ? .healthKitUnavailableOrDenied
            : .waitingForUpdate
        let fatigue = MetricSnapshot(
            kind: .fatigue,
            score: nil,
            overallStatus: .buildingBaseline,
            sufficiencyPercent: 0,
            missingItems: eval.fatigue.missingItems,
            shortDescription: "HealthKit から最新データを取得して潜在的疲労度を推定します。",
            reasonText: "まだ HealthKit データを取得していないため潜在的疲労度を算出していません。コンディション画面の更新ボタン、または「設定 > ヘルスケア連携」からデータを取得してください。",
            elements: eval.fatigue.elements,
            weeklySeries: weeklySeries,
            freshnessState: .insufficient,
            displayStatus: initialDisplayStatus,
            evaluatedAt: nil,
            latestSourceDataDate: nil,
            retainedReference: nil
        )
        let sleepiness = MetricSnapshot(
            kind: .sleepiness,
            score: nil,
            overallStatus: .buildingBaseline,
            sufficiencyPercent: 0,
            missingItems: eval.sleepiness.missingItems,
            shortDescription: "HealthKit から最新データを取得して眠気リスクを推定します。",
            reasonText: "まだ HealthKit データを取得していないため眠気リスクを算出していません。コンディション画面の更新ボタン、または「設定 > ヘルスケア連携」からデータを取得してください。",
            elements: eval.sleepiness.elements,
            weeklySeries: weeklySeries,
            freshnessState: .insufficient,
            displayStatus: initialDisplayStatus,
            evaluatedAt: nil,
            latestSourceDataDate: nil,
            retainedReference: nil
        )
        return (fatigue, sleepiness)
    }

    private static func makeSnapshotsFromHistoryItem(
        _ item: ConditionEstimateHistoryItem,
        allHistory: [ConditionEstimateHistoryItem],
        weeklySeries: [DailyScorePoint],
        sleepGoalHours: Double,
        referenceDate: Date,
        isHealthKitAvailable: Bool,
        hasRequestedAuthorization: Bool
    ) -> (fatigue: MetricSnapshot, sleepiness: MetricSnapshot) {
        let fatigueShort: String
        if let score = item.fatigueScore, let level = item.fatigueLevel {
            fatigueShort = "前回評価（\(item.evaluatedAt.formatted(date: .numeric, time: .shortened))）：\(score)（\(level.rawValue)）"
        } else {
            fatigueShort = "前回評価（\(item.evaluatedAt.formatted(date: .numeric, time: .shortened))）：\(item.fatigueOverallStatus.displayLabel)・評価材料不足"
        }

        let sleepinessShort: String
        if let score = item.sleepinessScore, let level = item.sleepinessLevel {
            sleepinessShort = "前回評価（\(item.evaluatedAt.formatted(date: .numeric, time: .shortened))）：\(score)（\(level.rawValue)）"
        } else {
            sleepinessShort = "前回評価（\(item.evaluatedAt.formatted(date: .numeric, time: .shortened))）：\(item.sleepinessOverallStatus.displayLabel)・評価材料不足"
        }

        let placeholderEmpty = HealthDataSnapshot.empty(isHealthDataAvailable: true, fetchedAt: item.evaluatedAt)
        let emptyEval = ConditionScoringEngine.evaluate(
            snapshot: placeholderEmpty,
            sleepGoalHours: sleepGoalHours,
            evaluationDate: item.evaluatedAt
        )

        let fatigueRef = latestRetainedReference(for: .fatigue, in: allHistory)
        let fatigueFreshness = ScoreFreshnessEvaluator.evaluateFreshness(
            kind: .fatigue,
            currentScore: nil,
            hasFreshEvaluationResult: false,
            retainedReference: fatigueRef,
            now: referenceDate
        )
        let fatigueStatus = ScoreFreshnessEvaluator.resolveDisplayStatus(
            kind: .fatigue,
            currentScore: nil,
            overallStatus: item.fatigueOverallStatus,
            freshnessState: fatigueFreshness,
            isHealthKitAvailable: isHealthKitAvailable,
            hasRequestedHealthKitAuthorization: hasRequestedAuthorization,
            isLoadingHealthKit: false,
            hasAnyFetchedSample: true,
            hasFetchError: false,
            lastHealthKitFetchDate: item.healthKitFetchedAt
        )

        let sleepinessRef = latestRetainedReference(for: .sleepiness, in: allHistory)
        let sleepinessFreshness = ScoreFreshnessEvaluator.evaluateFreshness(
            kind: .sleepiness,
            currentScore: nil,
            hasFreshEvaluationResult: false,
            retainedReference: sleepinessRef,
            now: referenceDate
        )
        let sleepinessStatus = ScoreFreshnessEvaluator.resolveDisplayStatus(
            kind: .sleepiness,
            currentScore: nil,
            overallStatus: item.sleepinessOverallStatus,
            freshnessState: sleepinessFreshness,
            isHealthKitAvailable: isHealthKitAvailable,
            hasRequestedHealthKitAuthorization: hasRequestedAuthorization,
            isLoadingHealthKit: false,
            hasAnyFetchedSample: true,
            hasFetchError: false,
            lastHealthKitFetchDate: item.healthKitFetchedAt
        )

        let fatigue = MetricSnapshot(
            kind: .fatigue,
            score: fatigueFreshness == .expired ? nil : item.fatigueScore,
            overallStatus: item.fatigueOverallStatus,
            sufficiencyPercent: item.fatigueSufficiencyPercent,
            missingItems: item.fatigueMissingItems,
            shortDescription: fatigueShort,
            reasonText: item.fatigueReasonText,
            elements: emptyEval.fatigue.elements,
            weeklySeries: weeklySeries,
            freshnessState: fatigueFreshness,
            displayStatus: fatigueStatus,
            evaluatedAt: item.evaluatedAt,
            latestSourceDataDate: item.latestSourceDataDate ?? item.healthKitFetchedAt,
            retainedReference: fatigueRef
        )
        let sleepiness = MetricSnapshot(
            kind: .sleepiness,
            score: sleepinessFreshness == .expired ? nil : item.sleepinessScore,
            overallStatus: item.sleepinessOverallStatus,
            sufficiencyPercent: item.sleepinessSufficiencyPercent,
            missingItems: item.sleepinessMissingItems,
            shortDescription: sleepinessShort,
            reasonText: item.sleepinessReasonText,
            elements: emptyEval.sleepiness.elements,
            weeklySeries: weeklySeries,
            freshnessState: sleepinessFreshness,
            displayStatus: sleepinessStatus,
            evaluatedAt: item.evaluatedAt,
            latestSourceDataDate: item.latestSourceDataDate ?? item.healthKitFetchedAt,
            retainedReference: sleepinessRef
        )
        return (fatigue, sleepiness)
    }

    private static func makeCasualMessageCatalog(favoriteMap: [String: Bool]) -> [CasualMessageItem] {
        let templates: [(id: String, text: String, stateKey: String, description: String)] = [
            ("msg_full_power", "本日、絶好調で稼働中！", "low_low", "疲労低め・眠気低め"),
            ("msg_cruise_control", "快適巡航モード、視界良好です。", "low_low", "疲労低め・眠気低め"),
            ("msg_eyelid_low_pressure", "まぶたに低気圧が接近中。", "low_high", "疲労低め・眠気高め"),
            ("msg_coffee_needed", "カフェイン補給を検討する時間帯かも。", "low_medium", "疲労低め・眠気中程度"),
            ("msg_brain_server", "脳内サーバー、処理能力低下中。", "medium_medium", "疲労中程度・眠気中程度"),
            ("msg_eco_mode", "本日は省エネモードで営業中。", "medium_high", "疲労中程度・眠気高め"),
            ("msg_steady_pace", "無理せず安全運転のペースで進行中。", "medium_low", "疲労中程度・眠気低め"),
            ("msg_battery_low", "人間バッテリー、残量低下中。", "high_high", "疲労高め・眠気高め"),
            ("msg_recharging_soon", "そろそろ充電タイムの予約をおすすめ中。", "high_medium", "疲労高め・眠気中程度"),
            ("msg_body_tired_eyes_awake", "体は少しお疲れ、頭は意外ときりっと稼働中。", "high_low", "疲労高め・眠気低め"),
            ("msg_collecting_data", "ただいまコンディションの基準づくりを進行中。", "insufficient", "基準値作成中・評価材料不足")
        ]

        return templates.map { item in
            CasualMessageItem(
                id: item.id,
                text: item.text,
                stateKey: item.stateKey,
                stateDescription: item.description,
                isFavorite: favoriteMap[item.id] ?? false
            )
        }
    }
}
