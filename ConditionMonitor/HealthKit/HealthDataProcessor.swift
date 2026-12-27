import Foundation
import HealthKit

enum HealthUnitConverter {
    static let millisecondsUnit = HKUnit.secondUnit(with: .milli)
    static let bpmUnit = HKUnit.count().unitDivided(by: .minute())
    static let kilocalorieUnit = HKUnit.kilocalorie()

    static func hrvMilliseconds(from quantity: HKQuantity) -> Double {
        quantity.doubleValue(for: millisecondsUnit)
    }

    static func restingHeartRateBPM(from quantity: HKQuantity) -> Double {
        quantity.doubleValue(for: bpmUnit)
    }

    static func activeEnergyKilocalories(from quantity: HKQuantity) -> Double {
        quantity.doubleValue(for: kilocalorieUnit)
    }
}

enum HealthDataProcessor {
    /// 90分以内の中断は同一睡眠セッションとして統合する（scoring_design.md §2.4）
    static let sessionMergeMaxGapSeconds: TimeInterval = 90 * 60
    /// 昼寝・仮眠を主睡眠と誤判定しないための最小主睡眠長（2.0時間）
    static let minimumMainSleepDurationSeconds: TimeInterval = 2.0 * 3600
    /// ローリング主睡眠検索時の最大遡及上限（早起き時＋境界またぎ保護）
    static let maxMainSleepLookbackHours: Double = 30.0

    static func localDayWindow(
        referenceDate: Date,
        days: Int = 14,
        calendar: Calendar = .current
    ) -> [Date] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: referenceDate)
        return (0..<days).compactMap { index in
            let offset = -(days - 1 - index)
            return calendar.date(byAdding: .day, value: offset, to: today)
        }
    }

    static func baselineDayWindow(
        referenceDate: Date,
        days: Int = 14,
        calendar: Calendar = .current
    ) -> [Date] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: referenceDate)
        return (0..<days).compactMap { index in
            let offset = -(days - index)
            return calendar.date(byAdding: .day, value: offset, to: today)
        }
    }

    static func groupMetricSamplesByDay(
        _ samples: [HealthMetricSample],
        calendar: Calendar = .current
    ) -> [Date: [HealthMetricSample]] {
        var grouped: [Date: [HealthMetricSample]] = [:]
        for sample in samples {
            let day = calendar.startOfDay(for: sample.measuredAt)
            grouped[day, default: []].append(sample)
        }
        for (day, daySamples) in grouped {
            grouped[day] = daySamples.sorted { $0.measuredAt < $1.measuredAt }
        }
        return grouped
    }

    /// テストおよびサンプル集計用：アクティブエネルギーの日別合計（データ不在日は nil、測定値 0.0 は 0.0 として区別）
    static func aggregateActiveEnergySamples(
        _ samples: [(measuredAt: Date, kilocalories: Double)],
        days: [Date],
        calendar: Calendar = .current
    ) -> [Date: DailyActiveEnergySummary] {
        var sums: [Date: Double] = [:]
        var hasSample: Set<Date> = []
        for sample in samples {
            let day = calendar.startOfDay(for: sample.measuredAt)
            hasSample.insert(day)
            sums[day, default: 0] += sample.kilocalories
        }

        var result: [Date: DailyActiveEnergySummary] = [:]
        for day in days {
            let normalizedDay = calendar.startOfDay(for: day)
            if hasSample.contains(normalizedDay) {
                result[normalizedDay] = DailyActiveEnergySummary(
                    localDay: normalizedDay,
                    totalKilocalories: sums[normalizedDay] ?? 0
                )
            } else {
                result[normalizedDay] = DailyActiveEnergySummary(
                    localDay: normalizedDay,
                    totalKilocalories: nil
                )
            }
        }
        return result
    }

    /// 1時間バケットへアクティブエネルギーを集計（サンプル不在時間帯は nil、実測 0.0 kcal は 0.0）
    static func aggregateHourlyActiveEnergy(
        _ samples: [(measuredAt: Date, kilocalories: Double)],
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar = .current
    ) -> [HourlyActiveEnergyBucket] {
        guard queryEnd > queryStart else { return [] }
        let startComponents = calendar.dateComponents([.year, .month, .day, .hour], from: queryStart)
        let alignedStart = calendar.date(from: startComponents) ?? calendar.startOfDay(for: queryStart)

        var sumsByBucketStart: [Date: Double] = [:]
        var hasSampleBuckets: Set<Date> = []
        for sample in samples {
            guard sample.measuredAt >= alignedStart && sample.measuredAt <= queryEnd else { continue }
            let comps = calendar.dateComponents([.year, .month, .day, .hour], from: sample.measuredAt)
            let bucketStart = calendar.date(from: comps) ?? sample.measuredAt
            hasSampleBuckets.insert(bucketStart)
            sumsByBucketStart[bucketStart, default: 0] += sample.kilocalories
        }

        var buckets: [HourlyActiveEnergyBucket] = []
        var cursor = alignedStart
        while cursor < queryEnd {
            let next = calendar.date(byAdding: .hour, value: 1, to: cursor) ?? cursor.addingTimeInterval(3600)
            let kcal: Double? = hasSampleBuckets.contains(cursor) ? (sumsByBucketStart[cursor] ?? 0.0) : nil
            buckets.append(HourlyActiveEnergyBucket(startDate: cursor, endDate: next, kilocalories: kcal))
            cursor = next
        }
        return buckets
    }

    /// 指定の24時間等のローリング区間 [intervalStart, intervalEnd] における累積アクティブエネルギー（未計測なら nil）
    static func rollingActiveEnergySum(
        buckets: [HourlyActiveEnergyBucket],
        from intervalStart: Date,
        to intervalEnd: Date
    ) -> Double? {
        guard intervalEnd > intervalStart, !buckets.isEmpty else { return nil }
        var total = 0.0
        var hasAnyMeasuredBucket = false
        for bucket in buckets {
            let overlapStart = max(bucket.startDate, intervalStart)
            let overlapEnd = min(bucket.endDate, intervalEnd)
            let overlapSeconds = overlapEnd.timeIntervalSince(overlapStart)
            guard overlapSeconds > 0, bucket.durationSeconds > 0 else { continue }
            guard let kcal = bucket.kilocalories else { continue }
            hasAnyMeasuredBucket = true
            let fraction = overlapSeconds / bucket.durationSeconds
            total += kcal * fraction
        }
        return hasAnyMeasuredBucket ? total : nil
    }

    /// 測定時刻が睡眠セッション内かどうかで測定条件を分類する（半開区間 [start, end)）
    static func measurementContext(
        for measuredAt: Date,
        in sessions: [SleepSession]
    ) -> MeasurementContext {
        let isDuringSleep = sessions.contains { session in
            session.startDate <= measuredAt && measuredAt < session.endDate
        }
        return isDuringSleep ? .duringSleep : .awake
    }

    /// 評価時刻・睡眠サイクル境界に基づき直近の完了した主睡眠を取得する（昼寝や 24〜30h 超の古い睡眠を除外）
    static func latestCompletedMainSleep(
        in snapshot: HealthDataSnapshot,
        upTo evaluationDate: Date,
        maxAgeHours: Double = 24.0,
        cycleBoundary: SleepCycleBoundaryResult? = nil
    ) -> SleepSession? {
        let candidates = snapshot.allSleepSessions.filter {
            $0.isMainSleep && $0.endDate <= evaluationDate
        }
        let sourceSessions: [SleepSession]
        if !candidates.isEmpty {
            sourceSessions = candidates
        } else {
            sourceSessions = snapshot.sleepSummariesByDay.values
                .compactMap(\.mainSleep)
                .filter { $0.endDate <= evaluationDate }
        }

        let rollingCutoff = evaluationDate.addingTimeInterval(-maxAgeHours * 3600.0)
        let lowerBound: Date
        if let cycleBoundary {
            let bucketStart = cycleBoundary.cycleStartDate.addingTimeInterval(
                -SleepCycleBoundaryCalculator.cycleBucketLeadMinutes * 60.0
            )
            let absoluteFloor = evaluationDate.addingTimeInterval(-maxMainSleepLookbackHours * 3600.0)
            lowerBound = max(absoluteFloor, min(rollingCutoff, bucketStart))
        } else {
            lowerBound = rollingCutoff
        }

        return sourceSessions
            .filter { $0.endDate >= lowerBound }
            .max(by: { $0.endDate < $1.endDate })
    }

    struct SleepProcessingResult: Hashable, Sendable {
        let sessions: [SleepSession]
        let summariesByDay: [Date: DailySleepSummary]
        let mergedAsleepIntervals: [SleepTimeInterval]
        let recent72HoursSleepHours: Double?
        let recent72HoursSleepIntervals: [SleepTimeInterval]
    }

    static func processSleepSegments(
        _ segments: [RawSleepSegment],
        referenceDate: Date,
        calendar: Calendar = .current,
        earliestAuthorizedDate: Date? = nil,
        cycleBoundaryMinutes: Double? = nil
    ) -> SleepProcessingResult {
        let validSegments = segments.filter { $0.endDate > $0.startDate }

        // inBed は実睡眠時間に含めない（scoring_design.md §2.2）
        let rawAsleepIntervals = validSegments
            .filter { $0.category.isAsleep }
            .map { SleepTimeInterval(startDate: $0.startDate, endDate: $0.endDate) }

        let rawAwakeIntervals = validSegments
            .filter { $0.category == .awake }
            .map { SleepTimeInterval(startDate: $0.startDate, endDate: $0.endDate) }

        // 重複区間を Interval Union で解消し二重計上を防止（scoring_design.md §2.3）
        let mergedAsleep = mergeIntervals(rawAsleepIntervals)
        let mergedAwake = mergeIntervals(rawAwakeIntervals)
        let pureAwake = subtractIntervals(mergedAsleep, from: mergedAwake)

        // 90分以内の中断は同一セッションへ結合（固定の夜間時間帯は使用しない）
        var groupedAsleepBlocks: [[SleepTimeInterval]] = []
        for interval in mergedAsleep {
            if var lastGroup = groupedAsleepBlocks.last,
               let previousEnd = lastGroup.last?.endDate,
               interval.startDate.timeIntervalSince(previousEnd) <= sessionMergeMaxGapSeconds {
                lastGroup.append(interval)
                groupedAsleepBlocks[groupedAsleepBlocks.count - 1] = lastGroup
            } else {
                groupedAsleepBlocks.append([interval])
            }
        }

        // 各セッションを構築（終了日の現地日付および暫定サイクル日付に帰属）
        var sessions: [SleepSession] = groupedAsleepBlocks.compactMap { block in
            guard let first = block.first, let last = block.last else { return nil }
            let sessionStart = first.startDate
            let sessionEnd = last.endDate
            let assignedDay = calendar.startOfDay(for: sessionEnd)

            let sleepSeconds = block.reduce(0) { $0 + $1.durationSeconds }
            let sessionAwakeIntervals = pureAwake.compactMap { $0.clipped(to: sessionStart, end: sessionEnd) }
            let awakeSeconds = sessionAwakeIntervals.reduce(0) { $0 + $1.durationSeconds }
            let totalSpan = max(0, sessionEnd.timeIntervalSince(sessionStart))
            let unrecordedGap = max(0, totalSpan - sleepSeconds - awakeSeconds)

            let hasAwakeCapableSource = validSegments.contains { segment in
                segment.endDate > sessionStart && segment.startDate < sessionEnd && segment.category.isDetailedStage
            }

            return SleepSession(
                id: UUID(),
                startDate: sessionStart,
                endDate: sessionEnd,
                assignedLocalDay: assignedDay,
                assignedSleepCycleDay: assignedDay,
                asleepIntervals: block,
                awakeIntervals: sessionAwakeIntervals,
                sleepDurationSeconds: sleepSeconds,
                awakeDurationSeconds: awakeSeconds,
                unrecordedGapSeconds: unrecordedGap,
                hasAwakeMeasurement: hasAwakeCapableSource,
                isMainSleep: false
            )
        }

        // 2時間以上の主睡眠候補から暫定の睡眠サイクル境界を求め、0時跨ぎ仮眠による主睡眠誤分類を防ぐ
        let resolvedBoundaryMinutes: Double
        if let cycleBoundaryMinutes {
            resolvedBoundaryMinutes = cycleBoundaryMinutes
        } else {
            let provisionalCandidates = sessions.map { session -> SleepSession in
                var copy = session
                copy.isMainSleep = session.sleepDurationSeconds >= minimumMainSleepDurationSeconds
                return copy
            }
            resolvedBoundaryMinutes = SleepCycleBoundaryCalculator.calculate(
                from: provisionalCandidates,
                evaluationDate: referenceDate,
                calendar: calendar
            ).boundaryMinutesFromMidnight
        }

        for index in sessions.indices {
            let cycleDay = SleepCycleBoundaryCalculator.cycleBucketDay(
                for: sessions[index].endDate,
                boundaryMinutes: resolvedBoundaryMinutes,
                calendar: calendar
            )
            sessions[index] = SleepSession(
                id: sessions[index].id,
                startDate: sessions[index].startDate,
                endDate: sessions[index].endDate,
                assignedLocalDay: sessions[index].assignedLocalDay,
                assignedSleepCycleDay: cycleDay,
                asleepIntervals: sessions[index].asleepIntervals,
                awakeIntervals: sessions[index].awakeIntervals,
                sleepDurationSeconds: sessions[index].sleepDurationSeconds,
                awakeDurationSeconds: sessions[index].awakeDurationSeconds,
                unrecordedGapSeconds: sessions[index].unrecordedGapSeconds,
                hasAwakeMeasurement: sessions[index].hasAwakeMeasurement,
                isMainSleep: false
            )
        }

        // 睡眠サイクル日ごとに最長かつ最小主睡眠長(2.0時間以上)を満たすセッションを主睡眠、それ以外を昼寝として分類
        let sessionsByCycleIndices = Dictionary(grouping: sessions.indices) { sessions[$0].assignedSleepCycleDay }
        for indices in sessionsByCycleIndices.values {
            let eligibleIndices = indices.filter {
                sessions[$0].sleepDurationSeconds >= minimumMainSleepDurationSeconds
            }
            guard let mainIndex = eligibleIndices.max(by: { lhs, rhs in
                let left = sessions[lhs]
                let right = sessions[rhs]
                if left.sleepDurationSeconds != right.sleepDurationSeconds {
                    return left.sleepDurationSeconds < right.sleepDurationSeconds
                }
                return left.endDate < right.endDate
            }) else {
                continue
            }
            sessions[mainIndex].isMainSleep = true
        }

        sessions.sort { $0.endDate < $1.endDate }

        var summariesByDay: [Date: DailySleepSummary] = [:]
        let groupedSessions = Dictionary(grouping: sessions, by: \.assignedLocalDay)
        for (day, daySessions) in groupedSessions {
            let sortedDaySessions = daySessions.sorted { $0.startDate < $1.startDate }
            let mainSleep = sortedDaySessions.first(where: \.isMainSleep)
            let naps = sortedDaySessions.filter { !$0.isMainSleep }
            summariesByDay[day] = DailySleepSummary(
                localDay: day,
                mainSleep: mainSleep,
                naps: naps,
                allSessions: sortedDaySessions
            )
        }

        // 直近72時間合計（昼寝含む、サンプルなし時は nil）
        let seventyTwoResult = calculateRecent72HoursSleep(
            mergedAsleepIntervals: mergedAsleep,
            referenceDate: referenceDate,
            earliestAuthorizedDate: earliestAuthorizedDate
        )

        return SleepProcessingResult(
            sessions: sessions,
            summariesByDay: summariesByDay,
            mergedAsleepIntervals: mergedAsleep,
            recent72HoursSleepHours: seventyTwoResult.totalHours,
            recent72HoursSleepIntervals: seventyTwoResult.clippedIntervals
        )
    }

    static func calculateRecent72HoursSleep(
        mergedAsleepIntervals: [SleepTimeInterval],
        referenceDate: Date,
        earliestAuthorizedDate: Date? = nil
    ) -> (totalHours: Double?, clippedIntervals: [SleepTimeInterval]) {
        let windowStart = referenceDate.addingTimeInterval(-72 * 3600)
        if let earliestAuthorizedDate, earliestAuthorizedDate > windowStart {
            // 期間限定許可により72時間全体を取得できない場合は 0 と断定せず nil
            return (nil, [])
        }

        let clipped = mergedAsleepIntervals.compactMap { $0.clipped(to: windowStart, end: referenceDate) }
        guard !clipped.isEmpty else {
            // 睡眠サンプルが1件もない場合は 0 時間と判定しない
            return (nil, [])
        }

        let totalSeconds = clipped.reduce(0) { $0 + $1.durationSeconds }
        return (totalSeconds / 3600.0, clipped)
    }

    static func mergeIntervals(_ intervals: [SleepTimeInterval]) -> [SleepTimeInterval] {
        let valid = intervals.filter { $0.endDate > $0.startDate }
        guard !valid.isEmpty else { return [] }

        let sorted = valid.sorted {
            if $0.startDate != $1.startDate {
                return $0.startDate < $1.startDate
            }
            return $0.endDate < $1.endDate
        }

        var merged: [SleepTimeInterval] = []
        var current = sorted[0]

        for next in sorted.dropFirst() {
            if next.startDate <= current.endDate {
                current = SleepTimeInterval(
                    startDate: current.startDate,
                    endDate: max(current.endDate, next.endDate)
                )
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    static func subtractIntervals(
        _ subtracted: [SleepTimeInterval],
        from source: [SleepTimeInterval]
    ) -> [SleepTimeInterval] {
        guard !source.isEmpty else { return [] }
        guard !subtracted.isEmpty else { return source }

        var remaining: [SleepTimeInterval] = []
        for interval in source {
            var currentPieces = [interval]
            for blocker in subtracted {
                var nextPieces: [SleepTimeInterval] = []
                for piece in currentPieces {
                    if blocker.endDate <= piece.startDate || blocker.startDate >= piece.endDate {
                        nextPieces.append(piece)
                    } else {
                        if blocker.startDate > piece.startDate {
                            nextPieces.append(
                                SleepTimeInterval(startDate: piece.startDate, endDate: blocker.startDate)
                            )
                        }
                        if blocker.endDate < piece.endDate {
                            nextPieces.append(
                                SleepTimeInterval(startDate: blocker.endDate, endDate: piece.endDate)
                            )
                        }
                    }
                }
                currentPieces = nextPieces
            }
            remaining.append(contentsOf: currentPieces)
        }
        return remaining.filter { $0.endDate > $0.startDate }
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let count = sorted.count
        if count % 2 == 1 {
            return sorted[count / 2]
        }
        return (sorted[count / 2 - 1] + sorted[count / 2]) / 2.0
    }

    static func buildSnapshot(
        isHealthDataAvailable: Bool,
        fetchedAt: Date,
        calendar: Calendar,
        hrvSamples: [HealthMetricSample],
        restingHeartRateSamples: [HealthMetricSample],
        sleepSegments: [RawSleepSegment],
        activeEnergyByDay: [Date: DailyActiveEnergySummary],
        hourlyActiveEnergyBuckets: [HourlyActiveEnergyBucket] = [],
        earliestAuthorizedDates: [HealthKitMetricKind: Date],
        metricErrors: [HealthKitMetricKind: String],
        overallErrorMessage: String? = nil,
        cycleBoundaryMinutes: Double? = nil
    ) -> HealthDataSnapshot {
        let windowDays = localDayWindow(referenceDate: fetchedAt, days: 14, calendar: calendar)
        let baselineDays = baselineDayWindow(referenceDate: fetchedAt, days: 14, calendar: calendar)

        let hrvByDay = groupMetricSamplesByDay(hrvSamples, calendar: calendar)
        let rhrByDay = groupMetricSamplesByDay(restingHeartRateSamples, calendar: calendar)
        let sleepResult = processSleepSegments(
            sleepSegments,
            referenceDate: fetchedAt,
            calendar: calendar,
            earliestAuthorizedDate: earliestAuthorizedDates[.sleep],
            cycleBoundaryMinutes: cycleBoundaryMinutes
        )

        let resolvedActiveEnergyByDay: [Date: DailyActiveEnergySummary]
        if activeEnergyByDay.isEmpty && !hourlyActiveEnergyBuckets.isEmpty {
            var derived: [Date: DailyActiveEnergySummary] = [:]
            for day in windowDays {
                let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(24 * 3600)
                let total = rollingActiveEnergySum(buckets: hourlyActiveEnergyBuckets, from: day, to: nextDay)
                derived[day] = DailyActiveEnergySummary(localDay: day, totalKilocalories: total)
            }
            resolvedActiveEnergyByDay = derived
        } else {
            resolvedActiveEnergyByDay = activeEnergyByDay
        }

        let hrvDaysCount = windowDays.filter { !(hrvByDay[$0] ?? []).isEmpty }.count
        let rhrDaysCount = windowDays.filter { !(rhrByDay[$0] ?? []).isEmpty }.count
        let sleepDaysCount = windowDays.filter { sleepResult.summariesByDay[$0]?.mainSleep != nil }.count
        let energyDaysCount = windowDays.filter { resolvedActiveEnergyByDay[$0]?.totalKilocalories != nil }.count

        let latestHRV = hrvSamples.max(by: { $0.measuredAt < $1.measuredAt })
        let latestRHR = restingHeartRateSamples.max(by: { $0.measuredAt < $1.measuredAt })
        let latestSleep = sleepResult.sessions.max(by: { $0.endDate < $1.endDate })
        let latestEnergyEntry = resolvedActiveEnergyByDay.values
            .filter { $0.totalKilocalories != nil }
            .max(by: { $0.localDay < $1.localDay })
        let latestHourlyEnergy = hourlyActiveEnergyBuckets
            .filter { $0.kilocalories != nil }
            .max(by: { $0.endDate < $1.endDate })
        let resolvedLatestEnergyDate = [latestEnergyEntry?.localDay, latestHourlyEnergy?.endDate]
            .compactMap { $0 }
            .max()
        let rollingCurrentEnergy = rollingActiveEnergySum(
            buckets: hourlyActiveEnergyBuckets,
            from: fetchedAt.addingTimeInterval(-24 * 3600),
            to: fetchedAt
        ) ?? latestEnergyEntry?.totalKilocalories

        let summaries: [HealthKitMetricSummary] = [
            makeSummary(
                kind: .hrv,
                isAvailableOnDevice: isHealthDataAvailable,
                errorMessage: metricErrors[.hrv],
                daysCount: hrvDaysCount,
                sampleCount: hrvSamples.count,
                latestSampleDate: latestHRV?.measuredAt,
                earliestAuthorizedDate: earliestAuthorizedDates[.hrv],
                latestValueDisplayText: latestHRV.map { String(format: "%.1f ms", $0.value) }
            ),
            makeSummary(
                kind: .restingHeartRate,
                isAvailableOnDevice: isHealthDataAvailable,
                errorMessage: metricErrors[.restingHeartRate],
                daysCount: rhrDaysCount,
                sampleCount: restingHeartRateSamples.count,
                latestSampleDate: latestRHR?.measuredAt,
                earliestAuthorizedDate: earliestAuthorizedDates[.restingHeartRate],
                latestValueDisplayText: latestRHR.map { String(format: "%.0f bpm", $0.value) }
            ),
            makeSummary(
                kind: .sleep,
                isAvailableOnDevice: isHealthDataAvailable,
                errorMessage: metricErrors[.sleep],
                daysCount: sleepDaysCount,
                sampleCount: sleepResult.sessions.count,
                latestSampleDate: latestSleep?.endDate,
                earliestAuthorizedDate: earliestAuthorizedDates[.sleep],
                latestValueDisplayText: latestSleep.map { formatDurationHours($0.sleepDurationHours) }
            ),
            makeSummary(
                kind: .activeEnergy,
                isAvailableOnDevice: isHealthDataAvailable,
                errorMessage: metricErrors[.activeEnergy],
                daysCount: energyDaysCount,
                sampleCount: max(energyDaysCount, hourlyActiveEnergyBuckets.filter { $0.kilocalories != nil }.count),
                latestSampleDate: resolvedLatestEnergyDate,
                earliestAuthorizedDate: earliestAuthorizedDates[.activeEnergy],
                latestValueDisplayText: rollingCurrentEnergy.map { String(format: "%.0f kcal", $0) }
            )
        ]

        return HealthDataSnapshot(
            isHealthDataAvailable: isHealthDataAvailable,
            fetchedAt: fetchedAt,
            windowDays: windowDays,
            baselineWindowDays: baselineDays,
            hrvSamplesByDay: hrvByDay,
            restingHeartRateSamplesByDay: rhrByDay,
            sleepSummariesByDay: sleepResult.summariesByDay,
            allSleepSessions: sleepResult.sessions,
            recent72HoursSleepHours: sleepResult.recent72HoursSleepHours,
            recent72HoursSleepIntervals: sleepResult.recent72HoursSleepIntervals,
            activeEnergyByDay: resolvedActiveEnergyByDay,
            hourlyActiveEnergyBuckets: hourlyActiveEnergyBuckets,
            earliestAuthorizedDates: earliestAuthorizedDates,
            metricErrors: metricErrors,
            metricSummaries: summaries,
            overallErrorMessage: overallErrorMessage
        )
    }

    private static func makeSummary(
        kind: HealthKitMetricKind,
        isAvailableOnDevice: Bool,
        errorMessage: String?,
        daysCount: Int,
        sampleCount: Int,
        latestSampleDate: Date?,
        earliestAuthorizedDate: Date?,
        latestValueDisplayText: String?
    ) -> HealthKitMetricSummary {
        let status: MetricFetchStatus
        if !isAvailableOnDevice {
            status = .unavailableOnDevice
        } else if let errorMessage {
            status = .failed(message: errorMessage)
        } else if daysCount > 0 || sampleCount > 0 {
            status = .available(daysCount: daysCount, sampleCount: sampleCount)
        } else {
            status = .noDataFound
        }

        return HealthKitMetricSummary(
            kind: kind,
            status: status,
            availableDaysCount: daysCount,
            totalWindowDays: 14,
            latestSampleDate: latestSampleDate,
            earliestAuthorizedDate: earliestAuthorizedDate,
            latestValueDisplayText: latestValueDisplayText
        )
    }

    static func formatDurationHours(_ hours: Double) -> String {
        let totalMinutes = Int((hours * 60).rounded())
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return "\(h)時間\(m)分"
    }
}
