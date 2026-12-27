import Foundation

enum AppTab: String, CaseIterable, Hashable, Sendable {
    case condition
    case history
    case settings
}

enum DisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case business = "BUSINESS"
    case casual = "CASUAL"

    var id: String { rawValue }

    var label: String { rawValue }
}

enum MetricKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case fatigue
    case sleepiness

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fatigue:
            return "潜在的疲労度"
        case .sleepiness:
            return "眠気リスク"
        }
    }

    var subtitle: String {
        switch self {
        case .fatigue:
            return "身体的負荷・回復状況の推定"
        case .sleepiness:
            return "眠気による注意・集中への影響推定"
        }
    }
}

enum ScoreLevel: String, Hashable, Sendable {
    case low = "低い"
    case slightlyLow = "やや低い"
    case moderate = "中程度"
    case high = "高い"
    case veryHigh = "非常に高い"

    nonisolated init(score: Int) {
        switch score {
        case ..<20:
            self = .low
        case 20..<40:
            self = .slightlyLow
        case 40..<60:
            self = .moderate
        case 60..<80:
            self = .high
        default:
            self = .veryHigh
        }
    }
}

enum ConditionBand: String, CaseIterable, Hashable, Sendable {
    case low
    case medium
    case high
    case insufficient

    init(score: Int?) {
        guard let score else {
            self = .insufficient
            return
        }
        switch score {
        case ..<40:
            self = .low
        case 40..<60:
            self = .medium
        default:
            self = .high
        }
    }
}

enum SufficiencyStatus: String, Hashable, Sendable {
    case sufficient = "十分"
    case partial = "一部不足"
    case insufficient = "評価材料不足"

    init(percent: Int) {
        switch percent {
        case 85...:
            self = .sufficient
        case 70..<85:
            self = .partial
        default:
            self = .insufficient
        }
    }
}

enum OverallEvaluationStatus: String, Hashable, Sendable {
    case normal = "通常評価"
    case provisional = "暫定評価"
    case buildingBaseline = "基準値作成中"

    var displayLabel: String {
        switch self {
        case .normal:
            return "通常評価"
        case .provisional:
            return "暫定評価（基準値作成中）"
        case .buildingBaseline:
            return "基準値作成中"
        }
    }
}

enum ElementBaselineStatus: String, Hashable, Sendable {
    case established = "確立済み"
    case provisional = "暫定"
    case unestablished = "未確立"
}

enum CorrectionChoice: String, CaseIterable, Identifiable, Hashable, Sendable {
    case moreSevere
    case roughlyAccurate
    case lessSevere

    var id: String { rawValue }

    func label(for kind: MetricKind) -> String {
        switch (kind, self) {
        case (.fatigue, .moreSevere):
            return "実際はもっと疲れている"
        case (.fatigue, .roughlyAccurate):
            return "おおむね合っている"
        case (.fatigue, .lessSevere):
            return "実際はもっと元気"
        case (.sleepiness, .moreSevere):
            return "実際はもっと眠い"
        case (.sleepiness, .roughlyAccurate):
            return "おおむね合っている"
        case (.sleepiness, .lessSevere):
            return "実際はそれほど眠くない"
        }
    }
}

struct MetricElementSample: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let currentValueText: String
    let baselineText: String
    let effectiveDays: Int
    let baselineStatus: ElementBaselineStatus
    let directionNote: String
    let isAuxiliary: Bool
    let isMissing: Bool
}

struct DailyScorePoint: Identifiable, Hashable, Sendable {
    let id: Date
    let date: Date
    let shortLabel: String
    let fatigueScore: Int?
    let sleepinessScore: Int?
    let dataSummary: String
    let note: String?
    var evaluationCount: Int = 0
    var latestEvaluatedAt: Date? = nil
}

struct MetricSnapshot: Identifiable, Hashable, Sendable {
    var id: MetricKind { kind }
    let kind: MetricKind
    let score: Int?
    let overallStatus: OverallEvaluationStatus
    let sufficiencyPercent: Int
    let missingItems: [String]
    let shortDescription: String
    let reasonText: String
    let elements: [MetricElementSample]
    let weeklySeries: [DailyScorePoint]
    let freshnessState: ScoreFreshnessState
    let displayStatus: ConditionDisplayStatus
    let evaluatedAt: Date?
    let latestSourceDataDate: Date?
    let retainedReference: RetainedReferenceScore?

    init(
        kind: MetricKind,
        score: Int?,
        overallStatus: OverallEvaluationStatus,
        sufficiencyPercent: Int,
        missingItems: [String],
        shortDescription: String,
        reasonText: String,
        elements: [MetricElementSample],
        weeklySeries: [DailyScorePoint],
        freshnessState: ScoreFreshnessState? = nil,
        displayStatus: ConditionDisplayStatus? = nil,
        evaluatedAt: Date? = nil,
        latestSourceDataDate: Date? = nil,
        retainedReference: RetainedReferenceScore? = nil
    ) {
        self.kind = kind
        self.score = score
        self.overallStatus = overallStatus
        self.sufficiencyPercent = sufficiencyPercent
        self.missingItems = missingItems
        self.shortDescription = shortDescription
        self.reasonText = reasonText
        self.elements = elements
        self.weeklySeries = weeklySeries

        let resolvedFreshness: ScoreFreshnessState = freshnessState ?? (score != nil ? .latest : .insufficient)
        self.freshnessState = resolvedFreshness

        if let displayStatus {
            self.displayStatus = displayStatus
        } else if score != nil {
            self.displayStatus = (overallStatus == .provisional) ? .provisional : .latest
        } else if resolvedFreshness == .reference {
            self.displayStatus = .reference
        } else if overallStatus == .buildingBaseline {
            self.displayStatus = .buildingBaseline
        } else {
            self.displayStatus = .insufficient
        }

        self.evaluatedAt = evaluatedAt
        self.latestSourceDataDate = latestSourceDataDate
        self.retainedReference = retainedReference
    }

    var scoreLevel: ScoreLevel? {
        guard let score else { return nil }
        return ScoreLevel(score: score)
    }

    var sufficiencyStatus: SufficiencyStatus {
        SufficiencyStatus(percent: sufficiencyPercent)
    }

    func resolvedFreshnessState(relativeTo now: Date = .now, hasFreshEvaluationResult: Bool) -> ScoreFreshnessState {
        if score != nil && freshnessState == .latest && hasFreshEvaluationResult {
            return .latest
        }
        guard let retainedReference else {
            return .insufficient
        }
        return retainedReference.isExpired(relativeTo: now) ? .expired : .reference
    }

    func resolvedDisplayStatus(
        relativeTo now: Date = .now,
        hasFreshEvaluationResult: Bool,
        isHealthKitAvailable: Bool,
        hasRequestedHealthKitAuthorization: Bool,
        isLoadingHealthKit: Bool,
        hasAnyFetchedSample: Bool,
        hasFetchError: Bool,
        lastHealthKitFetchDate: Date?
    ) -> ConditionDisplayStatus {
        let resolvedFreshness = resolvedFreshnessState(
            relativeTo: now,
            hasFreshEvaluationResult: hasFreshEvaluationResult
        )
        return ScoreFreshnessEvaluator.resolveDisplayStatus(
            kind: kind,
            currentScore: hasFreshEvaluationResult ? score : nil,
            overallStatus: overallStatus,
            freshnessState: resolvedFreshness,
            isHealthKitAvailable: isHealthKitAvailable,
            hasRequestedHealthKitAuthorization: hasRequestedHealthKitAuthorization,
            isLoadingHealthKit: isLoadingHealthKit,
            hasAnyFetchedSample: hasAnyFetchedSample,
            hasFetchError: hasFetchError,
            lastHealthKitFetchDate: lastHealthKitFetchDate
        )
    }

    func withFreshnessUpdate(
        score: Int?,
        freshnessState: ScoreFreshnessState,
        displayStatus: ConditionDisplayStatus,
        retainedReference: RetainedReferenceScore?
    ) -> MetricSnapshot {
        MetricSnapshot(
            kind: kind,
            score: score,
            overallStatus: overallStatus,
            sufficiencyPercent: sufficiencyPercent,
            missingItems: missingItems,
            shortDescription: shortDescription,
            reasonText: reasonText,
            elements: elements,
            weeklySeries: weeklySeries,
            freshnessState: freshnessState,
            displayStatus: displayStatus,
            evaluatedAt: evaluatedAt,
            latestSourceDataDate: latestSourceDataDate,
            retainedReference: retainedReference
        )
    }
}

enum RecentFatigueTrendStatus: String, CaseIterable, Hashable, Sendable {
    case accumulating = "疲労蓄積傾向"
    case stable = "おおむね安定"
    case recovering = "回復傾向"
    case indeterminate = "判定不能"

    var businessLabel: String {
        switch self {
        case .accumulating:
            return "疲労蓄積傾向"
        case .stable:
            return "おおむね安定"
        case .recovering:
            return "回復傾向"
        case .indeterminate:
            return "判定できません"
        }
    }

    var businessIcon: String {
        switch self {
        case .accumulating:
            return "↗"
        case .stable:
            return "→"
        case .recovering:
            return "↘"
        case .indeterminate:
            return "—"
        }
    }

    var businessSymbolName: String {
        switch self {
        case .accumulating:
            return "arrow.up.right"
        case .stable:
            return "arrow.right"
        case .recovering:
            return "arrow.down.right"
        case .indeterminate:
            return "minus"
        }
    }

    var businessSupplement: String {
        switch self {
        case .accumulating:
            return "最近、疲労に関連する指標が悪化しています"
        case .stable:
            return "最近、大きな変化はありません"
        case .recovering:
            return "最近、疲労に関連する指標が改善しています"
        case .indeterminate:
            return "データ不足のため判定できません"
        }
    }

    var casualTitle: String {
        switch self {
        case .accumulating:
            return "😮💨 最近お疲れ気味"
        case .stable:
            return "😌 いつもどおりの調子"
        case .recovering:
            return "😊 回復してきています！"
        case .indeterminate:
            return "データ不足のため判定できません"
        }
    }

    var casualSupplement: String? {
        switch self {
        case .accumulating:
            return "疲れがたまっているかもしれません"
        case .stable:
            return "大きな変化はなさそうです"
        case .recovering:
            return "疲れが和らいできているようです"
        case .indeterminate:
            return nil
        }
    }
}

struct RecentFatigueTrendSnapshot: Hashable, Sendable {
    let status: RecentFatigueTrendStatus
    let reasonText: String
    let evaluablePrimaryMetricsCount: Int
    let evaluatedWindowDays: Int
    let isProvisionalSpecification: Bool

    static func indeterminate(
        reasonText: String = "データ不足のため判定できません",
        evaluablePrimaryMetricsCount: Int = 0
    ) -> RecentFatigueTrendSnapshot {
        RecentFatigueTrendSnapshot(
            status: .indeterminate,
            reasonText: reasonText,
            evaluablePrimaryMetricsCount: evaluablePrimaryMetricsCount,
            evaluatedWindowDays: 7,
            isProvisionalSpecification: true
        )
    }
}

struct ConditionEstimateHistoryItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let evaluatedAt: Date
    let targetDate: Date
    let targetDayKey: String?
    let fatigueScore: Int?
    let sleepinessScore: Int?
    let fatigueLevel: ScoreLevel?
    let sleepinessLevel: ScoreLevel?
    let fatigueOverallStatus: OverallEvaluationStatus
    let sleepinessOverallStatus: OverallEvaluationStatus
    let fatigueSufficiencyPercent: Int
    let sleepinessSufficiencyPercent: Int
    let fatigueMissingItems: [String]
    let sleepinessMissingItems: [String]
    let baselineSummaryText: String
    let fatigueReasonText: String
    let sleepinessReasonText: String
    let dataSummary: String
    let healthKitFetchedAt: Date?
    let latestSourceDataDate: Date?
    let recentTrendStatus: RecentFatigueTrendStatus
    let recentTrendReasonText: String

    init(
        id: UUID,
        evaluatedAt: Date,
        targetDate: Date,
        targetDayKey: String? = nil,
        fatigueScore: Int?,
        sleepinessScore: Int?,
        fatigueLevel: ScoreLevel?,
        sleepinessLevel: ScoreLevel?,
        fatigueOverallStatus: OverallEvaluationStatus,
        sleepinessOverallStatus: OverallEvaluationStatus,
        fatigueSufficiencyPercent: Int,
        sleepinessSufficiencyPercent: Int,
        fatigueMissingItems: [String],
        sleepinessMissingItems: [String],
        baselineSummaryText: String,
        fatigueReasonText: String,
        sleepinessReasonText: String,
        dataSummary: String,
        healthKitFetchedAt: Date?,
        latestSourceDataDate: Date? = nil,
        recentTrendStatus: RecentFatigueTrendStatus = .indeterminate,
        recentTrendReasonText: String = "データ不足のため判定できません"
    ) {
        self.id = id
        self.evaluatedAt = evaluatedAt
        self.targetDate = targetDate
        self.targetDayKey = targetDayKey
        self.fatigueScore = fatigueScore
        self.sleepinessScore = sleepinessScore
        self.fatigueLevel = fatigueLevel
        self.sleepinessLevel = sleepinessLevel
        self.fatigueOverallStatus = fatigueOverallStatus
        self.sleepinessOverallStatus = sleepinessOverallStatus
        self.fatigueSufficiencyPercent = fatigueSufficiencyPercent
        self.sleepinessSufficiencyPercent = sleepinessSufficiencyPercent
        self.fatigueMissingItems = fatigueMissingItems
        self.sleepinessMissingItems = sleepinessMissingItems
        self.baselineSummaryText = baselineSummaryText
        self.fatigueReasonText = fatigueReasonText
        self.sleepinessReasonText = sleepinessReasonText
        self.dataSummary = dataSummary
        self.healthKitFetchedAt = healthKitFetchedAt
        self.latestSourceDataDate = latestSourceDataDate
        self.recentTrendStatus = recentTrendStatus
        self.recentTrendReasonText = recentTrendReasonText
    }

    var asRecentFatigueTrendSnapshot: RecentFatigueTrendSnapshot {
        RecentFatigueTrendSnapshot(
            status: recentTrendStatus,
            reasonText: recentTrendReasonText,
            evaluablePrimaryMetricsCount: 0,
            evaluatedWindowDays: 7,
            isProvisionalSpecification: true
        )
    }

    static func localDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    func belongsToDay(_ day: Date, dayKey: String, calendar: Calendar = .current) -> Bool {
        if let targetDayKey {
            return targetDayKey == dayKey
        }
        return calendar.isDate(targetDate, inSameDayAs: day)
    }
}

struct CorrectionHistoryItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let targetDayKey: String?
    let metricKind: MetricKind
    let estimatedScoreAtResponse: Int?
    let choice: CorrectionChoice
    let respondedAt: Date

    init(
        id: UUID,
        date: Date,
        targetDayKey: String? = nil,
        metricKind: MetricKind,
        estimatedScoreAtResponse: Int?,
        choice: CorrectionChoice,
        respondedAt: Date
    ) {
        self.id = id
        self.date = date
        self.targetDayKey = targetDayKey
        self.metricKind = metricKind
        self.estimatedScoreAtResponse = estimatedScoreAtResponse
        self.choice = choice
        self.respondedAt = respondedAt
    }

    func belongsToDay(_ day: Date, dayKey: String, calendar: Calendar = .current) -> Bool {
        if let targetDayKey {
            return targetDayKey == dayKey
        }
        return calendar.isDate(date, inSameDayAs: day)
    }
}

struct CasualMessageItem: Identifiable, Hashable {
    let id: String
    let text: String
    let stateKey: String
    let stateDescription: String
    var isFavorite: Bool
}

enum CasualMessageFilter: String, CaseIterable, Identifiable {
    case all = "すべて"
    case favorites = "お気に入り"

    var id: String { rawValue }
}

struct UserProfile: Equatable {
    var name: String
    var company: String
    var department: String
    var title: String

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isValid: Bool {
        !trimmedName.isEmpty
    }

    /// 入力済みの任意項目のみを順序通りに返す（未入力項目は表示しない仕様に準拠）
    var visibleOptionalFields: [String] {
        [company, department, title]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

enum HistoryPeriod: String, CaseIterable, Identifiable {
    case daily = "日別"
    case weekly = "週別"
    case monthly = "月別"

    var id: String { rawValue }
}

/// Phase 2（電子ペーパー名札）連携に向けて iPhone 側で生成する表示情報モデル。
/// Bluetooth 通信実装は機種選定後に行うため、Stage 2 ではプレビュー確認と拡張用プロトコル定義までとする。
struct NameTagPayload: Equatable {
    let displayMode: DisplayMode
    let name: String
    let optionalAffiliationLines: [String]
    let fatigueScore: Int?
    let fatigueLevelText: String?
    let sleepinessScore: Int?
    let sleepinessLevelText: String?
    let casualMessageText: String
    let updatedAt: Date
}

protocol NameTagTransportProtocol {
    var isConnected: Bool { get }
    var deviceStatusDescription: String { get }
    func sendPreviewPayload(_ payload: NameTagPayload) async throws
}

struct PlaceholderNameTagTransport: NameTagTransportProtocol {
    let isConnected = false
    let deviceStatusDescription = "未接続（Phase 2 機種選定後に BLE 等で実装予定）"

    func sendPreviewPayload(_ payload: NameTagPayload) async throws {
        // Stage 2 では実機送信を行わない
    }
}

// MARK: - Stage 5: 自動更新トリガー・CASUAL共有・名札鮮度支援

enum RefreshTrigger: String, Hashable, Sendable {
    case manual = "手動更新"
    case automatic = "自動更新"
    case healthKitObserver = "バックグラウンド検知更新"
    case onboarding = "初期設定"
    case baselineRecalculation = "基準値再計算"
}

struct CasualSharePayload: Equatable, Sendable {
    let messageText: String
    let stateDescription: String
    let includeName: Bool
    let includeAffiliation: Bool
    let displayName: String?
    let affiliationLines: [String]
    let generatedAt: Date

    var shareText: String {
        var lines: [String] = []
        lines.append("【ConditionMonitor】")
        lines.append(messageText)

        var profileParts: [String] = []
        if includeName, let displayName, !displayName.isEmpty {
            profileParts.append(displayName)
        }
        if includeAffiliation, !affiliationLines.isEmpty {
            profileParts.append(affiliationLines.joined(separator: " / "))
        }
        if !profileParts.isEmpty {
            lines.append(profileParts.joined(separator: "（") + (includeName && includeAffiliation && !affiliationLines.isEmpty && displayName != nil ? "）" : ""))
        }

        return lines.joined(separator: "\n")
    }
}

enum CasualShareContentBuilder {
    static func buildPayload(
        message: CasualMessageItem,
        profile: UserProfile,
        includeName: Bool = false,
        includeAffiliation: Bool = false,
        generatedAt: Date = .now
    ) -> CasualSharePayload {
        let trimmedName = profile.trimmedName
        let resolvedName = (includeName && !trimmedName.isEmpty) ? trimmedName : nil
        let resolvedAffiliations = includeAffiliation ? profile.visibleOptionalFields : []

        return CasualSharePayload(
            messageText: message.text,
            stateDescription: message.stateDescription,
            includeName: includeName,
            includeAffiliation: includeAffiliation,
            displayName: resolvedName,
            affiliationLines: resolvedAffiliations,
            generatedAt: generatedAt
        )
    }
}

extension NameTagPayload {
    static let defaultStaleThreshold: TimeInterval = 60 * 60

    func isStale(relativeTo now: Date = .now, threshold: TimeInterval = defaultStaleThreshold) -> Bool {
        now.timeIntervalSince(updatedAt) >= threshold
    }

    func stalenessBadgeText(
        relativeTo now: Date = .now,
        hasEvaluatedData: Bool = true,
        threshold: TimeInterval = defaultStaleThreshold
    ) -> String? {
        if !hasEvaluatedData {
            return "未評価（データ取得・算出待ち）"
        }
        let elapsed = now.timeIntervalSince(updatedAt)
        guard elapsed >= threshold else {
            return nil
        }
        let totalMinutes = Int(elapsed / 60)
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            return "古い情報（約\(hours)時間前の更新）"
        }
        return "古い情報（約\(totalMinutes)分前の更新）"
    }

    var businessFatigueDisplayText: String {
        if let fatigueScore {
            if let fatigueLevelText, !fatigueLevelText.isEmpty {
                return "\(fatigueScore) \(fatigueLevelText)"
            }
            return "\(fatigueScore)"
        }
        return "—（評価材料不足・未算出）"
    }

    var businessSleepinessDisplayText: String {
        if let sleepinessScore {
            if let sleepinessLevelText, !sleepinessLevelText.isEmpty {
                return "\(sleepinessScore) \(sleepinessLevelText)"
            }
            return "\(sleepinessScore)"
        }
        return "—（評価材料不足・未算出）"
    }

    var contentFingerprint: NameTagPayloadFingerprint {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAffiliations = optionalAffiliationLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if displayMode == .casual {
            return NameTagPayloadFingerprint(
                displayMode: .casual,
                name: trimmedName,
                optionalAffiliationLines: normalizedAffiliations,
                fatigueScore: nil,
                fatigueLevelText: nil,
                sleepinessScore: nil,
                sleepinessLevelText: nil,
                casualMessageText: casualMessageText
            )
        }
        return NameTagPayloadFingerprint(
            displayMode: .business,
            name: trimmedName,
            optionalAffiliationLines: normalizedAffiliations,
            fatigueScore: fatigueScore,
            fatigueLevelText: fatigueLevelText?.trimmingCharacters(in: .whitespacesAndNewlines),
            sleepinessScore: sleepinessScore,
            sleepinessLevelText: sleepinessLevelText?.trimmingCharacters(in: .whitespacesAndNewlines),
            casualMessageText: ""
        )
    }
}

enum NameTagAutoSyncScope: String, CaseIterable, Identifiable, Codable, Sendable {
    case casualOnly = "casual_only"
    case followNameTagMode = "follow_nametag_mode"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .casualOnly:
            return "CASUAL のみ"
        case .followNameTagMode:
            return "名札モードに従う（BUSINESS 含む）"
        }
    }

    var descriptionText: String {
        switch self {
        case .casualOnly:
            return "名札モードが CASUAL のときのみ自動送信し、疲労・眠気スコアを自動開示しません。"
        case .followNameTagMode:
            return "設定中の名札モード（BUSINESS / CASUAL）のまま自動更新します。"
        }
    }
}

struct NameTagPayloadFingerprint: Equatable, Codable, Sendable {
    let displayMode: DisplayMode
    let name: String
    let optionalAffiliationLines: [String]
    let fatigueScore: Int?
    let fatigueLevelText: String?
    let sleepinessScore: Int?
    let sleepinessLevelText: String?
    let casualMessageText: String
}
