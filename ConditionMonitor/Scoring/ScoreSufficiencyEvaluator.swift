import Foundation

enum ScoreSufficiencyEvaluator {
    static let minimumDisplaySufficiencyPercent = 70
    static let fullSufficiencyPercent = 85

    struct ComponentInput: Sendable {
        let id: String
        let weightPercent: Int
        let subScore: Double?
    }

    static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(upper, Swift.max(lower, value))
    }

    static func linearScore(deviation d: Double, base: Double = 20.0, slope: Double = 25.0) -> Double {
        clamp(base + slope * d, min: 0.0, max: 100.0)
    }

    static func evaluate(
        components: [ComponentInput],
        hasRequiredPrimaryMetric: Bool = true
    ) -> (score: Int?, sufficiencyPercent: Int, sufficiencyStatus: SufficiencyStatus) {
        let available = components.compactMap { component -> (weight: Double, subScore: Double)? in
            guard let subScore = component.subScore else { return nil }
            return (Double(component.weightPercent), subScore)
        }

        let sufficiencyPercent = available.reduce(0) { $0 + Int($1.weight) }
        let sufficiencyStatus = SufficiencyStatus(percent: sufficiencyPercent)

        guard hasRequiredPrimaryMetric,
              sufficiencyPercent >= minimumDisplaySufficiencyPercent
        else {
            return (nil, sufficiencyPercent, sufficiencyStatus)
        }

        let totalWeight = available.reduce(0.0) { $0 + $1.weight }
        guard totalWeight > 0 else {
            return (nil, sufficiencyPercent, sufficiencyStatus)
        }

        let weightedSum = available.reduce(0.0) { $0 + ($1.weight * $1.subScore) }
        let normalizedScore = Int((weightedSum / totalWeight).rounded())
        return (min(100, max(0, normalizedScore)), sufficiencyPercent, sufficiencyStatus)
    }

    /// 個別要素の基準値確立ステータスと、アプリ全体の評価ステータスを区別して判定する
    static func determineOverallStatus(
        score: Int?,
        contributingBaselineStatuses: [ElementBaselineStatus],
        primaryBaselineStatuses: [ElementBaselineStatus]
    ) -> OverallEvaluationStatus {
        if score != nil {
            if contributingBaselineStatuses.contains(.provisional) {
                return .provisional
            }
            return .normal
        }

        // スコア算出不可時：主要指標の基準値が未確立であれば「基準値作成中」
        if primaryBaselineStatuses.contains(.unestablished) {
            return .buildingBaseline
        }
        if primaryBaselineStatuses.contains(.provisional) {
            return .provisional
        }
        return .normal
    }
}
