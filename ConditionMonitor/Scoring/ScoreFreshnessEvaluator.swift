import Foundation

/// 評価スコアの鮮度区分（最新評価・参考値・評価材料不足・期限切れを厳密に区別する）
enum ScoreFreshnessState: String, Hashable, Sendable {
    case latest = "最新評価"
    case reference = "参考値"
    case insufficient = "評価材料不足"
    case expired = "期限切れ"
}

/// UI 表示用の統合評価状態（矛盾した「通常評価 × 評価材料不足」同時表示を防ぐ）
enum ConditionDisplayStatus: String, Hashable, Sendable {
    case latest = "最新評価"
    case provisional = "暫定評価"
    case reference = "参考値"
    case insufficient = "評価材料不足"
    case healthKitUnavailableOrDenied = "HealthKit未接続・読み取り権限不足"
    case buildingBaseline = "基準値作成中"
    case waitingForUpdate = "データ更新待ち"

    var badgeLabel: String {
        switch self {
        case .latest:
            return "最新評価"
        case .provisional:
            return "暫定評価（基準値作成中）"
        case .reference:
            return "参考値"
        case .insufficient:
            return "評価材料不足"
        case .healthKitUnavailableOrDenied:
            return "HealthKit未接続・権限確認"
        case .buildingBaseline:
            return "基準値作成中"
        case .waitingForUpdate:
            return "データ更新待ち"
        }
    }
}

/// 保持していた前回の有効スコアと、その根拠日時情報
struct RetainedReferenceScore: Hashable, Sendable {
    let score: Int
    let scoreLevel: ScoreLevel
    let evaluatedAt: Date
    let latestSourceDataDate: Date?
    let overallStatusAtCalculation: OverallEvaluationStatus
    let retentionInterval: TimeInterval

    var freshnessAnchorDate: Date {
        if let latestSourceDataDate {
            return min(evaluatedAt, latestSourceDataDate)
        }
        return evaluatedAt
    }

    var expiresAt: Date {
        freshnessAnchorDate.addingTimeInterval(retentionInterval)
    }

    func isExpired(relativeTo now: Date) -> Bool {
        now > expiresAt
    }
}

/// 各指標の時間特性に応じた前回スコア保持期限と UI 表示ステータスを判定する。
enum ScoreFreshnessEvaluator {
    /// 潜在的疲労度：日次〜睡眠サイクル指標（24h サイクル＋Apple Watch 同期遅延許容 12h ＝ 36h）
    static let fatigueRetentionInterval: TimeInterval = 36 * 3600

    /// 眠気リスク：起床後経過時間（0〜12h/12〜16hで急上昇する睡眠圧）の時間特性に合わせ 12h を上限とする
    static let sleepinessRetentionInterval: TimeInterval = 12 * 3600

    static func retentionInterval(for kind: MetricKind) -> TimeInterval {
        switch kind {
        case .fatigue:
            return fatigueRetentionInterval
        case .sleepiness:
            return sleepinessRetentionInterval
        }
    }

    static func evaluateFreshness(
        kind: MetricKind,
        currentScore: Int?,
        hasFreshEvaluationResult: Bool,
        retainedReference: RetainedReferenceScore?,
        now: Date
    ) -> ScoreFreshnessState {
        if currentScore != nil && hasFreshEvaluationResult {
            return .latest
        }
        guard let retainedReference else {
            return .insufficient
        }
        if retainedReference.isExpired(relativeTo: now) {
            return .expired
        }
        return .reference
    }

    static func resolveDisplayStatus(
        kind: MetricKind,
        currentScore: Int?,
        overallStatus: OverallEvaluationStatus,
        freshnessState: ScoreFreshnessState,
        isHealthKitAvailable: Bool,
        hasRequestedHealthKitAuthorization: Bool,
        isLoadingHealthKit: Bool,
        hasAnyFetchedSample: Bool,
        hasFetchError: Bool,
        lastHealthKitFetchDate: Date?
    ) -> ConditionDisplayStatus {
        if currentScore != nil && freshnessState == .latest {
            return overallStatus == .provisional ? .provisional : .latest
        }

        if freshnessState == .reference {
            return .reference
        }

        if isLoadingHealthKit {
            return .waitingForUpdate
        }

        if !isHealthKitAvailable || !hasRequestedHealthKitAuthorization {
            return .healthKitUnavailableOrDenied
        }

        if let _ = lastHealthKitFetchDate, !hasFetchError && !hasAnyFetchedSample {
            // HealthKit 仕様上、読み取り権限オフ時はエラーにならず 0 件となるため確認案内へ区別
            return .healthKitUnavailableOrDenied
        }

        if lastHealthKitFetchDate == nil || hasFetchError {
            return .waitingForUpdate
        }

        if overallStatus == .buildingBaseline {
            return .buildingBaseline
        }

        return .insufficient
    }
}
