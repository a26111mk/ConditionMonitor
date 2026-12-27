import Foundation

enum SleepCycleBoundarySource: String, Hashable, Sendable {
    case medianWakeTime = "直近14日間の起床時刻中央値"
    case fallbackInsufficientData = "睡眠データ不足のため既定境界（05:00）を使用"
    case fallbackIrregularRhythm = "起床時刻の変動が大きいため固定境界（05:00）を使用"
}

struct SleepCycleBoundaryResult: Hashable, Sendable {
    let boundaryMinutesFromMidnight: Double
    let source: SleepCycleBoundarySource
    let validSleepDaysCount: Int
    let medianWakeMinutesFromMidnight: Double?
    let madMinutes: Double?
    let meanResultantLength: Double?
    let isDampedFromPrevious: Bool
    let logicalTargetDay: Date
    let cycleStartDate: Date
    let cycleEndDate: Date

    var isFallback: Bool {
        source != .medianWakeTime
    }

    var formattedBoundaryTime: String {
        let roundedTotal = Int(boundaryMinutesFromMidnight.rounded()) % 1440
        let positive = roundedTotal >= 0 ? roundedTotal : roundedTotal + 1440
        let hours = positive / 60
        let minutes = positive % 60
        return String(format: "%02d:%02d", hours, minutes)
    }

    var summaryDescription: String {
        switch source {
        case .medianWakeTime:
            let madPart = madMinutes.map { String(format: "・MAD %.0f分", $0) } ?? ""
            let dampPart = isDampedFromPrevious ? "・急変抑制済み" : ""
            return "境界 \(formattedBoundaryTime)（過去\(validSleepDaysCount)日の中央値\(madPart)\(dampPart)）"
        case .fallbackInsufficientData:
            return "境界 \(formattedBoundaryTime)（睡眠データ \(validSleepDaysCount)/14日・7日未満のため既定値）"
        case .fallbackIrregularRhythm:
            let madPart = madMinutes.map { String(format: "・MAD %.0f分", $0) } ?? ""
            return "境界 \(formattedBoundaryTime)（起床リズム不規則のため固定フォールバック\(madPart)）"
        }
    }
}

/// 暦日 00:00 に依存せず、直近14日間の過去主睡眠の起床時刻中央値から睡眠サイクル境界を算出する。
/// 評価対象期間および未来の睡眠データは境界算出に絶対に使用しない。
enum SleepCycleBoundaryCalculator {
    static let defaultFallbackMinutesFromMidnight: Double = 5.0 * 60.0 // 05:00
    static let minimumEffectiveDays: Int = PersonalBaselineCalculator.minimumEffectiveDays // 7日
    static let lookbackDaysCount: Int = PersonalBaselineCalculator.baselineWindowDaysCount // 14日
    static let maxIrregularMADMinutes: Double = 90.0
    static let minimumMeanResultantLength: Double = 0.70
    static let maxSingleStepShiftMinutes: Double = 30.0
    static let cycleBucketLeadMinutes: Double = 4.0 * 60.0

    static func calculate(
        from sessions: [SleepSession],
        evaluationDate: Date,
        calendar: Calendar = .current,
        previousBoundaryMinutes: Double? = nil
    ) -> SleepCycleBoundaryResult {
        // 未来データは除外し、主睡眠のみを対象にする
        let mainSleeps = sessions
            .filter { $0.isMainSleep && $0.endDate <= evaluationDate }
            .sorted { $0.endDate < $1.endDate }

        // 第1パス：評価対象日（当日0時）より前のデータのみで暫定境界を推定し、評価期間データの混入を防ぐ
        let evalDayStart = calendar.startOfDay(for: evaluationDate)
        let pass1WindowStart = evalDayStart.addingTimeInterval(-Double(lookbackDaysCount) * 24.0 * 3600.0)
        let pass1Candidates = deduplicateMainSleepsByLocalDay(
            mainSleeps.filter { $0.endDate >= pass1WindowStart && $0.endDate < evalDayStart },
            calendar: calendar
        )
        let pass1Estimate = computeRawBoundaryEstimate(from: pass1Candidates, calendar: calendar)
        let pass1Bounds = cycleBounds(
            containing: evaluationDate,
            boundaryMinutes: pass1Estimate.boundaryMinutes,
            calendar: calendar
        )

        // 第2パス：暫定評価サイクル開始時刻より厳密に前の14日間のみを使用して確定境界を算出
        let strictCutoff = pass1Bounds.cycleStart
        let pass2WindowStart = strictCutoff.addingTimeInterval(-Double(lookbackDaysCount) * 24.0 * 3600.0)
        let pass2Candidates = deduplicateMainSleepsByBucket(
            mainSleeps.filter { $0.endDate >= pass2WindowStart && $0.endDate < strictCutoff },
            boundaryMinutes: pass1Estimate.boundaryMinutes,
            calendar: calendar
        )

        let rawEstimate = computeRawBoundaryEstimate(from: pass2Candidates, calendar: calendar)

        var finalBoundaryMinutes = rawEstimate.boundaryMinutes
        var isDamped = false

        // 前回境界があり今回も個人起床中央値を用いる場合は、1回で大きく変動しないよう ±30分に抑制する
        if rawEstimate.source == .medianWakeTime,
           let previousBoundaryMinutes {
            let delta = signedCircularDeltaMinutes(rawEstimate.boundaryMinutes, from: previousBoundaryMinutes)
            if abs(delta) > maxSingleStepShiftMinutes {
                let clampedDelta = delta > 0 ? maxSingleStepShiftMinutes : -maxSingleStepShiftMinutes
                finalBoundaryMinutes = normalizeMinutes(previousBoundaryMinutes + clampedDelta)
                isDamped = true
            }
        }

        let finalBounds = cycleBounds(
            containing: evaluationDate,
            boundaryMinutes: finalBoundaryMinutes,
            calendar: calendar
        )

        return SleepCycleBoundaryResult(
            boundaryMinutesFromMidnight: finalBoundaryMinutes,
            source: rawEstimate.source,
            validSleepDaysCount: rawEstimate.validDaysCount,
            medianWakeMinutesFromMidnight: rawEstimate.medianMinutes,
            madMinutes: rawEstimate.madMinutes,
            meanResultantLength: rawEstimate.meanResultantLength,
            isDampedFromPrevious: isDamped,
            logicalTargetDay: finalBounds.targetDay,
            cycleStartDate: finalBounds.cycleStart,
            cycleEndDate: finalBounds.cycleEnd
        )
    }

    static func cycleBucketDay(
        for date: Date,
        boundaryMinutes: Double,
        calendar: Calendar = .current
    ) -> Date {
        let bucketCutoffMinutes = normalizeMinutes(boundaryMinutes - cycleBucketLeadMinutes)
        return cycleBounds(
            containing: date,
            boundaryMinutes: bucketCutoffMinutes,
            calendar: calendar
        ).targetDay
    }

    static func cycleBounds(
        containing date: Date,
        boundaryMinutes: Double,
        calendar: Calendar = .current
    ) -> (cycleStart: Date, cycleEnd: Date, targetDay: Date) {
        let dayStart = calendar.startOfDay(for: date)
        let todayBoundary = boundaryDate(on: dayStart, boundaryMinutes: boundaryMinutes, calendar: calendar)

        if date >= todayBoundary {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(24 * 3600)
            let nextBoundary = boundaryDate(on: nextDay, boundaryMinutes: boundaryMinutes, calendar: calendar)
            return (todayBoundary, nextBoundary, dayStart)
        } else {
            let prevDay = calendar.date(byAdding: .day, value: -1, to: dayStart) ?? dayStart.addingTimeInterval(-24 * 3600)
            let prevBoundary = boundaryDate(on: prevDay, boundaryMinutes: boundaryMinutes, calendar: calendar)
            return (prevBoundary, todayBoundary, prevDay)
        }
    }

    static func boundaryDate(
        on localDayStart: Date,
        boundaryMinutes: Double,
        calendar: Calendar
    ) -> Date {
        let normalized = normalizeMinutes(boundaryMinutes)
        let totalMinutes = Int(normalized.rounded()) % 1440
        let hour = totalMinutes / 60
        let minute = totalMinutes % 60
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: localDayStart)
            ?? localDayStart.addingTimeInterval(Double(totalMinutes) * 60.0)
    }

    static func minutesFromMidnight(of date: Date, calendar: Calendar) -> Double {
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        let h = Double(components.hour ?? 0)
        let m = Double(components.minute ?? 0)
        let s = Double(components.second ?? 0)
        return normalizeMinutes(h * 60.0 + m + s / 60.0)
    }

    static func normalizeMinutes(_ minutes: Double) -> Double {
        let mod = minutes.truncatingRemainder(dividingBy: 1440.0)
        return mod >= 0 ? mod : mod + 1440.0
    }

    static func signedCircularDeltaMinutes(_ target: Double, from reference: Double) -> Double {
        var diff = (normalizeMinutes(target) - normalizeMinutes(reference))
            .truncatingRemainder(dividingBy: 1440.0)
        if diff >= 720.0 { diff -= 1440.0 }
        if diff < -720.0 { diff += 1440.0 }
        return diff
    }

    // MARK: - Private Helpers

    private struct RawEstimate {
        let boundaryMinutes: Double
        let source: SleepCycleBoundarySource
        let validDaysCount: Int
        let medianMinutes: Double?
        let madMinutes: Double?
        let meanResultantLength: Double?
    }

    private static func deduplicateMainSleepsByLocalDay(
        _ sessions: [SleepSession],
        calendar: Calendar
    ) -> [SleepSession] {
        let grouped = Dictionary(grouping: sessions) { calendar.startOfDay(for: $0.endDate) }
        return grouped.values.compactMap { daySessions in
            daySessions.max { lhs, rhs in
                if lhs.sleepDurationSeconds != rhs.sleepDurationSeconds {
                    return lhs.sleepDurationSeconds < rhs.sleepDurationSeconds
                }
                return lhs.endDate < rhs.endDate
            }
        }
        .sorted { $0.endDate < $1.endDate }
    }

    private static func deduplicateMainSleepsByBucket(
        _ sessions: [SleepSession],
        boundaryMinutes: Double,
        calendar: Calendar
    ) -> [SleepSession] {
        let grouped = Dictionary(grouping: sessions) {
            cycleBucketDay(for: $0.endDate, boundaryMinutes: boundaryMinutes, calendar: calendar)
        }
        return grouped.values.compactMap { bucketSessions in
            bucketSessions.max { lhs, rhs in
                if lhs.sleepDurationSeconds != rhs.sleepDurationSeconds {
                    return lhs.sleepDurationSeconds < rhs.sleepDurationSeconds
                }
                return lhs.endDate < rhs.endDate
            }
        }
        .sorted { $0.endDate < $1.endDate }
    }

    private static func computeRawBoundaryEstimate(
        from sessions: [SleepSession],
        calendar: Calendar
    ) -> RawEstimate {
        let count = sessions.count
        guard count >= minimumEffectiveDays else {
            return RawEstimate(
                boundaryMinutes: defaultFallbackMinutesFromMidnight,
                source: .fallbackInsufficientData,
                validDaysCount: count,
                medianMinutes: nil,
                madMinutes: nil,
                meanResultantLength: nil
            )
        }

        let wakeMinutes = sessions.map { minutesFromMidnight(of: $0.endDate, calendar: calendar) }
        let twoPiOverDay = (2.0 * Double.pi) / 1440.0

        var sumSin = 0.0
        var sumCos = 0.0
        for m in wakeMinutes {
            let angle = m * twoPiOverDay
            sumSin += sin(angle)
            sumCos += cos(angle)
        }

        let n = Double(wakeMinutes.count)
        let meanSin = sumSin / n
        let meanCos = sumCos / n
        let resultantLength = hypot(meanSin, meanCos)

        let meanAngle = atan2(meanSin, meanCos)
        let meanMinutes = normalizeMinutes(meanAngle / twoPiOverDay)

        let centeredDeltas = wakeMinutes.map { signedCircularDeltaMinutes($0, from: meanMinutes) }
        let medianDelta = PersonalBaselineCalculator.median(centeredDeltas) ?? 0.0
        let circularMedian = normalizeMinutes(meanMinutes + medianDelta)

        let absDeviations = wakeMinutes.map { abs(signedCircularDeltaMinutes($0, from: circularMedian)) }
        let mad = PersonalBaselineCalculator.median(absDeviations) ?? 0.0

        if mad > maxIrregularMADMinutes || resultantLength < minimumMeanResultantLength {
            return RawEstimate(
                boundaryMinutes: defaultFallbackMinutesFromMidnight,
                source: .fallbackIrregularRhythm,
                validDaysCount: count,
                medianMinutes: circularMedian,
                madMinutes: mad,
                meanResultantLength: resultantLength
            )
        }

        return RawEstimate(
            boundaryMinutes: circularMedian,
            source: .medianWakeTime,
            validDaysCount: count,
            medianMinutes: circularMedian,
            madMinutes: mad,
            meanResultantLength: resultantLength
        )
    }
}
