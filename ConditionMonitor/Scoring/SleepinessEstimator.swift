import Foundation

enum SleepinessEstimator {
    static let weightRecentSleep = 40
    static let weightSleepDebt72h = 30
    static let weightTimeSinceWake = 20
    static let weightAwakeDuration = 10
    static let maxWakeElapsedHours = 48.0

    static func estimate(
        from snapshot: HealthDataSnapshot,
        baseline: PersonalBaselineSummary,
        sleepGoalHours: Double,
        evaluationDate: Date,
        calendar: Calendar = .current
    ) -> SleepinessEstimateResult {
        var subScores: [String: Double] = [:]
        var missingItems: [String] = []
        var usedReasons: [String] = []
        var contributingBaselineStatuses: [ElementBaselineStatus] = []

        // 1. 直近の完了した主睡眠時間 (40%) ※午前0時で欠損にせず睡眠サイクル・24h窓で判定、基準未確立時は利用不可
        let currentMainSleep = HealthDataProcessor.latestCompletedMainSleep(
            in: snapshot,
            upTo: evaluationDate,
            cycleBoundary: baseline.sleepCycleBoundary
        )
        let recentSleep = currentMainSleep?.sleepDurationHours
        let sleepBaseline = baseline.mainSleep
        let recentSleepSubScore: Double?
        let recentSleepDirectionNote: String
        if let x = recentSleep, let m = sleepBaseline.median, let s = sleepBaseline.scale, sleepBaseline.isUsable {
            let deltaGoal = max(0.0, sleepGoalHours - x)
            let dBase = (m - x) / s
            let sGoal = ScoreSufficiencyEvaluator.clamp(15.0 + 25.0 * deltaGoal, min: 0.0, max: 100.0)
            let sBase = ScoreSufficiencyEvaluator.linearScore(deviation: dBase)
            let sub = 0.5 * sGoal + 0.5 * sBase
            recentSleepSubScore = sub
            subScores["recent_sleep"] = sub
            contributingBaselineStatuses.append(sleepBaseline.status)

            if deltaGoal >= 0.5 && x < m - 0.35 {
                recentSleepDirectionNote = "睡眠目標・個人基準より短い傾向"
                usedReasons.append("直近の主睡眠時間が睡眠目標と個人基準を下回っています")
            } else if deltaGoal >= 0.5 {
                recentSleepDirectionNote = String(format: "睡眠目標より約%.1f時間短い", deltaGoal)
                usedReasons.append("直近の主睡眠時間が睡眠目標を下回っています")
            } else if x < m - 0.35 {
                recentSleepDirectionNote = "個人基準より短め"
                usedReasons.append("直近の主睡眠時間が個人基準より短めです")
            } else {
                recentSleepDirectionNote = "目標・個人基準に対しておおむね十分"
                usedReasons.append("直近の主睡眠時間は目標・個人基準に対しておおむね確保されています")
            }
        } else {
            recentSleepSubScore = nil
            missingItems.append("直近の主睡眠時間")
            if recentSleep == nil {
                recentSleepDirectionNote = "睡眠データ未記録（0時間と断定しない）"
            } else {
                recentSleepDirectionNote = "基準値未確立（\(sleepBaseline.effectiveDaysCount)/14日・7日以上で比較）"
            }
        }

        // 2. 直近72時間の睡眠不足 (30%, 昼寝を含む)
        let total72h: Double?
        let latest72hSleepEnd: Date?
        if abs(evaluationDate.timeIntervalSince(snapshot.fetchedAt)) < 1.0 || snapshot.allSleepSessions.isEmpty {
            total72h = snapshot.recent72HoursSleepHours
            latest72hSleepEnd = snapshot.recent72HoursSleepIntervals.max(by: { $0.endDate < $1.endDate })?.endDate
        } else {
            let mergedAsleep = HealthDataProcessor.mergeIntervals(snapshot.allSleepSessions.flatMap(\.asleepIntervals))
            let computed = HealthDataProcessor.calculateRecent72HoursSleep(
                mergedAsleepIntervals: mergedAsleep,
                referenceDate: evaluationDate,
                earliestAuthorizedDate: snapshot.earliestAuthorizedDates[.sleep]
            )
            total72h = computed.totalHours
            latest72hSleepEnd = computed.clippedIntervals.max(by: { $0.endDate < $1.endDate })?.endDate
        }
        let target72h = 3.0 * sleepGoalHours
        let debt72hSubScore: Double?
        let debt72hDirectionNote: String
        if let t72 = total72h {
            let delta72h = max(0.0, target72h - t72)
            let sub = ScoreSufficiencyEvaluator.clamp(10.0 + 15.0 * delta72h, min: 0.0, max: 100.0)
            debt72hSubScore = sub
            subScores["sleep_debt_72h"] = sub

            if delta72h >= 2.0 {
                debt72hDirectionNote = String(format: "累積で約%.1f時間の不足傾向（昼寝含む）", delta72h)
                usedReasons.append("直近72時間の総睡眠時間（昼寝含む）に不足傾向があります")
            } else if delta72h > 0.25 {
                debt72hDirectionNote = String(format: "わずかな不足傾向（約%.1f時間）", delta72h)
                usedReasons.append("直近72時間の総睡眠時間は目標に対してわずかに少なめです")
            } else {
                debt72hDirectionNote = "直近72時間の累積睡眠は目標以上"
                usedReasons.append("直近72時間の累積睡眠はおおむね十分です")
            }
        } else {
            debt72hSubScore = nil
            missingItems.append("直近72時間の睡眠時間")
            debt72hDirectionNote = "72時間睡眠データ未取得（0時間と断定しない）"
        }

        // 3. 起床後経過時間 (20%, 48時間超は欠損扱い)
        let latestMainSleep = latestMainSleepSession(in: snapshot, upTo: evaluationDate)
        let elapsedHours: Double? = latestMainSleep.flatMap { session in
            let hours = max(0.0, evaluationDate.timeIntervalSince(session.endDate) / 3600.0)
            return hours <= maxWakeElapsedHours ? hours : nil
        }
        let wakeSubScore: Double?
        let wakeDirectionNote: String
        let wakeBaselineText: String
        if let h = elapsedHours, let sub = wakeElapsedScore(hours: h), let latestMainSleep {
            wakeSubScore = sub
            subScores["time_since_wake"] = sub

            let wakeTimeFormatted = latestMainSleep.endDate.formatted(date: .omitted, time: .shortened)
            wakeBaselineText = "起床時刻 \(wakeTimeFormatted)（主睡眠終了）"

            if h > 16.0 {
                wakeDirectionNote = "起床後の経過時間が長く眠気が出やすい時間帯"
                usedReasons.append("主睡眠終了後の起床経過時間が長くなっています")
            } else if h > 12.0 {
                wakeDirectionNote = "起床後12時間を超え徐々に覚醒負荷が上昇"
                usedReasons.append("起床後12時間を超えて経過時間が伸びています")
            } else {
                wakeDirectionNote = "起床後の経過時間は比較的短い範囲"
                usedReasons.append("起床後の経過時間は比較的短い範囲です")
            }
        } else {
            wakeSubScore = nil
            missingItems.append("起床後経過時間")
            wakeBaselineText = "直近48時間以内の主睡眠終了時刻なし"
            wakeDirectionNote = "主睡眠の終了記録がないため算出不可"
        }

        // 4. 睡眠中断時間 (10%, 直近の完了した主睡眠の awake を使用・hasAwakeMeasurement == false は欠損)
        let awakeBaseline = baseline.awakeMinutes
        let hasMeasuredAwake = currentMainSleep?.hasAwakeMeasurement == true
        let currentAwakeMinutes = hasMeasuredAwake ? currentMainSleep?.awakeDurationMinutes : nil
        let awakeSubScore: Double?
        let awakeDirectionNote: String
        if let x = currentAwakeMinutes, let m = awakeBaseline.median, let s = awakeBaseline.scale, awakeBaseline.isUsable {
            let d = (x - m) / s
            let sub = ScoreSufficiencyEvaluator.linearScore(deviation: d)
            awakeSubScore = sub
            subScores["sleep_awake"] = sub
            contributingBaselineStatuses.append(awakeBaseline.status)

            if d >= 0.5 {
                awakeDirectionNote = "個人基準より中断時間が長め"
                usedReasons.append("主睡眠中の中断時間（awake）が個人基準より長めです")
            } else {
                awakeDirectionNote = "ほぼ個人基準の範囲内"
                usedReasons.append("主睡眠中の中断時間（awake）は個人基準の範囲内です")
            }
        } else {
            awakeSubScore = nil
            missingItems.append("睡眠中の中断（awake）")
            if currentMainSleep == nil {
                awakeDirectionNote = "直近の主睡眠データ未記録"
            } else if !hasMeasuredAwake {
                awakeDirectionNote = "睡眠ステージ詳細（awake）未計測（0分とみなさない）"
            } else {
                awakeDirectionNote = "基準値未確立（\(awakeBaseline.effectiveDaysCount)/14日・7日以上で比較）"
            }
        }

        let latestSourceDataDate = [
            recentSleepSubScore != nil ? currentMainSleep?.endDate : nil,
            debt72hSubScore != nil ? latest72hSleepEnd : nil,
            wakeSubScore != nil ? latestMainSleep?.endDate : nil
        ]
        .compactMap { $0 }
        .max()

        let components: [ScoreSufficiencyEvaluator.ComponentInput] = [
            .init(id: "recent_sleep", weightPercent: weightRecentSleep, subScore: recentSleepSubScore),
            .init(id: "sleep_debt_72h", weightPercent: weightSleepDebt72h, subScore: debt72hSubScore),
            .init(id: "time_since_wake", weightPercent: weightTimeSinceWake, subScore: wakeSubScore),
            .init(id: "sleep_awake", weightPercent: weightAwakeDuration, subScore: awakeSubScore)
        ]

        let evaluation = ScoreSufficiencyEvaluator.evaluate(components: components)
        let overallStatus = ScoreSufficiencyEvaluator.determineOverallStatus(
            score: evaluation.score,
            contributingBaselineStatuses: contributingBaselineStatuses,
            primaryBaselineStatuses: [sleepBaseline.status]
        )

        let elements: [MetricElementSample] = [
            MetricElementSample(
                id: "recent_sleep",
                name: "直近の主睡眠時間",
                currentValueText: recentSleep.map { HealthDataProcessor.formatDurationHours($0) } ?? "未記録",
                baselineText: "\(sleepBaseline.formattedBaselineText) / 目標 \(String(format: "%.1f時間", sleepGoalHours))",
                effectiveDays: sleepBaseline.effectiveDaysCount,
                baselineStatus: sleepBaseline.status,
                directionNote: recentSleepDirectionNote,
                isAuxiliary: false,
                isMissing: recentSleepSubScore == nil
            ),
            MetricElementSample(
                id: "sleep_debt_72h",
                name: "直近3日間の睡眠不足（72時間合計）",
                currentValueText: total72h.map { HealthDataProcessor.formatDurationHours($0) } ?? "未取得",
                baselineText: "3日分参考目標 \(HealthDataProcessor.formatDurationHours(target72h))（昼寝含む）",
                effectiveDays: snapshot.sleepAvailableDaysCount,
                baselineStatus: sleepBaseline.status,
                directionNote: debt72hDirectionNote,
                isAuxiliary: false,
                isMissing: debt72hSubScore == nil
            ),
            MetricElementSample(
                id: "time_since_wake",
                name: "起床後の経過時間",
                currentValueText: elapsedHours.map { HealthDataProcessor.formatDurationHours($0) } ?? "不明",
                baselineText: wakeBaselineText,
                effectiveDays: snapshot.sleepAvailableDaysCount,
                baselineStatus: sleepBaseline.status,
                directionNote: wakeDirectionNote,
                isAuxiliary: false,
                isMissing: wakeSubScore == nil
            ),
            MetricElementSample(
                id: "sleep_awake",
                name: "睡眠中の中断（awake）",
                currentValueText: currentAwakeMinutes.map { "\(Int($0.rounded()))分" } ?? "未計測",
                baselineText: awakeBaseline.formattedBaselineText,
                effectiveDays: awakeBaseline.effectiveDaysCount,
                baselineStatus: awakeBaseline.status,
                directionNote: awakeDirectionNote,
                isAuxiliary: false,
                isMissing: awakeSubScore == nil
            )
        ]

        let shortDescription = buildShortDescription(
            score: evaluation.score,
            overallStatus: overallStatus,
            sufficiencyStatus: evaluation.sufficiencyStatus
        )
        let reasonText = buildReasonText(
            score: evaluation.score,
            overallStatus: overallStatus,
            usedReasons: usedReasons,
            missingItems: missingItems
        )

        return SleepinessEstimateResult(
            score: evaluation.score,
            scoreLevel: evaluation.score.map(ScoreLevel.init(score:)),
            overallStatus: overallStatus,
            sufficiencyPercent: evaluation.sufficiencyPercent,
            sufficiencyStatus: evaluation.sufficiencyStatus,
            missingItems: missingItems,
            shortDescription: shortDescription,
            reasonText: reasonText,
            elements: elements,
            subScores: subScores,
            latestSourceDataDate: latestSourceDataDate
        )
    }

    static func wakeElapsedScore(hours h: Double) -> Double? {
        guard h >= 0, h <= maxWakeElapsedHours else { return nil }
        if h <= 12.0 {
            return 10.0 + 1.25 * h
        } else if h <= 16.0 {
            return 25.0 + 6.25 * (h - 12.0)
        } else {
            return ScoreSufficiencyEvaluator.clamp(50.0 + 12.5 * (h - 16.0), min: 50.0, max: 100.0)
        }
    }

    private static func latestMainSleepSession(
        in snapshot: HealthDataSnapshot,
        upTo evaluationDate: Date
    ) -> SleepSession? {
        let fromSessions = snapshot.allSleepSessions
            .filter { $0.isMainSleep && $0.endDate <= evaluationDate }
            .max(by: { $0.endDate < $1.endDate })
        if let fromSessions {
            return fromSessions
        }
        return snapshot.sleepSummariesByDay.values
            .compactMap(\.mainSleep)
            .filter { $0.endDate <= evaluationDate }
            .max(by: { $0.endDate < $1.endDate })
    }

    private static func buildShortDescription(
        score: Int?,
        overallStatus: OverallEvaluationStatus,
        sufficiencyStatus: SufficiencyStatus
    ) -> String {
        guard let score else {
            if overallStatus == .buildingBaseline {
                return "睡眠の個人基準値（7日以上）を作成中のため、スコアを算出していません。"
            }
            return "睡眠記録の不足等により評価材料が足りないため、スコアを算出していません。"
        }
        let suffix = sufficiencyStatus == .partial ? "（一部データ不足あり）" : ""
        switch score {
        case ..<20:
            return "直近の睡眠状況から、眠気リスクは低めの推定です\(suffix)。"
        case 20..<40:
            return "直近の睡眠は概ね保たれており、眠気リスクはやや低めです\(suffix)。"
        case 40..<60:
            return "睡眠状況や覚醒経過時間により、中程度の眠気が出やすい状態です\(suffix)。"
        case 60..<80:
            return "睡眠不足または起床後経過時間により、眠気が出やすい状態です\(suffix)。"
        default:
            return "睡眠不足や長時間の覚醒により、強い眠気に注意が必要な状態です\(suffix)。"
        }
    }

    private static func buildReasonText(
        score: Int?,
        overallStatus: OverallEvaluationStatus,
        usedReasons: [String],
        missingItems: [String]
    ) -> String {
        var sentences: [String] = []
        if score == nil {
            if overallStatus == .buildingBaseline {
                sentences.append("主睡眠時間の個人基準値が7日未満のため、眠気リスクスコアは非表示としています。")
            } else {
                sentences.append("有効な睡眠関連データの充足度が70%未満のため、眠気リスクスコアは算出していません。")
            }
            sentences.append("睡眠データがない場合は睡眠時間0時間と断定せず、未装着・未記録・同期遅延の可能性を考慮しています。")
        } else if !usedReasons.isEmpty {
            sentences.append(usedReasons.joined(separator: "。"))
            sentences.append("眠気の自覚がある場合は推定数値にかかわらず安全確保・休息を優先してください。")
        }

        if !missingItems.isEmpty {
            sentences.append("未取得または基準値未確立のため計算に含めなかった項目：\(missingItems.joined(separator: "、"))（0時間・0分として補完していません）。")
        }
        return sentences.joined(separator: " ")
    }
}
