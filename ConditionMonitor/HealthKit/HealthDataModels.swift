import Foundation

enum HealthKitMetricKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case hrv
    case restingHeartRate
    case sleep
    case activeEnergy

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .hrv:
            return "心拍変動（HRV / SDNN）"
        case .restingHeartRate:
            return "安静時心拍数"
        case .sleep:
            return "睡眠（sleepAnalysis）"
        case .activeEnergy:
            return "アクティブエネルギー"
        }
    }

    var unitSymbol: String {
        switch self {
        case .hrv:
            return "ms"
        case .restingHeartRate:
            return "bpm"
        case .sleep:
            return "時間"
        case .activeEnergy:
            return "kcal"
        }
    }

    var purposeSummary: String {
        switch self {
        case .hrv:
            return "潜在的疲労度の推定材料（14日間比較）"
        case .restingHeartRate:
            return "潜在的疲労度の推定材料（14日間比較）"
        case .sleep:
            return "潜在的疲労度・眠気リスクの推定材料（主睡眠・昼寝・72時間合計・覚醒時間）"
        case .activeEnergy:
            return "潜在的疲労度の補助材料（日別合計・単独で疲労を断定しない）"
        }
    }
}

struct HealthMetricSample: Identifiable, Hashable, Sendable {
    let id: UUID
    let kind: HealthKitMetricKind
    let startDate: Date
    let endDate: Date
    let measuredAt: Date
    let value: Double
    let unit: String
    let isAppleWatchSource: Bool

    init(
        id: UUID = UUID(),
        kind: HealthKitMetricKind,
        startDate: Date? = nil,
        endDate: Date? = nil,
        measuredAt: Date,
        value: Double,
        unit: String? = nil,
        isAppleWatchSource: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.startDate = startDate ?? measuredAt
        self.endDate = endDate ?? measuredAt
        self.measuredAt = measuredAt
        self.value = value
        self.unit = unit ?? kind.unitSymbol
        self.isAppleWatchSource = isAppleWatchSource
    }
}

enum SleepStageCategory: String, Hashable, Sendable {
    case asleepCore
    case asleepDeep
    case asleepREM
    case asleepUnspecified
    case asleepLegacy
    case awake
    case inBed

    var isAsleep: Bool {
        switch self {
        case .asleepCore, .asleepDeep, .asleepREM, .asleepUnspecified, .asleepLegacy:
            return true
        case .awake, .inBed:
            return false
        }
    }

    var isDetailedStage: Bool {
        switch self {
        case .asleepCore, .asleepDeep, .asleepREM, .awake:
            return true
        case .asleepUnspecified, .asleepLegacy, .inBed:
            return false
        }
    }
}

struct RawSleepSegment: Identifiable, Hashable, Sendable {
    let id: UUID
    let startDate: Date
    let endDate: Date
    let category: SleepStageCategory
    let isAppleWatchSource: Bool

    init(
        id: UUID = UUID(),
        startDate: Date,
        endDate: Date,
        category: SleepStageCategory,
        isAppleWatchSource: Bool = false
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.category = category
        self.isAppleWatchSource = isAppleWatchSource
    }
}

struct SleepTimeInterval: Hashable, Sendable {
    let startDate: Date
    let endDate: Date

    var durationSeconds: TimeInterval {
        max(0, endDate.timeIntervalSince(startDate))
    }

    func clipped(to start: Date, end: Date) -> SleepTimeInterval? {
        let clippedStart = max(startDate, start)
        let clippedEnd = min(endDate, end)
        guard clippedEnd > clippedStart else { return nil }
        return SleepTimeInterval(startDate: clippedStart, endDate: clippedEnd)
    }
}

struct SleepSession: Identifiable, Hashable, Sendable {
    let id: UUID
    let startDate: Date
    let endDate: Date
    let assignedLocalDay: Date
    let assignedSleepCycleDay: Date
    let asleepIntervals: [SleepTimeInterval]
    let awakeIntervals: [SleepTimeInterval]
    let sleepDurationSeconds: TimeInterval
    let awakeDurationSeconds: TimeInterval
    let unrecordedGapSeconds: TimeInterval
    let hasAwakeMeasurement: Bool
    var isMainSleep: Bool

    init(
        id: UUID = UUID(),
        startDate: Date,
        endDate: Date,
        assignedLocalDay: Date,
        assignedSleepCycleDay: Date? = nil,
        asleepIntervals: [SleepTimeInterval],
        awakeIntervals: [SleepTimeInterval],
        sleepDurationSeconds: TimeInterval,
        awakeDurationSeconds: TimeInterval,
        unrecordedGapSeconds: TimeInterval,
        hasAwakeMeasurement: Bool,
        isMainSleep: Bool
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.assignedLocalDay = assignedLocalDay
        self.assignedSleepCycleDay = assignedSleepCycleDay ?? assignedLocalDay
        self.asleepIntervals = asleepIntervals
        self.awakeIntervals = awakeIntervals
        self.sleepDurationSeconds = sleepDurationSeconds
        self.awakeDurationSeconds = awakeDurationSeconds
        self.unrecordedGapSeconds = unrecordedGapSeconds
        self.hasAwakeMeasurement = hasAwakeMeasurement
        self.isMainSleep = isMainSleep
    }

    var sleepDurationHours: Double {
        sleepDurationSeconds / 3600.0
    }

    var awakeDurationMinutes: Double {
        awakeDurationSeconds / 60.0
    }
}

struct DailySleepSummary: Hashable, Sendable {
    let localDay: Date
    let mainSleep: SleepSession?
    let naps: [SleepSession]
    let allSessions: [SleepSession]

    var mainSleepHours: Double? {
        mainSleep?.sleepDurationHours
    }

    var totalSleepHours: Double? {
        guard !allSessions.isEmpty else { return nil }
        return allSessions.reduce(0) { $0 + $1.sleepDurationHours }
    }

    var awakeMinutes: Double? {
        guard let mainSleep, mainSleep.hasAwakeMeasurement else { return nil }
        return mainSleep.awakeDurationMinutes
    }
}

struct DailyActiveEnergySummary: Hashable, Sendable {
    let localDay: Date
    /// データが存在しない日は nil（0 として扱わない）
    let totalKilocalories: Double?
}

/// 測定条件の区分（睡眠中・起床中）
enum MeasurementContext: String, Hashable, Sendable {
    case duringSleep = "睡眠中"
    case awake = "起床中"
}

/// ローリング24時間集計用の1時間単位アクティブエネルギーバケット
struct HourlyActiveEnergyBucket: Hashable, Sendable {
    let startDate: Date
    let endDate: Date
    /// 該当時間帯に実測サンプルがない場合は nil（0 kcal 実測と区別する）
    let kilocalories: Double?

    var durationSeconds: TimeInterval {
        max(0, endDate.timeIntervalSince(startDate))
    }
}

enum MetricFetchStatus: Hashable, Sendable {
    case notRequested
    case available(daysCount: Int, sampleCount: Int)
    case noDataFound
    case unavailableOnDevice
    case failed(message: String)

    var statusText: String {
        switch self {
        case .notRequested:
            return "未取得"
        case .available:
            return "データを取得できました"
        case .noDataFound:
            return "該当するデータが見つかりません"
        case .unavailableOnDevice:
            return "この端末では利用できません"
        case .failed:
            return "データを取得できませんでした"
        }
    }
}

struct HealthKitMetricSummary: Identifiable, Hashable, Sendable {
    var id: HealthKitMetricKind { kind }
    let kind: HealthKitMetricKind
    let status: MetricFetchStatus
    let availableDaysCount: Int
    let totalWindowDays: Int
    let latestSampleDate: Date?
    let earliestAuthorizedDate: Date?
    let latestValueDisplayText: String?
}

struct HealthDataSnapshot: Hashable, Sendable {
    let isHealthDataAvailable: Bool
    let fetchedAt: Date
    let windowDays: [Date]
    let baselineWindowDays: [Date]
    let hrvSamplesByDay: [Date: [HealthMetricSample]]
    let restingHeartRateSamplesByDay: [Date: [HealthMetricSample]]
    let sleepSummariesByDay: [Date: DailySleepSummary]
    let allSleepSessions: [SleepSession]
    let recent72HoursSleepHours: Double?
    let recent72HoursSleepIntervals: [SleepTimeInterval]
    let activeEnergyByDay: [Date: DailyActiveEnergySummary]
    let hourlyActiveEnergyBuckets: [HourlyActiveEnergyBucket]
    let earliestAuthorizedDates: [HealthKitMetricKind: Date]
    let metricErrors: [HealthKitMetricKind: String]
    let metricSummaries: [HealthKitMetricSummary]
    let overallErrorMessage: String?

    init(
        isHealthDataAvailable: Bool,
        fetchedAt: Date,
        windowDays: [Date],
        baselineWindowDays: [Date],
        hrvSamplesByDay: [Date: [HealthMetricSample]],
        restingHeartRateSamplesByDay: [Date: [HealthMetricSample]],
        sleepSummariesByDay: [Date: DailySleepSummary],
        allSleepSessions: [SleepSession],
        recent72HoursSleepHours: Double?,
        recent72HoursSleepIntervals: [SleepTimeInterval],
        activeEnergyByDay: [Date: DailyActiveEnergySummary],
        hourlyActiveEnergyBuckets: [HourlyActiveEnergyBucket] = [],
        earliestAuthorizedDates: [HealthKitMetricKind: Date],
        metricErrors: [HealthKitMetricKind: String],
        metricSummaries: [HealthKitMetricSummary],
        overallErrorMessage: String?
    ) {
        self.isHealthDataAvailable = isHealthDataAvailable
        self.fetchedAt = fetchedAt
        self.windowDays = windowDays
        self.baselineWindowDays = baselineWindowDays
        self.hrvSamplesByDay = hrvSamplesByDay
        self.restingHeartRateSamplesByDay = restingHeartRateSamplesByDay
        self.sleepSummariesByDay = sleepSummariesByDay
        self.allSleepSessions = allSleepSessions
        self.recent72HoursSleepHours = recent72HoursSleepHours
        self.recent72HoursSleepIntervals = recent72HoursSleepIntervals
        self.activeEnergyByDay = activeEnergyByDay
        self.hourlyActiveEnergyBuckets = hourlyActiveEnergyBuckets
        self.earliestAuthorizedDates = earliestAuthorizedDates
        self.metricErrors = metricErrors
        self.metricSummaries = metricSummaries
        self.overallErrorMessage = overallErrorMessage
    }

    var allHRVSamples: [HealthMetricSample] {
        hrvSamplesByDay.values.flatMap { $0 }.sorted { $0.measuredAt < $1.measuredAt }
    }

    var allRestingHeartRateSamples: [HealthMetricSample] {
        restingHeartRateSamplesByDay.values.flatMap { $0 }.sorted { $0.measuredAt < $1.measuredAt }
    }

    var latestSourceDataDate: Date? {
        metricSummaries.compactMap(\.latestSampleDate).max()
    }

    func hrvSamples(in intervalStart: Date, to intervalEnd: Date) -> [HealthMetricSample] {
        allHRVSamples.filter { $0.value > 0 && $0.measuredAt > intervalStart && $0.measuredAt <= intervalEnd }
    }

    func restingHeartRateSamples(in intervalStart: Date, to intervalEnd: Date) -> [HealthMetricSample] {
        allRestingHeartRateSamples.filter { $0.value > 0 && $0.measuredAt > intervalStart && $0.measuredAt <= intervalEnd }
    }

    func rollingActiveEnergy(from intervalStart: Date, to intervalEnd: Date) -> Double? {
        HealthDataProcessor.rollingActiveEnergySum(
            buckets: hourlyActiveEnergyBuckets,
            from: intervalStart,
            to: intervalEnd
        )
    }

    var hrvAvailableDaysCount: Int {
        effectiveDaysCount(for: .hrv, in: windowDays)
    }

    var restingHeartRateAvailableDaysCount: Int {
        effectiveDaysCount(for: .restingHeartRate, in: windowDays)
    }

    var sleepAvailableDaysCount: Int {
        effectiveDaysCount(for: .sleep, in: windowDays)
    }

    var activeEnergyAvailableDaysCount: Int {
        effectiveDaysCount(for: .activeEnergy, in: windowDays)
    }

    func effectiveDaysCount(for kind: HealthKitMetricKind, in days: [Date]) -> Int {
        switch kind {
        case .hrv:
            return days.filter { !(hrvSamplesByDay[$0] ?? []).isEmpty }.count
        case .restingHeartRate:
            return days.filter { !(restingHeartRateSamplesByDay[$0] ?? []).isEmpty }.count
        case .sleep:
            return days.filter { sleepSummariesByDay[$0]?.mainSleep != nil }.count
        case .activeEnergy:
            return days.filter { activeEnergyByDay[$0]?.totalKilocalories != nil }.count
        }
    }

    func summary(for kind: HealthKitMetricKind) -> HealthKitMetricSummary? {
        metricSummaries.first(where: { $0.kind == kind })
    }

    /// Stage 4 向け：指定ローカル日付の HRV 日次代表値（0以下を除外した中央値）
    func dailyHRVRepresentative(for localDay: Date) -> Double? {
        let valid = (hrvSamplesByDay[localDay] ?? []).map(\.value).filter { $0 > 0 }
        return HealthDataProcessor.median(valid)
    }

    /// Stage 4 向け：指定ローカル日付の安静時心拍数日次代表値（Apple Watch 優先・複数時は中央値、Watch 不在時は最新値）
    func dailyRestingHeartRateRepresentative(for localDay: Date) -> Double? {
        let samples = (restingHeartRateSamplesByDay[localDay] ?? []).filter { $0.value > 0 }
        guard !samples.isEmpty else { return nil }
        let watchSamples = samples.filter(\.isAppleWatchSource)
        if !watchSamples.isEmpty {
            return HealthDataProcessor.median(watchSamples.map(\.value))
        }
        return samples.max(by: { $0.measuredAt < $1.measuredAt })?.value
    }

    static func empty(
        isHealthDataAvailable: Bool,
        fetchedAt: Date = .now,
        calendar: Calendar = .current,
        overallErrorMessage: String? = nil
    ) -> HealthDataSnapshot {
        let windowDays = HealthDataProcessor.localDayWindow(referenceDate: fetchedAt, days: 14, calendar: calendar)
        let baselineDays = HealthDataProcessor.baselineDayWindow(referenceDate: fetchedAt, days: 14, calendar: calendar)
        let summaries = HealthKitMetricKind.allCases.map { kind in
            let status: MetricFetchStatus
            if !isHealthDataAvailable {
                status = .unavailableOnDevice
            } else if let overallErrorMessage {
                status = .failed(message: overallErrorMessage)
            } else {
                status = .noDataFound
            }
            return HealthKitMetricSummary(
                kind: kind,
                status: status,
                availableDaysCount: 0,
                totalWindowDays: 14,
                latestSampleDate: nil,
                earliestAuthorizedDate: nil,
                latestValueDisplayText: nil
            )
        }

        return HealthDataSnapshot(
            isHealthDataAvailable: isHealthDataAvailable,
            fetchedAt: fetchedAt,
            windowDays: windowDays,
            baselineWindowDays: baselineDays,
            hrvSamplesByDay: [:],
            restingHeartRateSamplesByDay: [:],
            sleepSummariesByDay: [:],
            allSleepSessions: [],
            recent72HoursSleepHours: nil,
            recent72HoursSleepIntervals: [],
            activeEnergyByDay: [:],
            earliestAuthorizedDates: [:],
            metricErrors: [:],
            metricSummaries: summaries,
            overallErrorMessage: overallErrorMessage
        )
    }
}

enum HealthKitServiceError: LocalizedError, Equatable {
    case healthDataUnavailable
    case queryFailed(String)

    var errorDescription: String? {
        switch self {
        case .healthDataUnavailable:
            return "この端末では HealthKit を利用できません。"
        case .queryFailed(let message):
            return message
        }
    }
}

protocol HealthDataProviderProtocol: Sendable {
    var isHealthDataAvailable: Bool { get }
    func requestReadAuthorization() async throws
    func fetchHealthData(referenceDate: Date, calendar: Calendar) async throws -> HealthDataSnapshot
    func startObservingChanges(
        onNotification: @escaping @Sendable (
            _ kind: HealthKitMetricKind,
            _ error: Error?,
            _ completion: @escaping @Sendable () -> Void
        ) -> Void
    ) -> HealthKitObservationSnapshot
    func stopObservingChanges()
    func enableBackgroundDelivery(frequency: HealthKitUpdateFrequency) async -> HealthKitObservationSnapshot
    func disableBackgroundDelivery() async -> HealthKitObservationSnapshot
    func currentObservationSnapshot() -> HealthKitObservationSnapshot
}

extension HealthDataProviderProtocol {
    func fetchHealthData(referenceDate: Date = .now, calendar: Calendar = .current) async throws -> HealthDataSnapshot {
        try await fetchHealthData(referenceDate: referenceDate, calendar: calendar)
    }

    func startObservingChanges(
        onNotification: @escaping @Sendable (
            _ kind: HealthKitMetricKind,
            _ error: Error?,
            _ completion: @escaping @Sendable () -> Void
        ) -> Void
    ) -> HealthKitObservationSnapshot {
        HealthKitObservationSnapshot.initial(isHealthDataAvailable: isHealthDataAvailable)
    }

    func stopObservingChanges() {}

    func enableBackgroundDelivery(frequency: HealthKitUpdateFrequency = .hourly) async -> HealthKitObservationSnapshot {
        HealthKitObservationSnapshot.initial(isHealthDataAvailable: isHealthDataAvailable)
    }

    func disableBackgroundDelivery() async -> HealthKitObservationSnapshot {
        HealthKitObservationSnapshot.initial(isHealthDataAvailable: isHealthDataAvailable)
    }

    func currentObservationSnapshot() -> HealthKitObservationSnapshot {
        HealthKitObservationSnapshot.initial(isHealthDataAvailable: isHealthDataAvailable)
    }
}

// MARK: - Stage 6: HealthKit Observer & Background Delivery Models

nonisolated final class OnceCompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?

    nonisolated init(_ handler: @escaping @Sendable () -> Void) {
        self.handler = handler
    }

    nonisolated func completeOnce() {
        lock.lock()
        let callback = handler
        handler = nil
        lock.unlock()
        callback?()
    }

    nonisolated deinit {
        completeOnce()
    }
}

enum HealthKitUpdateFrequency: String, CaseIterable, Hashable, Sendable {
    case immediate
    case hourly
    case daily
    case weekly

    var displayLabel: String {
        switch self {
        case .immediate:
            return "即時"
        case .hourly:
            return "1時間ごと（OS制御）"
        case .daily:
            return "1日ごと（OS制御）"
        case .weekly:
            return "1週間ごと（OS制御）"
        }
    }
}

enum ObserverRegistrationState: String, Hashable, Sendable {
    case notRegistered = "未登録"
    case registered = "登録済み"
    case unavailable = "利用不可"
    case failed = "登録エラー"
}

enum BackgroundDeliveryStatus: Equatable, Hashable, Sendable {
    case notAttempted
    case enabled(frequencyLabel: String)
    case disabled
    case unavailable(reason: String)
    case failed(reason: String)

    var statusText: String {
        switch self {
        case .notAttempted:
            return "未設定（読み取り許可要求前）"
        case .enabled(let frequencyLabel):
            return "登録済み（目安: \(frequencyLabel)）"
        case .disabled:
            return "無効"
        case .unavailable:
            return "利用不可"
        case .failed:
            return "登録失敗"
        }
    }

    var detailReason: String? {
        switch self {
        case .unavailable(let reason), .failed(let reason):
            return reason
        case .notAttempted, .enabled, .disabled:
            return nil
        }
    }
}

struct HealthKitMetricObservationState: Identifiable, Equatable, Hashable, Sendable {
    var id: HealthKitMetricKind { kind }
    let kind: HealthKitMetricKind
    var isObserverRegistered: Bool
    var observerErrorMessage: String?
    var backgroundDeliveryStatus: BackgroundDeliveryStatus
    var lastNotifiedAt: Date?
}

struct HealthKitObservationSnapshot: Equatable, Sendable {
    let observerState: ObserverRegistrationState
    let isBackgroundDeliveryEntitlementAvailable: Bool
    let backgroundDeliveryCapabilityDescription: String
    let metricStates: [HealthKitMetricKind: HealthKitMetricObservationState]
    let lastRegisteredAt: Date?

    var orderedMetricStates: [HealthKitMetricObservationState] {
        HealthKitMetricKind.allCases.compactMap { metricStates[$0] }
    }

    var registeredObserverCount: Int {
        orderedMetricStates.filter(\.isObserverRegistered).count
    }

    var overallBackgroundDeliveryStatusText: String {
        let statuses = orderedMetricStates.map(\.backgroundDeliveryStatus)
        if statuses.isEmpty {
            return "未設定"
        }
        if statuses.allSatisfy({
            if case .enabled = $0 { return true }
            return false
        }) {
            return "登録済み（\(statuses.count)指標）"
        }
        if statuses.contains(where: {
            if case .enabled = $0 { return true }
            return false
        }) {
            return "一部登録済み"
        }
        if statuses.contains(where: {
            if case .failed = $0 { return true }
            return false
        }) {
            return "登録エラーあり（フォアグラウンド自動更新は継続）"
        }
        if statuses.contains(where: {
            if case .unavailable = $0 { return true }
            return false
        }) {
            return "利用不可"
        }
        if statuses.allSatisfy({ $0 == .disabled }) {
            return "無効"
        }
        return "未設定（読み取り許可要求前）"
    }

    static func initial(
        isHealthDataAvailable: Bool,
        isEntitlementAvailable: Bool = true,
        capabilityDescription: String = "Entitlement (com.apple.developer.healthkit.background-delivery) 有効"
    ) -> HealthKitObservationSnapshot {
        var map: [HealthKitMetricKind: HealthKitMetricObservationState] = [:]
        for kind in HealthKitMetricKind.allCases {
            map[kind] = HealthKitMetricObservationState(
                kind: kind,
                isObserverRegistered: false,
                observerErrorMessage: nil,
                backgroundDeliveryStatus: isHealthDataAvailable
                    ? (isEntitlementAvailable ? .notAttempted : .unavailable(reason: capabilityDescription))
                    : .unavailable(reason: "この端末では HealthKit を利用できません。"),
                lastNotifiedAt: nil
            )
        }
        return HealthKitObservationSnapshot(
            observerState: isHealthDataAvailable ? .notRegistered : .unavailable,
            isBackgroundDeliveryEntitlementAvailable: isHealthDataAvailable && isEntitlementAvailable,
            backgroundDeliveryCapabilityDescription: isHealthDataAvailable
                ? capabilityDescription
                : "この端末では HealthKit を利用できません。",
            metricStates: map,
            lastRegisteredAt: nil
        )
    }
}
