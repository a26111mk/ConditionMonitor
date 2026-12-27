import Foundation

/// Stage 11: 直近7日間を基本対象期間とした「最近の傾向」（暫定仕様）を算出する。
///
/// 設計制約:
/// - 当日の潜在的疲労度スコアには加算しない（完全に独立した参考情報）。
/// - 単一指標のみで「疲労蓄積傾向」「回復傾向」と判定しない。
/// - HRV と安静時心拍数の重複・逆方向矛盾に配慮し、自律神経系ペアの重複加点を抑える。
/// - 活動エネルギーの軽微な増加 (d < 0.5) は無視し、低活動量を「回復」と誤判定しない。
/// - データ不足（基準値未確立・有効日数不足）の場合は「判定不能」とし、安定や回復へ誤判定しない。
enum RecentFatigueTrendEvaluator {
    static let trendWindowDaysCount = 7
    static let recentSubWindowDaysCount = 3
    static let minimumValidDaysIn7DayWindow = 4
    static let minimumValidDaysInRecentSubWindow = 2
    static let minimumEvaluablePrimaryMetrics = 2

    /// 各指標の直近3日平均偏差が「変化あり」とみなす基本閾値（標準化偏差 S 基準）
    static let metricDeviationThreshold = 0.5
    /// HRV + RHR の自律神経ペアのみで判定する場合に求める明確な偏差閾値（重複・軽微ノイズ抑制のため）
    static let autonomicOnlyPairDeviationThreshold = 0.75
    /// 回復傾向判定（改善方向への推移）を認める際の最小変化幅
    static let recoveryFromEarlierSpikeThreshold = 0.8
    static let nonRecoveryDeltaFloor = -0.35
    static let nonWorseningDeltaCeiling = 0.35

    private struct EvaluatedMetricTrend {
        let breakdown: RecentTrendMetricBreakdown
        let isPrimary: Bool
        let isEvaluable: Bool
        let recentMean: Double?
        let earlyMean: Double?
    }

    static func evaluate(
        from snapshot: HealthDataSnapshot,
        baseline: PersonalBaselineSummary,
        evaluationDate: Date,
        calendar: Calendar = .current
    ) -> RecentFatigueTrendResult {
        let targetDay = baseline.targetDay
        let primaryWindowDays = HealthDataProcessor.localDayWindow(
            referenceDate: targetDay,
            days: trendWindowDaysCount,
            calendar: calendar
        )
        let activityAnchorDay = calendar.date(byAdding: .day, value: -1, to: targetDay) ?? targetDay
        let activityWindowDays = HealthDataProcessor.localDayWindow(
            referenceDate: activityAnchorDay,
            days: trendWindowDaysCount,
            calendar: calendar
        )

        let hrvTrend = evaluateMetric(
            id: "hrv",
            name: "心拍変動（HRV / SDNN）",
            isPrimary: true,
            canImprove: true,
            windowDays: primaryWindowDays,
            baselineMetric: baseline.hrv
        ) { day in
            guard let x = snapshot.dailyHRVRepresentative(for: day),
                  let m = baseline.hrv.median,
                  let s = baseline.hrv.scale else {
                return nil
            }
            return (m - x) / s
        }

        let rhrTrend = evaluateMetric(
            id: "rhr",
            name: "安静時心拍数",
            isPrimary: true,
            canImprove: true,
            windowDays: primaryWindowDays,
            baselineMetric: baseline.restingHeartRate
        ) { day in
            guard let x = snapshot.dailyRestingHeartRateRepresentative(for: day),
                  let m = baseline.restingHeartRate.median,
                  let s = baseline.restingHeartRate.scale else {
                return nil
            }
            return (x - m) / s
        }

        let sleepTrend = evaluateMetric(
            id: "sleep",
            name: "主睡眠時間",
            isPrimary: true,
            canImprove: true,
            windowDays: primaryWindowDays,
            baselineMetric: baseline.mainSleep
        ) { day in
            guard let x = snapshot.sleepSummariesByDay[day]?.mainSleepHours,
                  let m = baseline.mainSleep.median,
                  let s = baseline.mainSleep.scale else {
                return nil
            }
            return (m - x) / s
        }

        let activityTrend = evaluateMetric(
            id: "activity",
            name: "活動エネルギー（補助）",
            isPrimary: false,
            canImprove: false,
            windowDays: activityWindowDays,
            baselineMetric: baseline.activeEnergy
        ) { day in
            guard let x = snapshot.activeEnergyByDay[day]?.totalKilocalories,
                  let m = baseline.activeEnergy.median,
                  let s = baseline.activeEnergy.scale else {
                return nil
            }
            let rawDeviation = (x - m) / s
            // Stage 11: 軽微な増加 (d < 0.5) および低活動量 (d <= 0) は中立 (0.0) 扱い
            return rawDeviation >= metricDeviationThreshold ? rawDeviation : 0.0
        }

        let allBreakdowns = [
            hrvTrend.breakdown,
            rhrTrend.breakdown,
            sleepTrend.breakdown,
            activityTrend.breakdown
        ]
        let evaluablePrimaryCount = [hrvTrend, rhrTrend, sleepTrend].filter(\.isEvaluable).count

        guard evaluablePrimaryCount >= minimumEvaluablePrimaryMetrics else {
            return RecentFatigueTrendResult(
                status: .indeterminate,
                reasonText: "直近7日間で比較可能な主要指標が不足しているため（\(evaluablePrimaryCount)/\(minimumEvaluablePrimaryMetrics)指標以上必要）、傾向を判定できません。",
                evaluablePrimaryMetricsCount: evaluablePrimaryCount,
                metricBreakdowns: allBreakdowns,
                hasAutonomicConflict: false
            )
        }

        let hrvDir = hrvTrend.breakdown.direction
        let rhrDir = rhrTrend.breakdown.direction
        let sleepDir = sleepTrend.breakdown.direction
        let actDir = activityTrend.breakdown.direction

        // HRV と RHR が逆方向に変化した場合は自律神経系の矛盾として扱う
        let hasAutonomicConflict =
            (hrvDir == .worsening && rhrDir == .improving) ||
            (hrvDir == .improving && rhrDir == .worsening)

        let effectiveHRVDir: RecentTrendMetricDirection = hasAutonomicConflict ? .neutral : hrvDir
        let effectiveRHRDir: RecentTrendMetricDirection = hasAutonomicConflict ? .neutral : rhrDir

        let primaryDirections = [effectiveHRVDir, effectiveRHRDir, sleepDir]
        let worseningPrimaryCount = primaryDirections.filter { $0 == .worsening }.count
        let improvingPrimaryCount = primaryDirections.filter { $0 == .improving }.count

        // 主要指標間で悪化と改善が混在する場合は、方向が定まらないため「おおむね安定」扱い
        if worseningPrimaryCount > 0 && improvingPrimaryCount > 0 {
            return RecentFatigueTrendResult(
                status: .stable,
                reasonText: "指標間で悪化と改善の両方向が混在しているため、全体としてはおおむね安定（大きな偏りなし）と判定しました。",
                evaluablePrimaryMetricsCount: evaluablePrimaryCount,
                metricBreakdowns: allBreakdowns,
                hasAutonomicConflict: hasAutonomicConflict
            )
        }

        // 1. 疲労蓄積傾向の判定（必ず複数指標の一致が必要）
        let sleepAndOtherWorsening =
            sleepDir == .worsening &&
            (effectiveHRVDir == .worsening || effectiveRHRDir == .worsening || actDir == .worsening)

        let autonomicAndActivityWorsening =
            actDir == .worsening &&
            (effectiveHRVDir == .worsening || effectiveRHRDir == .worsening)

        let strongAutonomicPairWorsening =
            effectiveHRVDir == .worsening &&
            effectiveRHRDir == .worsening &&
            (hrvTrend.recentMean ?? 0) >= autonomicOnlyPairDeviationThreshold &&
            (rhrTrend.recentMean ?? 0) >= autonomicOnlyPairDeviationThreshold

        if improvingPrimaryCount == 0 &&
            (sleepAndOtherWorsening || autonomicAndActivityWorsening || strongAutonomicPairWorsening) {
            let drivers = [hrvTrend, rhrTrend, sleepTrend, activityTrend]
                .filter { item in
                    if hasAutonomicConflict && (item.breakdown.id == "hrv" || item.breakdown.id == "rhr") {
                        return false
                    }
                    return item.breakdown.direction == .worsening
                }
                .map(\.breakdown.metricName)
            return RecentFatigueTrendResult(
                status: .accumulating,
                reasonText: "直近7日間の推移で複数指標（\(drivers.joined(separator: "、"))）に悪化傾向が継続しているため、疲労蓄積傾向と判定しました（暫定仕様）。",
                evaluablePrimaryMetricsCount: evaluablePrimaryCount,
                metricBreakdowns: allBreakdowns,
                hasAutonomicConflict: hasAutonomicConflict
            )
        }

        // 2. 回復傾向の判定（必ず複数主要指標の一致が必要・活動量低下は回復とみなさない）
        let sleepAndOtherImproving =
            sleepDir == .improving &&
            (effectiveHRVDir == .improving || effectiveRHRDir == .improving)

        let strongAutonomicPairImproving =
            effectiveHRVDir == .improving &&
            effectiveRHRDir == .improving &&
            (hrvTrend.recentMean ?? 0) <= -autonomicOnlyPairDeviationThreshold &&
            (rhrTrend.recentMean ?? 0) <= -autonomicOnlyPairDeviationThreshold

        if worseningPrimaryCount == 0 && actDir != .worsening &&
            (sleepAndOtherImproving || strongAutonomicPairImproving) {
            let drivers = [hrvTrend, rhrTrend, sleepTrend]
                .filter { item in
                    if hasAutonomicConflict && (item.breakdown.id == "hrv" || item.breakdown.id == "rhr") {
                        return false
                    }
                    return item.breakdown.direction == .improving
                }
                .map(\.breakdown.metricName)
            return RecentFatigueTrendResult(
                status: .recovering,
                reasonText: "直近7日間の推移で複数指標（\(drivers.joined(separator: "、"))）に継続的な改善が見られるため、回復傾向と判定しました（暫定仕様）。",
                evaluablePrimaryMetricsCount: evaluablePrimaryCount,
                metricBreakdowns: allBreakdowns,
                hasAutonomicConflict: hasAutonomicConflict
            )
        }

        // 3. おおむね安定（変化なし・単一指標のみ変化・一時的悪化後の戻り・HRV/RHR逆方向）
        let reasonText: String
        if hasAutonomicConflict {
            reasonText = "HRVと安静時心拍数が逆方向に変化しており一貫した悪化・改善ではないため、おおむね安定と判定しました。"
        } else if worseningPrimaryCount == 1 || actDir == .worsening {
            reasonText = "変化が見られた指標は単独にとどまっており、複数指標の一致が確認されないため、おおむね安定と判定しました。"
        } else if improvingPrimaryCount == 1 {
            reasonText = "改善が見られた指標は単独にとどまっており、複数指標での継続的改善には至っていないため、おおむね安定と判定しました。"
        } else {
            reasonText = "直近7日間の各指標は個人基準値付近でおおむね安定して推移しています。"
        }

        return RecentFatigueTrendResult(
            status: .stable,
            reasonText: reasonText,
            evaluablePrimaryMetricsCount: evaluablePrimaryCount,
            metricBreakdowns: allBreakdowns,
            hasAutonomicConflict: hasAutonomicConflict
        )
    }

    private static func evaluateMetric(
        id: String,
        name: String,
        isPrimary: Bool,
        canImprove: Bool,
        windowDays: [Date],
        baselineMetric: MetricBaselineSummary,
        deviationForDay: (Date) -> Double?
    ) -> EvaluatedMetricTrend {
        guard baselineMetric.isUsable else {
            return EvaluatedMetricTrend(
                breakdown: RecentTrendMetricBreakdown(
                    id: id,
                    metricName: name,
                    direction: .insufficient,
                    validDaysIn7DayWindow: 0,
                    recentDaysCount: 0,
                    earlyMeanDeviation: nil,
                    recentMeanDeviation: nil,
                    note: "個人基準値が未確立のため対象外"
                ),
                isPrimary: isPrimary,
                isEvaluable: false,
                recentMean: nil,
                earlyMean: nil
            )
        }

        let splitIndex = max(0, windowDays.count - recentSubWindowDaysCount)
        let earlyDays = Array(windowDays.prefix(splitIndex))
        let recentDays = Array(windowDays.suffix(recentSubWindowDaysCount))

        let earlyDeviations = earlyDays.compactMap(deviationForDay)
        let recentDeviations = recentDays.compactMap(deviationForDay)
        let totalValidDays = earlyDeviations.count + recentDeviations.count

        guard totalValidDays >= minimumValidDaysIn7DayWindow,
              recentDeviations.count >= minimumValidDaysInRecentSubWindow,
              !earlyDeviations.isEmpty else {
            return EvaluatedMetricTrend(
                breakdown: RecentTrendMetricBreakdown(
                    id: id,
                    metricName: name,
                    direction: .insufficient,
                    validDaysIn7DayWindow: totalValidDays,
                    recentDaysCount: recentDeviations.count,
                    earlyMeanDeviation: nil,
                    recentMeanDeviation: nil,
                    note: "直近7日間の有効日数不足（\(totalValidDays)/7日・直近3日\(recentDeviations.count)日）"
                ),
                isPrimary: isPrimary,
                isEvaluable: false,
                recentMean: nil,
                earlyMean: nil
            )
        }

        let earlyMean = earlyDeviations.reduce(0.0, +) / Double(earlyDeviations.count)
        let recentMean = recentDeviations.reduce(0.0, +) / Double(recentDeviations.count)
        let delta = recentMean - earlyMean

        let recentWorseningDays = recentDeviations.filter { $0 >= metricDeviationThreshold }.count
        let recentImprovingDays = recentDeviations.filter { $0 <= -metricDeviationThreshold }.count

        let direction: RecentTrendMetricDirection
        let note: String

        if recentMean >= metricDeviationThreshold &&
            recentWorseningDays >= minimumValidDaysInRecentSubWindow &&
            delta > nonRecoveryDeltaFloor {
            direction = .worsening
            note = "直近3日で負荷増加・低下傾向が継続"
        } else if canImprove && (
            (recentMean <= -metricDeviationThreshold &&
             recentImprovingDays >= minimumValidDaysInRecentSubWindow &&
             delta < nonWorseningDeltaCeiling) ||
            (earlyMean >= recoveryFromEarlierSpikeThreshold &&
             recentMean <= -0.25 &&
             delta <= -recoveryFromEarlierSpikeThreshold)
        ) {
            direction = .improving
            note = "直近で個人基準より良好な状態へ改善傾向"
        } else {
            direction = .neutral
            if earlyMean >= 0.7 && recentMean < metricDeviationThreshold {
                note = "一時的な悪化後に個人基準付近へ回復"
            } else {
                note = "個人基準付近で大きな変化なし"
            }
        }

        return EvaluatedMetricTrend(
            breakdown: RecentTrendMetricBreakdown(
                id: id,
                metricName: name,
                direction: direction,
                validDaysIn7DayWindow: totalValidDays,
                recentDaysCount: recentDeviations.count,
                earlyMeanDeviation: earlyMean,
                recentMeanDeviation: recentMean,
                note: note
            ),
            isPrimary: isPrimary,
            isEvaluable: true,
            recentMean: recentMean,
            earlyMean: earlyMean
        )
    }
}
