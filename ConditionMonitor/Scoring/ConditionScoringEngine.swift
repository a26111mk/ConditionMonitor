import Foundation

enum ConditionScoringEngine {
    static func evaluate(
        snapshot: HealthDataSnapshot,
        sleepGoalHours: Double,
        evaluationDate: Date = .now,
        calendar: Calendar = .current,
        previousBoundaryMinutes: Double? = nil
    ) -> ConditionEvaluationResult {
        let baseline = PersonalBaselineCalculator.calculate(
            from: snapshot,
            evaluationDate: evaluationDate,
            calendar: calendar,
            previousBoundaryMinutes: previousBoundaryMinutes
        )
        let targetDay = baseline.targetDay
        let cycleBoundary = baseline.sleepCycleBoundary
        let fatigue = FatigueEstimator.estimate(
            from: snapshot,
            baseline: baseline,
            sleepGoalHours: sleepGoalHours,
            evaluationDate: evaluationDate,
            calendar: calendar
        )
        let sleepiness = SleepinessEstimator.estimate(
            from: snapshot,
            baseline: baseline,
            sleepGoalHours: sleepGoalHours,
            evaluationDate: evaluationDate,
            calendar: calendar
        )
        let recentTrend = RecentFatigueTrendEvaluator.evaluate(
            from: snapshot,
            baseline: baseline,
            evaluationDate: evaluationDate,
            calendar: calendar
        )

        let dataSummary = buildDataSummary(
            snapshot: snapshot,
            evaluationDate: evaluationDate,
            cycleBoundary: cycleBoundary,
            fatigue: fatigue,
            sleepiness: sleepiness
        )
        let latestSourceDataDate = [
            fatigue.latestSourceDataDate,
            sleepiness.latestSourceDataDate,
            snapshot.latestSourceDataDate
        ]
        .compactMap { $0 }
        .max()

        return ConditionEvaluationResult(
            evaluatedAt: evaluationDate,
            targetDate: targetDay,
            sleepGoalHours: sleepGoalHours,
            healthKitFetchedAt: snapshot.fetchedAt,
            latestSourceDataDate: latestSourceDataDate,
            sleepCycleBoundary: cycleBoundary,
            baseline: baseline,
            fatigue: fatigue,
            sleepiness: sleepiness,
            recentTrend: recentTrend,
            dataSummary: dataSummary
        )
    }

    private static func buildDataSummary(
        snapshot: HealthDataSnapshot,
        evaluationDate: Date,
        cycleBoundary: SleepCycleBoundaryResult?,
        fatigue: FatigueEstimateResult,
        sleepiness: SleepinessEstimateResult
    ) -> String {
        let rollingStart = evaluationDate.addingTimeInterval(-24.0 * 3600.0)
        var parts: [String] = []
        if let hrv = HealthDataProcessor.median(snapshot.hrvSamples(in: rollingStart, to: evaluationDate).map(\.value)) {
            parts.append(String(format: "HRV %.1fms", hrv))
        }
        if let rhr = PersonalBaselineCalculator.restingHeartRateRepresentative(
            from: snapshot.restingHeartRateSamples(in: rollingStart, to: evaluationDate)
        ) {
            parts.append(String(format: "安静時心拍 %.0fbpm", rhr))
        }
        if let sleep = HealthDataProcessor.latestCompletedMainSleep(
            in: snapshot,
            upTo: evaluationDate,
            cycleBoundary: cycleBoundary
        )?.sleepDurationHours {
            parts.append("主睡眠 \(HealthDataProcessor.formatDurationHours(sleep))")
        }
        if let t72 = snapshot.recent72HoursSleepHours {
            parts.append("72h睡眠 \(HealthDataProcessor.formatDurationHours(t72))")
        }
        if parts.isEmpty {
            return "直近評価データ未記録（不足：疲労\(fatigue.missingItems.count)項目・眠気\(sleepiness.missingItems.count)項目）"
        }
        return parts.joined(separator: " / ")
    }
}
