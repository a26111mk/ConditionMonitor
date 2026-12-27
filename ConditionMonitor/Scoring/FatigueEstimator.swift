import Foundation

enum FatigueEstimator {
    static let weightHRV = 30
    static let weightRestingHeartRate = 25
    static let weightMainSleep = 30
    static let weightActiveEnergy = 15

    private struct ContextSelectionResult {
        let currentValue: Double?
        let matchedBaseline: MetricBaselineSummary
        let contextLabel: String?
        let mismatchReason: String?
        let latestMeasuredAt: Date?
    }

    private static func selectContextMatchedMetric(
        samples: [HealthMetricSample],
        sleepSessions: [SleepSession],
        overallBaseline: MetricBaselineSummary,
        sleepBaseline: MetricBaselineSummary?,
        awakeBaseline: MetricBaselineSummary?,
        representativeValue: ([HealthMetricSample]) -> Double?
    ) -> ContextSelectionResult {
        guard !samples.isEmpty else {
            return ContextSelectionResult(
                currentValue: nil,
                matchedBaseline: overallBaseline,
                contextLabel: nil,
                mismatchReason: nil,
                latestMeasuredAt: nil
            )
        }

        let sleepSamples = samples.filter {
            HealthDataProcessor.measurementContext(for: $0.measuredAt, in: sleepSessions) == .duringSleep
        }
        let awakeSamples = samples.filter {
            HealthDataProcessor.measurementContext(for: $0.measuredAt, in: sleepSessions) == .awake
        }

        // 1. 睡眠中同士で比較できる場合は最優先で比較
        if !sleepSamples.isEmpty,
           let sleepBase = sleepBaseline,
           sleepBase.isUsable,
           let val = representativeValue(sleepSamples) {
            return ContextSelectionResult(
                currentValue: val,
                matchedBaseline: sleepBase,
                contextLabel: "睡眠中データ同士で比較",
                mismatchReason: nil,
                latestMeasuredAt: sleepSamples.max(by: { $0.measuredAt < $1.measuredAt })?.measuredAt
            )
        }

        // 2. 起床中同士で比較できる場合は比較
        if !awakeSamples.isEmpty,
           let awakeBase = awakeBaseline,
           awakeBase.isUsable,
           let val = representativeValue(awakeSamples) {
            return ContextSelectionResult(
                currentValue: val,
                matchedBaseline: awakeBase,
                contextLabel: "起床中データ同士で比較",
                mismatchReason: nil,
                latestMeasuredAt: awakeSamples.max(by: { $0.measuredAt < $1.measuredAt })?.measuredAt
            )
        }

        // 3. 基準値が片方の測定条件のみで成立しているのに、直近24hが反対条件のみの場合は無条件比較を避ける
        let sleepBaseUsable = sleepBaseline?.isUsable == true
        let awakeBaseUsable = awakeBaseline?.isUsable == true
        if sleepBaseUsable && !awakeBaseUsable && sleepSamples.isEmpty && !awakeSamples.isEmpty {
            return ContextSelectionResult(
                currentValue: nil,
                matchedBaseline: sleepBaseline ?? overallBaseline,
                contextLabel: nil,
                mismatchReason: "測定条件が異なるため比較見送り（基準：睡眠中／直近：起床中）",
                latestMeasuredAt: awakeSamples.max(by: { $0.measuredAt < $1.measuredAt })?.measuredAt
            )
        }
        if awakeBaseUsable && !sleepBaseUsable && awakeSamples.isEmpty && !sleepSamples.isEmpty {
            return ContextSelectionResult(
                currentValue: nil,
                matchedBaseline: awakeBaseline ?? overallBaseline,
                contextLabel: nil,
                mismatchReason: "測定条件が異なるため比較見送り（基準：起床中／直近：睡眠中）",
                latestMeasuredAt: sleepSamples.max(by: { $0.measuredAt < $1.measuredAt })?.measuredAt
            )
        }

        // 4. いずれの単独条件も7日未満だが混合14日基準が成立している場合のみ全体基準で比較
        let val = representativeValue(samples)
        return ContextSelectionResult(
            currentValue: val,
            matchedBaseline: overallBaseline,
            contextLabel: val != nil && overallBaseline.isUsable ? "直近24時間データで比較" : nil,
            mismatchReason: nil,
            latestMeasuredAt: samples.max(by: { $0.measuredAt < $1.measuredAt })?.measuredAt
        )
    }

    static func estimate(
        from snapshot: HealthDataSnapshot,
        baseline: PersonalBaselineSummary,
        sleepGoalHours: Double,
        evaluationDate: Date,
        calendar: Calendar = .current
    ) -> FatigueEstimateResult {
        let rollingStart = evaluationDate.addingTimeInterval(-24.0 * 3600.0)
        let rollingEnd = evaluationDate
        let dayMinus1 = calendar.date(byAdding: .day, value: -1, to: baseline.targetDay) ?? baseline.targetDay

        var subScores: [String: Double] = [:]
        var missingItems: [String] = []
        var usedReasons: [String] = []
        var contributingBaselineStatuses: [ElementBaselineStatus] = []

        // 1. HRV (30%, 直近24時間・測定条件考慮)
        let rollingHRVSamples = snapshot.hrvSamples(in: rollingStart, to: rollingEnd)
        let hrvSelection = selectContextMatchedMetric(
            samples: rollingHRVSamples,
            sleepSessions: snapshot.allSleepSessions,
            overallBaseline: baseline.hrv,
            sleepBaseline: baseline.hrvSleepContext,
            awakeBaseline: baseline.hrvAwakeContext,
            representativeValue: { HealthDataProcessor.median($0.map(\.value)) }
        )
        let currentHRV = hrvSelection.currentValue
        let hrvBaseline = hrvSelection.matchedBaseline
        let hrvSubScore: Double?
        let hrvDirectionNote: String
        if let x = currentHRV, let m = hrvBaseline.median, let s = hrvBaseline.scale, hrvBaseline.isUsable {
            let d = (m - x) / s
            let sub = ScoreSufficiencyEvaluator.linearScore(deviation: d)
            hrvSubScore = sub
            subScores["hrv"] = sub
            contributingBaselineStatuses.append(hrvBaseline.status)

            let contextSuffix = hrvSelection.contextLabel.map { "（\($0)）" } ?? ""
            if d >= 0.5 {
                hrvDirectionNote = "個人基準より低め（負荷・回復不足傾向）\(contextSuffix)"
                usedReasons.append("HRV（SDNN）が個人基準より低い傾向")
            } else if d <= -0.5 {
                hrvDirectionNote = "個人基準より高め（回復良好傾向）\(contextSuffix)"
                usedReasons.append("HRV（SDNN）が個人基準より良好")
            } else {
                hrvDirectionNote = "ほぼ個人基準の範囲内\(contextSuffix)"
                usedReasons.append("HRV（SDNN）は個人基準付近")
            }
        } else {
            hrvSubScore = nil
            missingItems.append("心拍変動（HRV）")
            if let mismatch = hrvSelection.mismatchReason {
                hrvDirectionNote = mismatch
            } else if currentHRV == nil {
                hrvDirectionNote = hrvBaseline.isUsable ? "直近24時間データ未記録" : "直近24時間データ未記録・基準値未確立"
            } else {
                hrvDirectionNote = "基準値未確立（\(hrvBaseline.effectiveDaysCount)/14日・7日以上で比較）"
            }
        }

        // 2. 安静時心拍数 (25%, 直近24時間・測定条件＋Watch優先考慮)
        let rollingRHRSamples = snapshot.restingHeartRateSamples(in: rollingStart, to: rollingEnd)
        let rhrSelection = selectContextMatchedMetric(
            samples: rollingRHRSamples,
            sleepSessions: snapshot.allSleepSessions,
            overallBaseline: baseline.restingHeartRate,
            sleepBaseline: baseline.restingHeartRateSleepContext,
            awakeBaseline: baseline.restingHeartRateAwakeContext,
            representativeValue: { PersonalBaselineCalculator.restingHeartRateRepresentative(from: $0) }
        )
        let currentRHR = rhrSelection.currentValue
        let rhrBaseline = rhrSelection.matchedBaseline
        let rhrSubScore: Double?
        let rhrDirectionNote: String
        if let x = currentRHR, let m = rhrBaseline.median, let s = rhrBaseline.scale, rhrBaseline.isUsable {
            let d = (x - m) / s
            let sub = ScoreSufficiencyEvaluator.linearScore(deviation: d)
            rhrSubScore = sub
            subScores["rhr"] = sub
            contributingBaselineStatuses.append(rhrBaseline.status)

            let contextSuffix = rhrSelection.contextLabel.map { "（\($0)）" } ?? ""
            if d >= 0.5 {
                rhrDirectionNote = "個人基準より高め（負荷傾向）\(contextSuffix)"
                usedReasons.append("安静時心拍数が個人基準より高め")
            } else if d <= -0.5 {
                rhrDirectionNote = "個人基準より低め（落ち着き傾向）\(contextSuffix)"
                usedReasons.append("安静時心拍数は個人基準より低め")
            } else {
                rhrDirectionNote = "ほぼ個人基準の範囲内\(contextSuffix)"
                usedReasons.append("安静時心拍数はほぼ個人基準の範囲内")
            }
        } else {
            rhrSubScore = nil
            missingItems.append("安静時心拍数")
            if let mismatch = rhrSelection.mismatchReason {
                rhrDirectionNote = mismatch
            } else if currentRHR == nil {
                rhrDirectionNote = rhrBaseline.isUsable ? "直近24時間データ未記録" : "直近24時間データ未記録・基準値未確立"
            } else {
                rhrDirectionNote = "基準値未確立（\(rhrBaseline.effectiveDaysCount)/14日・7日以上で比較）"
            }
        }

        // 3. 主睡眠時間 (30%, 直近の完了した主睡眠)
        let currentSleepSession = HealthDataProcessor.latestCompletedMainSleep(
            in: snapshot,
            upTo: evaluationDate,
            cycleBoundary: baseline.sleepCycleBoundary
        )
        let currentSleep = currentSleepSession?.sleepDurationHours
        let sleepBaseline = baseline.mainSleep
        let sleepSubScore: Double?
        let sleepDirectionNote: String
        if let x = currentSleep, let m = sleepBaseline.median, let s = sleepBaseline.scale, sleepBaseline.isUsable {
            let dBase = (m - x) / s
            let dGoal = (sleepGoalHours - x) / 1.0
            let dSleep = 0.7 * dBase + 0.3 * dGoal
            let sub = ScoreSufficiencyEvaluator.linearScore(deviation: dSleep)
            sleepSubScore = sub
            subScores["sleep"] = sub
            contributingBaselineStatuses.append(sleepBaseline.status)

            if x < m - 0.35 && x < sleepGoalHours - 0.35 {
                sleepDirectionNote = "個人基準・睡眠目標より短め"
                usedReasons.append("主睡眠時間が個人基準と睡眠目標より短め")
            } else if x < m - 0.35 {
                sleepDirectionNote = "個人基準より短め"
                usedReasons.append("主睡眠時間が個人基準より短め")
            } else if x < sleepGoalHours - 0.35 {
                sleepDirectionNote = "睡眠目標より短め"
                usedReasons.append("主睡眠時間が睡眠目標より短め")
            } else if x > m + 0.35 {
                sleepDirectionNote = "個人基準より長め"
                usedReasons.append("主睡眠時間が個人基準より十分")
            } else {
                sleepDirectionNote = "個人基準・睡眠目標に近い水準"
                usedReasons.append("主睡眠時間は個人基準・目標に近い水準")
            }
        } else {
            sleepSubScore = nil
            missingItems.append("主睡眠時間")
            if currentSleep == nil {
                sleepDirectionNote = "直近の主睡眠データ未記録（0時間と断定しない）"
            } else {
                sleepDirectionNote = "基準値未確立（\(sleepBaseline.effectiveDaysCount)/14日・7日以上で比較）"
            }
        }

        // 4. 活動エネルギー (15%, 直近24時間累積値または完了済み比較日・補助指標)
        // Stage 11: 軽微な増加 (0 < d < 0.5, すなわち 0.5 × S_act 未満) は中立扱い（実効偏差 0 -> sub = 15.0）として疲労度に反映しない。
        // また、活動量が少ない日 (d <= 0) でも疲労が少ないとは判断しない（sub = 15.0 下限）。
        let currentActivity: Double?
        let activityLabelSuffix: String
        let latestActivityDate: Date?
        if baseline.usesRollingActiveEnergyBaseline {
            currentActivity = snapshot.rollingActiveEnergy(from: rollingStart, to: rollingEnd)
            activityLabelSuffix = "直近24時間"
            latestActivityDate = snapshot.hourlyActiveEnergyBuckets
                .filter { $0.kilocalories != nil && $0.endDate > rollingStart && $0.startDate < rollingEnd }
                .map { min($0.endDate, rollingEnd) }
                .max()
        } else {
            currentActivity = snapshot.activeEnergyByDay[dayMinus1]?.totalKilocalories
            activityLabelSuffix = "前日"
            latestActivityDate = currentActivity != nil ? dayMinus1 : nil
        }
        let actBaseline = baseline.activeEnergy
        let actSubScore: Double?
        let actDirectionNote: String
        if let x = currentActivity, let m = actBaseline.median, let s = actBaseline.scale, actBaseline.isUsable {
            let rawDeviation = (x - m) / s
            let effectiveDeviation = rawDeviation >= 0.5 ? rawDeviation : 0.0
            let sub = ScoreSufficiencyEvaluator.clamp(15.0 + 22.0 * effectiveDeviation, min: 15.0, max: 85.0)
            actSubScore = sub
            subScores["activity"] = sub
            contributingBaselineStatuses.append(actBaseline.status)

            if rawDeviation >= 1.5 {
                actDirectionNote = "\(activityLabelSuffix)の身体活動負荷が大幅に高め（補助指標・単独で疲労を断定しない）"
                usedReasons.append("\(activityLabelSuffix)の活動エネルギーが通常より大幅に高め（補助指標として加味）")
            } else if rawDeviation >= 0.5 {
                actDirectionNote = "\(activityLabelSuffix)の身体活動負荷が明確に高め（補助指標・単独で疲労を断定しない）"
                usedReasons.append("\(activityLabelSuffix)の活動エネルギーが通常より明確に高め（補助指標として加味）")
            } else if rawDeviation > 0.0 {
                actDirectionNote = "\(activityLabelSuffix)の活動量は通常範囲内（軽微な増加は中立扱い・疲労として評価しない）"
                usedReasons.append("\(activityLabelSuffix)の活動エネルギーは通常範囲内（軽微な増加は無視）")
            } else {
                actDirectionNote = "\(activityLabelSuffix)の活動量は通常範囲内以下（低負荷は疲労軽減扱いしない）"
                usedReasons.append("\(activityLabelSuffix)の活動エネルギーは通常範囲内以下")
            }
        } else {
            actSubScore = nil
            missingItems.append("活動エネルギー（\(activityLabelSuffix)）")
            if currentActivity == nil {
                actDirectionNote = actBaseline.isUsable ? "\(activityLabelSuffix)データ未記録" : "\(activityLabelSuffix)データ未記録・基準値未確立"
            } else {
                actDirectionNote = "基準値未確立（\(actBaseline.effectiveDaysCount)/14日・7日以上で比較）"
            }
        }

        let latestSourceDataDate = [
            hrvSubScore != nil ? hrvSelection.latestMeasuredAt : nil,
            rhrSubScore != nil ? rhrSelection.latestMeasuredAt : nil,
            sleepSubScore != nil ? currentSleepSession?.endDate : nil,
            actSubScore != nil ? latestActivityDate : nil
        ]
        .compactMap { $0 }
        .max()

        let hasPrimaryMetric = (hrvSubScore != nil) || (rhrSubScore != nil) || (sleepSubScore != nil)
        let components: [ScoreSufficiencyEvaluator.ComponentInput] = [
            .init(id: "hrv", weightPercent: weightHRV, subScore: hrvSubScore),
            .init(id: "rhr", weightPercent: weightRestingHeartRate, subScore: rhrSubScore),
            .init(id: "sleep", weightPercent: weightMainSleep, subScore: sleepSubScore),
            .init(id: "activity", weightPercent: weightActiveEnergy, subScore: actSubScore)
        ]

        let evaluation = ScoreSufficiencyEvaluator.evaluate(
            components: components,
            hasRequiredPrimaryMetric: hasPrimaryMetric
        )

        let overallStatus = ScoreSufficiencyEvaluator.determineOverallStatus(
            score: evaluation.score,
            contributingBaselineStatuses: contributingBaselineStatuses,
            primaryBaselineStatuses: [hrvBaseline.status, rhrBaseline.status, sleepBaseline.status]
        )

        let elements: [MetricElementSample] = [
            MetricElementSample(
                id: "hrv",
                name: "心拍変動（HRV / SDNN）",
                currentValueText: currentHRV.map { String(format: "%.1f ms", $0) } ?? "未記録",
                baselineText: hrvBaseline.formattedBaselineText,
                effectiveDays: hrvBaseline.effectiveDaysCount,
                baselineStatus: hrvBaseline.status,
                directionNote: hrvDirectionNote,
                isAuxiliary: false,
                isMissing: hrvSubScore == nil
            ),
            MetricElementSample(
                id: "rhr",
                name: "安静時心拍数",
                currentValueText: currentRHR.map { String(format: "%.0f bpm", $0) } ?? "未記録",
                baselineText: rhrBaseline.formattedBaselineText,
                effectiveDays: rhrBaseline.effectiveDaysCount,
                baselineStatus: rhrBaseline.status,
                directionNote: rhrDirectionNote,
                isAuxiliary: false,
                isMissing: rhrSubScore == nil
            ),
            MetricElementSample(
                id: "sleep",
                name: "主睡眠時間",
                currentValueText: currentSleep.map { HealthDataProcessor.formatDurationHours($0) } ?? "未記録",
                baselineText: "\(sleepBaseline.formattedBaselineText)（目標 \(String(format: "%.1f時間", sleepGoalHours))）",
                effectiveDays: sleepBaseline.effectiveDaysCount,
                baselineStatus: sleepBaseline.status,
                directionNote: sleepDirectionNote,
                isAuxiliary: false,
                isMissing: sleepSubScore == nil
            ),
            MetricElementSample(
                id: "activity",
                name: "活動エネルギー（身体活動負荷の補助指標）",
                currentValueText: currentActivity.map { String(format: "%.0f kcal（%@）", $0, activityLabelSuffix) } ?? "未記録",
                baselineText: actBaseline.formattedBaselineText,
                effectiveDays: actBaseline.effectiveDaysCount,
                baselineStatus: actBaseline.status,
                directionNote: actDirectionNote,
                isAuxiliary: true,
                isMissing: actSubScore == nil
            )
        ]

        let shortDescription = buildShortDescription(
            score: evaluation.score,
            overallStatus: overallStatus,
            sufficiencyStatus: evaluation.sufficiencyStatus,
            missingItems: missingItems
        )
        let reasonText = buildReasonText(
            score: evaluation.score,
            overallStatus: overallStatus,
            usedReasons: usedReasons,
            missingItems: missingItems,
            subScores: subScores
        )

        return FatigueEstimateResult(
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

    private static func buildShortDescription(
        score: Int?,
        overallStatus: OverallEvaluationStatus,
        sufficiencyStatus: SufficiencyStatus,
        missingItems: [String]
    ) -> String {
        guard let score else {
            if overallStatus == .buildingBaseline {
                return "個人基準値（7日以上のデータ）を作成中のため、スコアを算出していません。"
            }
            return "当日または直近の評価材料が不足しているため、スコアを算出していません。"
        }
        let suffix = sufficiencyStatus == .partial ? "（一部データ不足あり）" : ""
        switch score {
        case ..<20:
            return "身体的負荷・回復指標はおおむね良好な状態です\(suffix)。"
        case 20..<40:
            return "個人基準の範囲内で落ち着いた状態です\(suffix)。"
        case 40..<60:
            return "個人基準と比較してやや負荷がかかっている傾向です\(suffix)。"
        case 60..<80:
            return "回復指標の低下または負荷の上昇傾向が見られます\(suffix)。"
        default:
            return "複数の指標で疲労・負荷が高めの傾向を示しています\(suffix)。"
        }
    }

    private static func buildReasonText(
        score: Int?,
        overallStatus: OverallEvaluationStatus,
        usedReasons: [String],
        missingItems: [String],
        subScores: [String: Double]
    ) -> String {
        var sentences: [String] = []
        if score == nil {
            if overallStatus == .buildingBaseline {
                sentences.append("個人基準値が確立している主要指標が不足しているため、潜在的疲労度スコアは非表示としています。")
            } else {
                sentences.append("有効な評価材料の充足度が70%未満のため、潜在的疲労度スコアは算出していません。")
            }
        } else if !usedReasons.isEmpty {
            sentences.append("算出に使用した要素では、\(usedReasons.joined(separator: "、"))が確認されました。")
        }

        if let actScore = subScores["activity"], actScore > 25,
           (subScores["hrv"] ?? 0) <= 39,
           (subScores["rhr"] ?? 0) <= 39,
           (subScores["sleep"] ?? 0) <= 39 {
            sentences.append("身体活動負荷は通常より高めですが、睡眠や心拍系指標に大きな悪化は見られません。")
        }

        if !missingItems.isEmpty {
            sentences.append("未取得または基準値未確立のため計算に含めなかった項目：\(missingItems.joined(separator: "、"))（欠損を0点として補完していません）。")
        }
        return sentences.joined(separator: " ")
    }
}
