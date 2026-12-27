import Foundation

enum BaselineMetricKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case hrv
    case restingHeartRate
    case mainSleep
    case activeEnergy
    case awakeMinutes

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .hrv:
            return "心拍変動（HRV / SDNN）"
        case .restingHeartRate:
            return "安静時心拍数"
        case .mainSleep:
            return "主睡眠時間"
        case .activeEnergy:
            return "活動エネルギー"
        case .awakeMinutes:
            return "睡眠中断時間（awake）"
        }
    }

    var unitSymbol: String {
        switch self {
        case .hrv:
            return "ms"
        case .restingHeartRate:
            return "bpm"
        case .mainSleep:
            return "時間"
        case .activeEnergy:
            return "kcal"
        case .awakeMinutes:
            return "分"
        }
    }

    var minimumScaleFloorDescription: String {
        switch self {
        case .hrv:
            return "5.0 ms"
        case .restingHeartRate:
            return "2.0 bpm"
        case .mainSleep:
            return "0.5時間"
        case .activeEnergy:
            return "max(80.0 kcal, 0.15 × 中央値)"
        case .awakeMinutes:
            return "5.0分"
        }
    }
}

struct MetricBaselineSummary: Identifiable, Hashable, Sendable {
    var id: BaselineMetricKind { kind }
    let kind: BaselineMetricKind
    let effectiveDaysCount: Int
    let totalWindowDays: Int
    let status: ElementBaselineStatus
    let median: Double?
    let mad: Double?
    let scale: Double?
    let sigmaMin: Double?

    var isUsable: Bool {
        effectiveDaysCount >= 7 && median != nil && scale != nil
    }

    var formattedMedianText: String {
        guard isUsable, let median else { return "未確立（7日未満）" }
        switch kind {
        case .hrv:
            return String(format: "%.1f ms", median)
        case .restingHeartRate:
            return String(format: "%.0f bpm", median)
        case .mainSleep:
            return HealthDataProcessor.formatDurationHours(median)
        case .activeEnergy:
            return String(format: "%.0f kcal", median)
        case .awakeMinutes:
            return String(format: "%.0f分", median)
        }
    }

    var formattedMADText: String {
        guard isUsable, let mad else { return "—" }
        switch kind {
        case .hrv:
            return String(format: "%.1f ms", mad)
        case .restingHeartRate:
            return String(format: "%.1f bpm", mad)
        case .mainSleep:
            return "\(Int((mad * 60).rounded()))分"
        case .activeEnergy:
            return String(format: "%.0f kcal", mad)
        case .awakeMinutes:
            return String(format: "%.1f分", mad)
        }
    }

    var formattedBaselineText: String {
        guard isUsable, let median, let mad else {
            return "基準値未確立（\(effectiveDaysCount)/14日・7日以上で算出）"
        }
        switch kind {
        case .hrv:
            return String(format: "基準中央値 %.1f ms（MAD %.1f ms）", median, mad)
        case .restingHeartRate:
            return String(format: "基準中央値 %.0f bpm（MAD %.1f bpm）", median, mad)
        case .mainSleep:
            return "基準中央値 \(HealthDataProcessor.formatDurationHours(median))（MAD \(Int((mad * 60).rounded()))分）"
        case .activeEnergy:
            return String(format: "基準中央値 %.0f kcal（MAD %.0f kcal）", median, mad)
        case .awakeMinutes:
            return String(format: "基準中央値 %.0f分（MAD %.1f分）", median, mad)
        }
    }
}

struct PersonalBaselineSummary: Hashable, Sendable {
    let targetDay: Date
    let baselineWindowDays: [Date]
    let hrv: MetricBaselineSummary
    let restingHeartRate: MetricBaselineSummary
    let mainSleep: MetricBaselineSummary
    let activeEnergy: MetricBaselineSummary
    let awakeMinutes: MetricBaselineSummary
    let hrvSleepContext: MetricBaselineSummary?
    let hrvAwakeContext: MetricBaselineSummary?
    let restingHeartRateSleepContext: MetricBaselineSummary?
    let restingHeartRateAwakeContext: MetricBaselineSummary?
    let sleepCycleBoundary: SleepCycleBoundaryResult?
    let usesRollingActiveEnergyBaseline: Bool

    init(
        targetDay: Date,
        baselineWindowDays: [Date],
        hrv: MetricBaselineSummary,
        restingHeartRate: MetricBaselineSummary,
        mainSleep: MetricBaselineSummary,
        activeEnergy: MetricBaselineSummary,
        awakeMinutes: MetricBaselineSummary,
        hrvSleepContext: MetricBaselineSummary? = nil,
        hrvAwakeContext: MetricBaselineSummary? = nil,
        restingHeartRateSleepContext: MetricBaselineSummary? = nil,
        restingHeartRateAwakeContext: MetricBaselineSummary? = nil,
        sleepCycleBoundary: SleepCycleBoundaryResult? = nil,
        usesRollingActiveEnergyBaseline: Bool = false
    ) {
        self.targetDay = targetDay
        self.baselineWindowDays = baselineWindowDays
        self.hrv = hrv
        self.restingHeartRate = restingHeartRate
        self.mainSleep = mainSleep
        self.activeEnergy = activeEnergy
        self.awakeMinutes = awakeMinutes
        self.hrvSleepContext = hrvSleepContext
        self.hrvAwakeContext = hrvAwakeContext
        self.restingHeartRateSleepContext = restingHeartRateSleepContext
        self.restingHeartRateAwakeContext = restingHeartRateAwakeContext
        self.sleepCycleBoundary = sleepCycleBoundary
        self.usesRollingActiveEnergyBaseline = usesRollingActiveEnergyBaseline
    }

    var allMetrics: [MetricBaselineSummary] {
        [hrv, restingHeartRate, mainSleep, activeEnergy, awakeMinutes]
    }

    var summaryDescription: String {
        let establishedCount = allMetrics.filter { $0.status == .established }.count
        let usableCount = allMetrics.filter(\.isUsable).count
        return "確立済み \(establishedCount)/\(allMetrics.count)項目（暫定含む利用可能 \(usableCount)/\(allMetrics.count)項目）"
    }

    static func empty(targetDay: Date, calendar: Calendar = .current) -> PersonalBaselineSummary {
        let windowDays = HealthDataProcessor.baselineDayWindow(referenceDate: targetDay, days: 14, calendar: calendar)
        func emptyMetric(_ kind: BaselineMetricKind) -> MetricBaselineSummary {
            MetricBaselineSummary(
                kind: kind,
                effectiveDaysCount: 0,
                totalWindowDays: 14,
                status: .unestablished,
                median: nil,
                mad: nil,
                scale: nil,
                sigmaMin: nil
            )
        }
        return PersonalBaselineSummary(
            targetDay: targetDay,
            baselineWindowDays: windowDays,
            hrv: emptyMetric(.hrv),
            restingHeartRate: emptyMetric(.restingHeartRate),
            mainSleep: emptyMetric(.mainSleep),
            activeEnergy: emptyMetric(.activeEnergy),
            awakeMinutes: emptyMetric(.awakeMinutes)
        )
    }
}

struct FatigueEstimateResult: Hashable, Sendable {
    let score: Int?
    let scoreLevel: ScoreLevel?
    let overallStatus: OverallEvaluationStatus
    let sufficiencyPercent: Int
    let sufficiencyStatus: SufficiencyStatus
    let missingItems: [String]
    let shortDescription: String
    let reasonText: String
    let elements: [MetricElementSample]
    let subScores: [String: Double]
    let latestSourceDataDate: Date?

    init(
        score: Int?,
        scoreLevel: ScoreLevel?,
        overallStatus: OverallEvaluationStatus,
        sufficiencyPercent: Int,
        sufficiencyStatus: SufficiencyStatus,
        missingItems: [String],
        shortDescription: String,
        reasonText: String,
        elements: [MetricElementSample],
        subScores: [String: Double],
        latestSourceDataDate: Date? = nil
    ) {
        self.score = score
        self.scoreLevel = scoreLevel
        self.overallStatus = overallStatus
        self.sufficiencyPercent = sufficiencyPercent
        self.sufficiencyStatus = sufficiencyStatus
        self.missingItems = missingItems
        self.shortDescription = shortDescription
        self.reasonText = reasonText
        self.elements = elements
        self.subScores = subScores
        self.latestSourceDataDate = latestSourceDataDate
    }
}

struct SleepinessEstimateResult: Hashable, Sendable {
    let score: Int?
    let scoreLevel: ScoreLevel?
    let overallStatus: OverallEvaluationStatus
    let sufficiencyPercent: Int
    let sufficiencyStatus: SufficiencyStatus
    let missingItems: [String]
    let shortDescription: String
    let reasonText: String
    let elements: [MetricElementSample]
    let subScores: [String: Double]
    let latestSourceDataDate: Date?

    init(
        score: Int?,
        scoreLevel: ScoreLevel?,
        overallStatus: OverallEvaluationStatus,
        sufficiencyPercent: Int,
        sufficiencyStatus: SufficiencyStatus,
        missingItems: [String],
        shortDescription: String,
        reasonText: String,
        elements: [MetricElementSample],
        subScores: [String: Double],
        latestSourceDataDate: Date? = nil
    ) {
        self.score = score
        self.scoreLevel = scoreLevel
        self.overallStatus = overallStatus
        self.sufficiencyPercent = sufficiencyPercent
        self.sufficiencyStatus = sufficiencyStatus
        self.missingItems = missingItems
        self.shortDescription = shortDescription
        self.reasonText = reasonText
        self.elements = elements
        self.subScores = subScores
        self.latestSourceDataDate = latestSourceDataDate
    }
}

enum RecentTrendMetricDirection: String, Hashable, Sendable {
    case worsening = "悪化傾向"
    case improving = "改善傾向"
    case neutral = "大きな変化なし"
    case insufficient = "判定不能"
}

struct RecentTrendMetricBreakdown: Identifiable, Hashable, Sendable {
    let id: String
    let metricName: String
    let direction: RecentTrendMetricDirection
    let validDaysIn7DayWindow: Int
    let recentDaysCount: Int
    let earlyMeanDeviation: Double?
    let recentMeanDeviation: Double?
    let note: String
}

struct RecentFatigueTrendResult: Hashable, Sendable {
    let status: RecentFatigueTrendStatus
    let reasonText: String
    let evaluablePrimaryMetricsCount: Int
    let metricBreakdowns: [RecentTrendMetricBreakdown]
    let hasAutonomicConflict: Bool

    static func indeterminate(
        reasonText: String = "直近7日間の評価材料が不足しているため判定できません。",
        evaluablePrimaryMetricsCount: Int = 0,
        metricBreakdowns: [RecentTrendMetricBreakdown] = []
    ) -> RecentFatigueTrendResult {
        RecentFatigueTrendResult(
            status: .indeterminate,
            reasonText: reasonText,
            evaluablePrimaryMetricsCount: evaluablePrimaryMetricsCount,
            metricBreakdowns: metricBreakdowns,
            hasAutonomicConflict: false
        )
    }

    var asSnapshot: RecentFatigueTrendSnapshot {
        RecentFatigueTrendSnapshot(
            status: status,
            reasonText: reasonText,
            evaluablePrimaryMetricsCount: evaluablePrimaryMetricsCount,
            evaluatedWindowDays: 7,
            isProvisionalSpecification: true
        )
    }
}

struct ConditionEvaluationResult: Hashable, Sendable {
    let evaluatedAt: Date
    let targetDate: Date
    let sleepGoalHours: Double
    let healthKitFetchedAt: Date?
    let latestSourceDataDate: Date?
    let sleepCycleBoundary: SleepCycleBoundaryResult?
    let baseline: PersonalBaselineSummary
    let fatigue: FatigueEstimateResult
    let sleepiness: SleepinessEstimateResult
    let recentTrend: RecentFatigueTrendResult
    let dataSummary: String

    init(
        evaluatedAt: Date,
        targetDate: Date,
        sleepGoalHours: Double,
        healthKitFetchedAt: Date?,
        latestSourceDataDate: Date? = nil,
        sleepCycleBoundary: SleepCycleBoundaryResult? = nil,
        baseline: PersonalBaselineSummary,
        fatigue: FatigueEstimateResult,
        sleepiness: SleepinessEstimateResult,
        recentTrend: RecentFatigueTrendResult,
        dataSummary: String
    ) {
        self.evaluatedAt = evaluatedAt
        self.targetDate = targetDate
        self.sleepGoalHours = sleepGoalHours
        self.healthKitFetchedAt = healthKitFetchedAt
        self.latestSourceDataDate = latestSourceDataDate
        self.sleepCycleBoundary = sleepCycleBoundary
        self.baseline = baseline
        self.fatigue = fatigue
        self.sleepiness = sleepiness
        self.recentTrend = recentTrend
        self.dataSummary = dataSummary
    }
}
