import Foundation
import HealthKit
import OSLog

extension HealthKitUpdateFrequency {
    var hkValue: HKUpdateFrequency {
        switch self {
        case .immediate:
            return .immediate
        case .hourly:
            return .hourly
        case .daily:
            return .daily
        case .weekly:
            return .weekly
        }
    }
}

protocol HealthKitStoreClientProtocol: Sendable {
    var isHealthDataAvailable: Bool { get }
    func requestReadAuthorization(for readTypes: Set<HKObjectType>) async throws
    func earliestAuthorizedSampleDates(for readTypes: Set<HKObjectType>) async -> [HealthKitMetricKind: Date]
    func fetchHRVSamples(start: Date, end: Date) async throws -> [HealthMetricSample]
    func fetchRestingHeartRateSamples(start: Date, end: Date) async throws -> [HealthMetricSample]
    func fetchSleepSegments(start: Date, end: Date) async throws -> [RawSleepSegment]
    func fetchDailyActiveEnergy(
        days: [Date],
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [Date: DailyActiveEnergySummary]
    func fetchHourlyActiveEnergy(
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [HourlyActiveEnergyBucket]
    func startObserverQuery(
        for kind: HealthKitMetricKind,
        onUpdate: @escaping @Sendable (_ error: Error?, _ completion: @escaping @Sendable () -> Void) -> Void
    ) -> UUID?
    func stopObserverQuery(token: UUID)
    func enableBackgroundDelivery(for kind: HealthKitMetricKind, frequency: HealthKitUpdateFrequency) async throws
    func disableBackgroundDelivery(for kind: HealthKitMetricKind) async throws
}

extension HealthKitStoreClientProtocol {
    func fetchHourlyActiveEnergy(
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [HourlyActiveEnergyBucket] {
        []
    }

    func startObserverQuery(
        for kind: HealthKitMetricKind,
        onUpdate: @escaping @Sendable (_ error: Error?, _ completion: @escaping @Sendable () -> Void) -> Void
    ) -> UUID? {
        nil
    }

    func stopObserverQuery(token: UUID) {}

    func enableBackgroundDelivery(for kind: HealthKitMetricKind, frequency: HealthKitUpdateFrequency) async throws {}

    func disableBackgroundDelivery(for kind: HealthKitMetricKind) async throws {}
}

final class LiveHealthKitStoreClient: HealthKitStoreClientProtocol, @unchecked Sendable {
    nonisolated private static let logger = Logger(subsystem: "org.example.ConditionMonitor", category: "LiveHealthKitStoreClient")

    private let healthStore: HKHealthStore
    private let observerLock = NSLock()
    private var activeObserverQueries: [UUID: HKObserverQuery] = [:]

    init(healthStore: HKHealthStore = HKHealthStore()) {
        self.healthStore = healthStore
    }

    var isHealthDataAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    static func sampleType(for kind: HealthKitMetricKind) -> HKSampleType {
        switch kind {
        case .hrv:
            return HKQuantityType(.heartRateVariabilitySDNN)
        case .restingHeartRate:
            return HKQuantityType(.restingHeartRate)
        case .sleep:
            return HKCategoryType(.sleepAnalysis)
        case .activeEnergy:
            return HKQuantityType(.activeEnergyBurned)
        }
    }

    func startObserverQuery(
        for kind: HealthKitMetricKind,
        onUpdate: @escaping @Sendable (_ error: Error?, _ completion: @escaping @Sendable () -> Void) -> Void
    ) -> UUID? {
        guard isHealthDataAvailable else { return nil }
        let sampleType = Self.sampleType(for: kind)
        let token = UUID()
        let query = HKObserverQuery(sampleType: sampleType, predicate: nil) { _, completionHandler, error in
            let completionBox = OnceCompletionBox {
                completionHandler()
            }
            onUpdate(error) {
                completionBox.completeOnce()
            }
        }
        observerLock.lock()
        activeObserverQueries[token] = query
        observerLock.unlock()

        healthStore.execute(query)
        return token
    }

    func stopObserverQuery(token: UUID) {
        observerLock.lock()
        let query = activeObserverQueries.removeValue(forKey: token)
        observerLock.unlock()
        if let query {
            healthStore.stop(query)
        }
    }

    func enableBackgroundDelivery(for kind: HealthKitMetricKind, frequency: HealthKitUpdateFrequency) async throws {
        guard isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataUnavailable
        }
        let objectType = Self.sampleType(for: kind)
        try await healthStore.enableBackgroundDelivery(for: objectType, frequency: frequency.hkValue)
    }

    func disableBackgroundDelivery(for kind: HealthKitMetricKind) async throws {
        guard isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataUnavailable
        }
        let objectType = Self.sampleType(for: kind)
        try await healthStore.disableBackgroundDelivery(for: objectType)
    }

    func requestReadAuthorization(for readTypes: Set<HKObjectType>) async throws {
        guard isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataUnavailable
        }
        // 読み取り専用として要求（書き込み権限は一切要求しない）
        try await healthStore.requestAuthorization(toShare: Set<HKSampleType>(), read: readTypes)
    }

    func earliestAuthorizedSampleDates(for readTypes: Set<HKObjectType>) async -> [HealthKitMetricKind: Date] {
        guard isHealthDataAvailable else { return [:] }
        if #available(iOS 27.0, *) {
            do {
                let rawMap = try await healthStore.earliestAuthorizedSampleDate(for: readTypes)
                var result: [HealthKitMetricKind: Date] = [:]
                if let hrvDate = rawMap[HKQuantityType(.heartRateVariabilitySDNN)] {
                    result[.hrv] = hrvDate
                }
                if let rhrDate = rawMap[HKQuantityType(.restingHeartRate)] {
                    result[.restingHeartRate] = rhrDate
                }
                if let sleepDate = rawMap[HKCategoryType(.sleepAnalysis)] {
                    result[.sleep] = sleepDate
                }
                if let energyDate = rawMap[HKQuantityType(.activeEnergyBurned)] {
                    result[.activeEnergy] = energyDate
                }
                Self.logger.info("earliestAuthorizedSampleDate resolved count=\(result.count, privacy: .public)")
                return result
            } catch {
                // 未確定または端末側の理由で取得できない場合は限定日なしとして扱う
                Self.logger.notice("earliestAuthorizedSampleDate fallback empty: \(error.localizedDescription, privacy: .public)")
                return [:]
            }
        } else {
            return [:]
        }
    }

    func fetchHRVSamples(start: Date, end: Date) async throws -> [HealthMetricSample] {
        let type = HKQuantityType(.heartRateVariabilitySDNN)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictEndDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .forward)]
        )
        let samples = try await descriptor.result(for: healthStore)
        return samples.map { sample in
            HealthMetricSample(
                id: sample.uuid,
                kind: .hrv,
                startDate: sample.startDate,
                endDate: sample.endDate,
                measuredAt: sample.endDate,
                value: HealthUnitConverter.hrvMilliseconds(from: sample.quantity),
                unit: HealthKitMetricKind.hrv.unitSymbol,
                isAppleWatchSource: Self.isAppleWatchSource(sample)
            )
        }
    }

    func fetchRestingHeartRateSamples(start: Date, end: Date) async throws -> [HealthMetricSample] {
        let type = HKQuantityType(.restingHeartRate)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictEndDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .forward)]
        )
        let samples = try await descriptor.result(for: healthStore)
        return samples.map { sample in
            HealthMetricSample(
                id: sample.uuid,
                kind: .restingHeartRate,
                startDate: sample.startDate,
                endDate: sample.endDate,
                measuredAt: sample.endDate,
                value: HealthUnitConverter.restingHeartRateBPM(from: sample.quantity),
                unit: HealthKitMetricKind.restingHeartRate.unitSymbol,
                isAppleWatchSource: Self.isAppleWatchSource(sample)
            )
        }
    }

    func fetchSleepSegments(start: Date, end: Date) async throws -> [RawSleepSegment] {
        let type = HKCategoryType(.sleepAnalysis)
        // 日付や取得期間境界をまたぐ睡眠セッションを含めるため strictStartDate は指定しない
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)]
        )
        let samples = try await descriptor.result(for: healthStore)
        return samples.compactMap { sample in
            guard let category = Self.mapSleepCategory(rawValue: sample.value) else {
                return nil
            }
            return RawSleepSegment(
                id: sample.uuid,
                startDate: sample.startDate,
                endDate: sample.endDate,
                category: category,
                isAppleWatchSource: Self.isAppleWatchSource(sample)
            )
        }
    }

    func fetchDailyActiveEnergy(
        days: [Date],
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [Date: DailyActiveEnergySummary] {
        guard let firstDay = days.first else { return [:] }
        let type = HKQuantityType(.activeEnergyBurned)
        let predicate = HKQuery.predicateForSamples(withStart: queryStart, end: queryEnd, options: [])
        let anchorDate = calendar.startOfDay(for: firstDay)
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: predicate),
            options: .cumulativeSum,
            anchorDate: anchorDate,
            intervalComponents: DateComponents(day: 1)
        )
        let collection = try await descriptor.result(for: healthStore)

        var summaries: [Date: DailyActiveEnergySummary] = [:]
        for day in days {
            let normalizedDay = calendar.startOfDay(for: day)
            let stats = collection.statistics(for: normalizedDay)
            let kcal = stats?.sumQuantity().map { HealthUnitConverter.activeEnergyKilocalories(from: $0) }
            summaries[normalizedDay] = DailyActiveEnergySummary(
                localDay: normalizedDay,
                totalKilocalories: kcal
            )
        }
        return summaries
    }

    func fetchHourlyActiveEnergy(
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [HourlyActiveEnergyBucket] {
        guard queryEnd > queryStart else { return [] }
        let type = HKQuantityType(.activeEnergyBurned)
        let predicate = HKQuery.predicateForSamples(withStart: queryStart, end: queryEnd, options: [])
        let startComponents = calendar.dateComponents([.year, .month, .day, .hour], from: queryStart)
        let anchorDate = calendar.date(from: startComponents) ?? calendar.startOfDay(for: queryStart)
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: predicate),
            options: .cumulativeSum,
            anchorDate: anchorDate,
            intervalComponents: DateComponents(hour: 1)
        )
        let collection = try await descriptor.result(for: healthStore)

        var buckets: [HourlyActiveEnergyBucket] = []
        var cursor = anchorDate
        while cursor < queryEnd {
            let next = calendar.date(byAdding: .hour, value: 1, to: cursor) ?? cursor.addingTimeInterval(3600)
            let stats = collection.statistics(for: cursor)
            let kcal = stats?.sumQuantity().map { HealthUnitConverter.activeEnergyKilocalories(from: $0) }
            buckets.append(HourlyActiveEnergyBucket(startDate: cursor, endDate: next, kilocalories: kcal))
            cursor = next
        }
        return buckets
    }

    private static func isAppleWatchSource(_ sample: HKSample) -> Bool {
        if let model = sample.device?.model, model.localizedCaseInsensitiveContains("Watch") {
            return true
        }
        let bundleId = sample.sourceRevision.source.bundleIdentifier
        return bundleId.hasPrefix("com.apple.health.")
    }

    private static func mapSleepCategory(rawValue: Int) -> SleepStageCategory? {
        guard let value = HKCategoryValueSleepAnalysis(rawValue: rawValue) else {
            return nil
        }
        switch value {
        case .inBed:
            return .inBed
        case .awake:
            return .awake
        case .asleepCore:
            return .asleepCore
        case .asleepDeep:
            return .asleepDeep
        case .asleepREM:
            return .asleepREM
        case .asleepUnspecified:
            return .asleepUnspecified
        default:
            if HKCategoryValueSleepAnalysis.allAsleepValues.contains(value) {
                return .asleepLegacy
            }
            return nil
        }
    }
}

final class HealthKitService: HealthDataProviderProtocol, @unchecked Sendable {
    nonisolated private static let logger = Logger(subsystem: "org.example.ConditionMonitor", category: "HealthKitService")

    static var readTypes: Set<HKObjectType> {
        [
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.restingHeartRate),
            HKCategoryType(.sleepAnalysis),
            HKQuantityType(.activeEnergyBurned)
        ]
    }

    #if targetEnvironment(simulator)
    private static let defaultBackgroundDeliveryCapabilityDescription =
        "Entitlement 設定済み（com.apple.developer.healthkit.background-delivery）。※ Simulator では Background Delivery の実配信は確認できません（実機 iPhone で動作）。"
    #else
    private static let defaultBackgroundDeliveryCapabilityDescription =
        "Entitlement 有効（com.apple.developer.healthkit.background-delivery／配信タイミングは OS により制御）"
    #endif

    private let client: any HealthKitStoreClientProtocol
    private let stateLock = NSLock()
    private let isBackgroundDeliveryEntitlementAvailable: Bool
    private let backgroundDeliveryCapabilityDescription: String
    private var activeObserverTokens: [HealthKitMetricKind: UUID] = [:]
    private var metricObservationStates: [HealthKitMetricKind: HealthKitMetricObservationState]
    private var observerState: ObserverRegistrationState
    private var lastObserverRegisteredAt: Date?

    init(
        client: any HealthKitStoreClientProtocol = LiveHealthKitStoreClient(),
        isBackgroundDeliveryEntitlementAvailable: Bool = true,
        backgroundDeliveryCapabilityDescription: String? = nil
    ) {
        self.client = client
        self.isBackgroundDeliveryEntitlementAvailable = isBackgroundDeliveryEntitlementAvailable
        let capabilityText = backgroundDeliveryCapabilityDescription ?? Self.defaultBackgroundDeliveryCapabilityDescription
        self.backgroundDeliveryCapabilityDescription = capabilityText
        let initial = HealthKitObservationSnapshot.initial(
            isHealthDataAvailable: client.isHealthDataAvailable,
            isEntitlementAvailable: isBackgroundDeliveryEntitlementAvailable,
            capabilityDescription: capabilityText
        )
        self.metricObservationStates = initial.metricStates
        self.observerState = initial.observerState
        self.lastObserverRegisteredAt = nil
    }

    var isHealthDataAvailable: Bool {
        client.isHealthDataAvailable
    }

    func currentObservationSnapshot() -> HealthKitObservationSnapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        return HealthKitObservationSnapshot(
            observerState: observerState,
            isBackgroundDeliveryEntitlementAvailable: isHealthDataAvailable && isBackgroundDeliveryEntitlementAvailable,
            backgroundDeliveryCapabilityDescription: isHealthDataAvailable
                ? backgroundDeliveryCapabilityDescription
                : "この端末では HealthKit を利用できません。",
            metricStates: metricObservationStates,
            lastRegisteredAt: lastObserverRegisteredAt
        )
    }

    func startObservingChanges(
        onNotification: @escaping @Sendable (
            _ kind: HealthKitMetricKind,
            _ error: Error?,
            _ completion: @escaping @Sendable () -> Void
        ) -> Void
    ) -> HealthKitObservationSnapshot {
        guard isHealthDataAvailable else {
            stateLock.lock()
            observerState = .unavailable
            for kind in HealthKitMetricKind.allCases {
                metricObservationStates[kind]?.isObserverRegistered = false
                metricObservationStates[kind]?.backgroundDeliveryStatus = .unavailable(
                    reason: "この端末では HealthKit を利用できません。"
                )
            }
            stateLock.unlock()
            return currentObservationSnapshot()
        }

        // 登録すべき指標（未登録のみ）を抽出し、重複登録を防止する
        stateLock.lock()
        let pendingKinds = HealthKitMetricKind.allCases.filter { activeObserverTokens[$0] == nil }
        stateLock.unlock()

        var didRegisterAnyNewQuery = false
        var hadRegistrationFailure = false

        for kind in pendingKinds {
            let token = client.startObserverQuery(for: kind) { [weak self] error, completion in
                let completionBox = OnceCompletionBox(completion)
                self?.recordNotificationTimestamp(for: kind, error: error)
                onNotification(kind, error) {
                    completionBox.completeOnce()
                }
            }

            stateLock.lock()
            if let token {
                activeObserverTokens[kind] = token
                metricObservationStates[kind]?.isObserverRegistered = true
                metricObservationStates[kind]?.observerErrorMessage = nil
                didRegisterAnyNewQuery = true
            } else {
                metricObservationStates[kind]?.isObserverRegistered = false
                metricObservationStates[kind]?.observerErrorMessage = "Observer Query の登録を開始できませんでした。"
                hadRegistrationFailure = true
            }
            stateLock.unlock()
        }

        stateLock.lock()
        let registeredCount = activeObserverTokens.count
        if registeredCount == HealthKitMetricKind.allCases.count {
            observerState = .registered
        } else if registeredCount > 0 {
            observerState = hadRegistrationFailure ? .failed : .registered
        } else {
            observerState = .failed
        }
        if didRegisterAnyNewQuery {
            lastObserverRegisteredAt = .now
        }
        stateLock.unlock()

        Self.logger.info("startObservingChanges registered=\(registeredCount, privacy: .public)/\(HealthKitMetricKind.allCases.count, privacy: .public)")
        return currentObservationSnapshot()
    }

    func stopObservingChanges() {
        stateLock.lock()
        let tokens = Array(activeObserverTokens.values)
        activeObserverTokens.removeAll()
        observerState = isHealthDataAvailable ? .notRegistered : .unavailable
        for kind in HealthKitMetricKind.allCases {
            metricObservationStates[kind]?.isObserverRegistered = false
        }
        stateLock.unlock()

        for token in tokens {
            client.stopObserverQuery(token: token)
        }
    }

    func enableBackgroundDelivery(
        frequency: HealthKitUpdateFrequency = .hourly
    ) async -> HealthKitObservationSnapshot {
        guard isHealthDataAvailable else {
            stateLock.withLock {
                for kind in HealthKitMetricKind.allCases {
                    metricObservationStates[kind]?.backgroundDeliveryStatus = .unavailable(
                        reason: "この端末では HealthKit を利用できません。"
                    )
                }
            }
            return currentObservationSnapshot()
        }

        guard isBackgroundDeliveryEntitlementAvailable else {
            stateLock.withLock {
                for kind in HealthKitMetricKind.allCases {
                    metricObservationStates[kind]?.backgroundDeliveryStatus = .unavailable(
                        reason: backgroundDeliveryCapabilityDescription
                    )
                }
            }
            return currentObservationSnapshot()
        }

        for kind in HealthKitMetricKind.allCases {
            do {
                try await client.enableBackgroundDelivery(for: kind, frequency: frequency)
                Self.logger.info("enableBackgroundDelivery succeeded kind=\(kind.rawValue, privacy: .public) freq=\(frequency.rawValue, privacy: .public)")
                stateLock.withLock {
                    metricObservationStates[kind]?.backgroundDeliveryStatus = .enabled(
                        frequencyLabel: frequency.displayLabel
                    )
                }
            } catch {
                Self.logger.error("enableBackgroundDelivery failed kind=\(kind.rawValue, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                stateLock.withLock {
                    metricObservationStates[kind]?.backgroundDeliveryStatus = .failed(
                        reason: error.localizedDescription
                    )
                }
            }
        }

        return currentObservationSnapshot()
    }

    func disableBackgroundDelivery() async -> HealthKitObservationSnapshot {
        guard isHealthDataAvailable else {
            return currentObservationSnapshot()
        }

        for kind in HealthKitMetricKind.allCases {
            do {
                try await client.disableBackgroundDelivery(for: kind)
                stateLock.withLock {
                    metricObservationStates[kind]?.backgroundDeliveryStatus = .disabled
                }
            } catch {
                stateLock.withLock {
                    metricObservationStates[kind]?.backgroundDeliveryStatus = .failed(
                        reason: error.localizedDescription
                    )
                }
            }
        }

        return currentObservationSnapshot()
    }

    private func recordNotificationTimestamp(for kind: HealthKitMetricKind, error: Error?) {
        stateLock.lock()
        metricObservationStates[kind]?.lastNotifiedAt = .now
        if let error {
            metricObservationStates[kind]?.observerErrorMessage = error.localizedDescription
        } else {
            metricObservationStates[kind]?.observerErrorMessage = nil
        }
        stateLock.unlock()
    }

    func requestReadAuthorization() async throws {
        guard isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataUnavailable
        }
        try await client.requestReadAuthorization(for: Self.readTypes)
    }

    func fetchHealthData(
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) async throws -> HealthDataSnapshot {
        guard isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataUnavailable
        }

        let earliestDates = await client.earliestAuthorizedSampleDates(for: Self.readTypes)
        let todayStart = calendar.startOfDay(for: referenceDate)
        // ローリング14日基準 [T-15d, T-24h] ＋ 当日評価・サイクル境界推定を十分カバーする取得開始日
        let baseStart = calendar.date(byAdding: .day, value: -16, to: todayStart) ?? todayStart
        let allDays = HealthDataProcessor.localDayWindow(referenceDate: referenceDate, days: 17, calendar: calendar)

        var metricErrors: [HealthKitMetricKind: String] = [:]

        let hrvStart = clampedStart(desired: baseStart, earliest: earliestDates[.hrv], end: referenceDate)
        let hrvSamples: [HealthMetricSample]
        do {
            hrvSamples = try await client.fetchHRVSamples(start: hrvStart, end: referenceDate)
        } catch {
            hrvSamples = []
            metricErrors[.hrv] = error.localizedDescription
        }

        let rhrStart = clampedStart(desired: baseStart, earliest: earliestDates[.restingHeartRate], end: referenceDate)
        let rhrSamples: [HealthMetricSample]
        do {
            rhrSamples = try await client.fetchRestingHeartRateSamples(start: rhrStart, end: referenceDate)
        } catch {
            rhrSamples = []
            metricErrors[.restingHeartRate] = error.localizedDescription
        }

        // 睡眠は境界をまたぐセッションを欠かさないよう -36時間のマージンを取る（scoring_design.md §2.1）
        let desiredSleepStart = baseStart.addingTimeInterval(-36 * 3600)
        let sleepStart = clampedStart(desired: desiredSleepStart, earliest: earliestDates[.sleep], end: referenceDate)
        let sleepSegments: [RawSleepSegment]
        do {
            sleepSegments = try await client.fetchSleepSegments(start: sleepStart, end: referenceDate)
        } catch {
            sleepSegments = []
            metricErrors[.sleep] = error.localizedDescription
        }

        let energyStart = clampedStart(desired: baseStart, earliest: earliestDates[.activeEnergy], end: referenceDate)
        let activeEnergyByDay: [Date: DailyActiveEnergySummary]
        let hourlyActiveEnergyBuckets: [HourlyActiveEnergyBucket]
        do {
            activeEnergyByDay = try await client.fetchDailyActiveEnergy(
                days: allDays,
                queryStart: energyStart,
                queryEnd: referenceDate,
                calendar: calendar
            )
            hourlyActiveEnergyBuckets = (try? await client.fetchHourlyActiveEnergy(
                queryStart: energyStart,
                queryEnd: referenceDate,
                calendar: calendar
            )) ?? []
        } catch {
            activeEnergyByDay = [:]
            hourlyActiveEnergyBuckets = []
            metricErrors[.activeEnergy] = error.localizedDescription
        }

        let overallError: String?
        if metricErrors.count == HealthKitMetricKind.allCases.count {
            overallError = "HealthKit データの取得中にエラーが発生しました。"
        } else {
            overallError = nil
        }

        let snapshot = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: referenceDate,
            calendar: calendar,
            hrvSamples: hrvSamples,
            restingHeartRateSamples: rhrSamples,
            sleepSegments: sleepSegments,
            activeEnergyByDay: activeEnergyByDay,
            hourlyActiveEnergyBuckets: hourlyActiveEnergyBuckets,
            earliestAuthorizedDates: earliestDates,
            metricErrors: metricErrors,
            overallErrorMessage: overallError
        )
        Self.logger.info(
            "fetchHealthData done hrvDays=\(snapshot.hrvAvailableDaysCount, privacy: .public) rhrDays=\(snapshot.restingHeartRateAvailableDaysCount, privacy: .public) sleepDays=\(snapshot.sleepAvailableDaysCount, privacy: .public) energyDays=\(snapshot.activeEnergyAvailableDaysCount, privacy: .public) metricErrors=\(metricErrors.count, privacy: .public)"
        )
        return snapshot
    }

    private func clampedStart(desired: Date, earliest: Date?, end: Date) -> Date {
        guard let earliest else { return desired }
        return min(end, max(desired, earliest))
    }
}
