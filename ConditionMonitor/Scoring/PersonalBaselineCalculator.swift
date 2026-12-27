import Foundation

enum PersonalBaselineCalculator {
    static let madNormalConsistencyFactor = 1.4826
    static let minimumEffectiveDays = 7
    static let establishedDaysThreshold = 10
    static let baselineWindowDaysCount = 14

    static func baselineStatus(effectiveDays: Int) -> ElementBaselineStatus {
        switch effectiveDays {
        case establishedDaysThreshold...:
            return .established
        case minimumEffectiveDays..<establishedDaysThreshold:
            return .provisional
        default:
            return .unestablished
        }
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

    static func mad(_ values: [Double], median: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let deviations = values.map { abs($0 - median) }
        return Self.median(deviations)
    }

    static func sigmaMin(for kind: BaselineMetricKind, median: Double) -> Double {
        switch kind {
        case .hrv:
            return 5.0
        case .restingHeartRate:
            return 2.0
        case .mainSleep:
            return 0.5
        case .activeEnergy:
            return max(80.0, 0.15 * median)
        case .awakeMinutes:
            return 5.0
        }
    }

    static func robustScale(mad: Double, sigmaMin: Double) -> Double {
        max(madNormalConsistencyFactor * mad, sigmaMin)
    }

    static func computeMetricBaseline(
        kind: BaselineMetricKind,
        values: [Double]
    ) -> MetricBaselineSummary {
        let count = values.count
        let status = baselineStatus(effectiveDays: count)

        guard count >= minimumEffectiveDays, let medianValue = median(values),
              let madValue = mad(values, median: medianValue)
        else {
            return MetricBaselineSummary(
                kind: kind,
                effectiveDaysCount: count,
                totalWindowDays: baselineWindowDaysCount,
                status: status,
                median: nil,
                mad: nil,
                scale: nil,
                sigmaMin: nil
            )
        }

        let floor = sigmaMin(for: kind, median: medianValue)
        let scaleValue = robustScale(mad: madValue, sigmaMin: floor)

        return MetricBaselineSummary(
            kind: kind,
            effectiveDaysCount: count,
            totalWindowDays: baselineWindowDaysCount,
            status: status,
            median: medianValue,
            mad: madValue,
            scale: scaleValue,
            sigmaMin: floor
        )
    }

    /// 評価対象期間および直近サンプル自身は含めず、直前14日間のローリング区間・サイクル単位の有効データのみで個人基準値を算出する
    static func calculate(
        from snapshot: HealthDataSnapshot,
        evaluationDate: Date,
        calendar: Calendar = .current,
        previousBoundaryMinutes: Double? = nil
    ) -> PersonalBaselineSummary {
        let cycleBoundary = SleepCycleBoundaryCalculator.calculate(
            from: snapshot.allSleepSessions,
            evaluationDate: evaluationDate,
            calendar: calendar,
            previousBoundaryMinutes: previousBoundaryMinutes
        )
        let targetDay = cycleBoundary.logicalTargetDay
        let baselineDays = HealthDataProcessor.baselineDayWindow(
            referenceDate: targetDay,
            days: baselineWindowDaysCount,
            calendar: calendar
        )
        let baselineDaySet = Set(baselineDays)

        var hrvValues: [Double] = []
        var hrvSleepValues: [Double] = []
        var hrvAwakeValues: [Double] = []

        var rhrValues: [Double] = []
        var rhrSleepValues: [Double] = []
        var rhrAwakeValues: [Double] = []

        let usesRollingEnergy = !snapshot.hourlyActiveEnergyBuckets.isEmpty
        var rollingEnergyValues: [Double] = []

        // 直近24時間 (evaluationDate - 24h, evaluationDate] を除いた過去14個の24時間窓で個人基準値を集計
        for offset in (1...baselineWindowDaysCount).reversed() {
            let binEnd = evaluationDate.addingTimeInterval(-Double(offset) * 24.0 * 3600.0)
            let binStart = evaluationDate.addingTimeInterval(-Double(offset + 1) * 24.0 * 3600.0)

            let hrvBin = snapshot.hrvSamples(in: binStart, to: binEnd)
            if let med = median(hrvBin.map(\.value)) {
                hrvValues.append(med)
            }
            let hrvSleep = hrvBin.filter {
                HealthDataProcessor.measurementContext(for: $0.measuredAt, in: snapshot.allSleepSessions) == .duringSleep
            }
            if let med = median(hrvSleep.map(\.value)) {
                hrvSleepValues.append(med)
            }
            let hrvAwake = hrvBin.filter {
                HealthDataProcessor.measurementContext(for: $0.measuredAt, in: snapshot.allSleepSessions) == .awake
            }
            if let med = median(hrvAwake.map(\.value)) {
                hrvAwakeValues.append(med)
            }

            let rhrBin = snapshot.restingHeartRateSamples(in: binStart, to: binEnd)
            if let rep = restingHeartRateRepresentative(from: rhrBin) {
                rhrValues.append(rep)
            }
            let rhrSleep = rhrBin.filter {
                HealthDataProcessor.measurementContext(for: $0.measuredAt, in: snapshot.allSleepSessions) == .duringSleep
            }
            if let rep = restingHeartRateRepresentative(from: rhrSleep) {
                rhrSleepValues.append(rep)
            }
            let rhrAwake = rhrBin.filter {
                HealthDataProcessor.measurementContext(for: $0.measuredAt, in: snapshot.allSleepSessions) == .awake
            }
            if let rep = restingHeartRateRepresentative(from: rhrAwake) {
                rhrAwakeValues.append(rep)
            }

            if usesRollingEnergy, let energySum = snapshot.rollingActiveEnergy(from: binStart, to: binEnd) {
                rollingEnergyValues.append(energySum)
            }
        }

        let currentMainSleep = HealthDataProcessor.latestCompletedMainSleep(
            in: snapshot,
            upTo: evaluationDate,
            cycleBoundary: cycleBoundary
        )

        // 主睡眠・睡眠中断時間：現在の評価主睡眠を除いた過去14サイクル分の主睡眠のみを使用
        let priorMainSleeps = snapshot.allSleepSessions.filter { session in
            guard session.isMainSleep, session.endDate <= evaluationDate else { return false }
            if let currentMainSleep, session.id == currentMainSleep.id {
                return false
            }
            if let currentMainSleep, session.endDate >= currentMainSleep.startDate {
                return false
            }
            return session.endDate < cycleBoundary.cycleEndDate
        }
        let groupedPriorSleeps = Dictionary(grouping: priorMainSleeps) { session in
            SleepCycleBoundaryCalculator.cycleBucketDay(
                for: session.endDate,
                boundaryMinutes: cycleBoundary.boundaryMinutesFromMidnight,
                calendar: calendar
            )
        }

        var sleepValues: [Double] = []
        var awakeValues: [Double] = []
        for day in baselineDays {
            guard baselineDaySet.contains(day),
                  let chosen = groupedPriorSleeps[day]?.max(by: { lhs, rhs in
                      if lhs.sleepDurationSeconds != rhs.sleepDurationSeconds {
                          return lhs.sleepDurationSeconds < rhs.sleepDurationSeconds
                      }
                      return lhs.endDate < rhs.endDate
                  }) else {
                continue
            }
            sleepValues.append(chosen.sleepDurationHours)
            if chosen.hasAwakeMeasurement {
                awakeValues.append(chosen.awakeDurationMinutes)
            }
        }

        let energyValues: [Double]
        if usesRollingEnergy {
            energyValues = rollingEnergyValues
        } else {
            energyValues = baselineDays.compactMap { snapshot.activeEnergyByDay[$0]?.totalKilocalories }
        }

        return PersonalBaselineSummary(
            targetDay: targetDay,
            baselineWindowDays: baselineDays,
            hrv: computeMetricBaseline(kind: .hrv, values: hrvValues),
            restingHeartRate: computeMetricBaseline(kind: .restingHeartRate, values: rhrValues),
            mainSleep: computeMetricBaseline(kind: .mainSleep, values: sleepValues),
            activeEnergy: computeMetricBaseline(kind: .activeEnergy, values: energyValues),
            awakeMinutes: computeMetricBaseline(kind: .awakeMinutes, values: awakeValues),
            hrvSleepContext: computeMetricBaseline(kind: .hrv, values: hrvSleepValues),
            hrvAwakeContext: computeMetricBaseline(kind: .hrv, values: hrvAwakeValues),
            restingHeartRateSleepContext: computeMetricBaseline(kind: .restingHeartRate, values: rhrSleepValues),
            restingHeartRateAwakeContext: computeMetricBaseline(kind: .restingHeartRate, values: rhrAwakeValues),
            sleepCycleBoundary: cycleBoundary,
            usesRollingActiveEnergyBaseline: usesRollingEnergy
        )
    }

    static func restingHeartRateRepresentative(from samples: [HealthMetricSample]) -> Double? {
        let valid = samples.filter { $0.value > 0 }
        guard !valid.isEmpty else { return nil }
        let watchSamples = valid.filter(\.isAppleWatchSource)
        if !watchSamples.isEmpty {
            return median(watchSamples.map(\.value))
        }
        return valid.max(by: { $0.measuredAt < $1.measuredAt })?.value
    }
}
