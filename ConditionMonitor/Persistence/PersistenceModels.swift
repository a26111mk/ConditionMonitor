import Foundation
import SwiftData

@Model
final class UserProfileRecord {
    @Attribute(.unique) var id: String
    var name: String
    var company: String
    var department: String
    var title: String
    var updatedAt: Date

    init(
        id: String = "primary",
        name: String,
        company: String = "",
        department: String = "",
        title: String = "",
        updatedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.company = company
        self.department = department
        self.title = title
        self.updatedAt = updatedAt
    }

    var asUserProfile: UserProfile {
        UserProfile(
            name: name,
            company: company,
            department: department,
            title: title
        )
    }
}

@Model
final class CasualMessagePreferenceRecord {
    @Attribute(.unique) var messageId: String
    var isFavorite: Bool
    var updatedAt: Date

    init(
        messageId: String,
        isFavorite: Bool = false,
        updatedAt: Date = .now
    ) {
        self.messageId = messageId
        self.isFavorite = isFavorite
        self.updatedAt = updatedAt
    }
}

@Model
final class UserCorrectionRecord {
    @Attribute(.unique) var id: UUID
    var targetDate: Date
    var targetDayKey: String?
    var metricKindRaw: String
    var estimatedScoreAtResponse: Int?
    var choiceRaw: String
    var respondedAt: Date

    init(
        id: UUID = UUID(),
        targetDate: Date,
        targetDayKey: String? = nil,
        metricKindRaw: String,
        estimatedScoreAtResponse: Int?,
        choiceRaw: String,
        respondedAt: Date = .now
    ) {
        self.id = id
        self.targetDate = targetDate
        self.targetDayKey = targetDayKey
        self.metricKindRaw = metricKindRaw
        self.estimatedScoreAtResponse = estimatedScoreAtResponse
        self.choiceRaw = choiceRaw
        self.respondedAt = respondedAt
    }

    var asHistoryItem: CorrectionHistoryItem? {
        guard
            let kind = MetricKind(rawValue: metricKindRaw),
            let choice = CorrectionChoice(rawValue: choiceRaw)
        else {
            return nil
        }
        return CorrectionHistoryItem(
            id: id,
            date: targetDate,
            targetDayKey: targetDayKey,
            metricKind: kind,
            estimatedScoreAtResponse: estimatedScoreAtResponse,
            choice: choice,
            respondedAt: respondedAt
        )
    }
}

@Model
final class ConditionEstimateRecord {
    @Attribute(.unique) var id: UUID
    var evaluatedAt: Date
    var targetDate: Date
    var targetDayKey: String?
    var fatigueScore: Int?
    var sleepinessScore: Int?
    var fatigueLevelRaw: String?
    var sleepinessLevelRaw: String?
    var fatigueOverallStatusRaw: String
    var sleepinessOverallStatusRaw: String
    var fatigueSufficiencyPercent: Int
    var sleepinessSufficiencyPercent: Int
    var fatigueMissingItemsJSON: String
    var sleepinessMissingItemsJSON: String
    var baselineSummaryText: String
    var fatigueReasonText: String
    var sleepinessReasonText: String
    var dataSummary: String
    var healthKitFetchedAt: Date?
    var latestSourceDataDate: Date?
    var recentTrendStatusRaw: String?
    var recentTrendReasonText: String?

    init(
        id: UUID = UUID(),
        evaluatedAt: Date,
        targetDate: Date,
        targetDayKey: String? = nil,
        fatigueScore: Int?,
        sleepinessScore: Int?,
        fatigueLevelRaw: String?,
        sleepinessLevelRaw: String?,
        fatigueOverallStatusRaw: String,
        sleepinessOverallStatusRaw: String,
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
        recentTrendStatusRaw: String? = nil,
        recentTrendReasonText: String? = nil
    ) {
        self.id = id
        self.evaluatedAt = evaluatedAt
        self.targetDate = targetDate
        self.targetDayKey = targetDayKey
        self.fatigueScore = fatigueScore
        self.sleepinessScore = sleepinessScore
        self.fatigueLevelRaw = fatigueLevelRaw
        self.sleepinessLevelRaw = sleepinessLevelRaw
        self.fatigueOverallStatusRaw = fatigueOverallStatusRaw
        self.sleepinessOverallStatusRaw = sleepinessOverallStatusRaw
        self.fatigueSufficiencyPercent = fatigueSufficiencyPercent
        self.sleepinessSufficiencyPercent = sleepinessSufficiencyPercent
        self.fatigueMissingItemsJSON = Self.encodeStringArray(fatigueMissingItems)
        self.sleepinessMissingItemsJSON = Self.encodeStringArray(sleepinessMissingItems)
        self.baselineSummaryText = baselineSummaryText
        self.fatigueReasonText = fatigueReasonText
        self.sleepinessReasonText = sleepinessReasonText
        self.dataSummary = dataSummary
        self.healthKitFetchedAt = healthKitFetchedAt
        self.latestSourceDataDate = latestSourceDataDate
        self.recentTrendStatusRaw = recentTrendStatusRaw
        self.recentTrendReasonText = recentTrendReasonText
    }

    var asHistoryItem: ConditionEstimateHistoryItem {
        let resolvedTrendStatus = recentTrendStatusRaw.flatMap(RecentFatigueTrendStatus.init(rawValue:)) ?? .indeterminate
        let resolvedTrendReason = recentTrendReasonText ?? "データ不足のため判定できません"
        return ConditionEstimateHistoryItem(
            id: id,
            evaluatedAt: evaluatedAt,
            targetDate: targetDate,
            targetDayKey: targetDayKey,
            fatigueScore: fatigueScore,
            sleepinessScore: sleepinessScore,
            fatigueLevel: fatigueLevelRaw.flatMap(ScoreLevel.init(rawValue:)),
            sleepinessLevel: sleepinessLevelRaw.flatMap(ScoreLevel.init(rawValue:)),
            fatigueOverallStatus: OverallEvaluationStatus(rawValue: fatigueOverallStatusRaw) ?? .buildingBaseline,
            sleepinessOverallStatus: OverallEvaluationStatus(rawValue: sleepinessOverallStatusRaw) ?? .buildingBaseline,
            fatigueSufficiencyPercent: fatigueSufficiencyPercent,
            sleepinessSufficiencyPercent: sleepinessSufficiencyPercent,
            fatigueMissingItems: Self.decodeStringArray(fatigueMissingItemsJSON),
            sleepinessMissingItems: Self.decodeStringArray(sleepinessMissingItemsJSON),
            baselineSummaryText: baselineSummaryText,
            fatigueReasonText: fatigueReasonText,
            sleepinessReasonText: sleepinessReasonText,
            dataSummary: dataSummary,
            healthKitFetchedAt: healthKitFetchedAt,
            latestSourceDataDate: latestSourceDataDate,
            recentTrendStatus: resolvedTrendStatus,
            recentTrendReasonText: resolvedTrendReason
        )
    }

    private static func encodeStringArray(_ items: [String]) -> String {
        guard let data = try? JSONEncoder().encode(items),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private static func decodeStringArray(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return decoded
    }
}

enum ConditionModelContainerFactory {
    static let schema = Schema([
        UserProfileRecord.self,
        CasualMessagePreferenceRecord.self,
        UserCorrectionRecord.self,
        ConditionEstimateRecord.self
    ])

    static func makePersistent() throws -> ModelContainer {
        // 初期版は端末内保存のみとし、iCloud/CloudKit 同期は無効とする
        let configuration = ModelConfiguration(
            "ConditionMonitorLocalStore",
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    static func makeInMemory() throws -> ModelContainer {
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
