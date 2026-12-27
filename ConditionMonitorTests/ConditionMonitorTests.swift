import Foundation
import HealthKit
import SwiftData
import Testing
@testable import ConditionMonitor

struct ConditionMonitorTests {

    @Test func httpTransportAlwaysSendsSyntheticPayloadEvenOnFallback() async throws {
        for mode in [DisplayMode.business, .casual] {
            let session = StubWiFiHTTPSession()
            session.enqueueError(URLError(.timedOut))
            session.enqueueJSONResponse(statusCode: 200, object: ["status": "ok", "mode": mode == .business ? "business" : "casual", "rendered": true])
            let config = NameTagWiFiConfiguration(host: "192.168.50.1", fallbackHost: "badge.local", authToken: "demo-token")
            let transport = WiFiNameTagTransport(configuration: config, session: session)
            let input = NameTagPayload(displayMode: mode, name: "PRIVATE_NAME", optionalAffiliationLines: ["PRIVATE_ORG"], fatigueScore: 93, fatigueLevelText: "PRIVATE_LEVEL", sleepinessScore: 94, sleepinessLevelText: "PRIVATE_LEVEL", casualMessageText: "PRIVATE_MESSAGE", updatedAt: Date(timeIntervalSince1970: 1))
            let profile = UserProfile(name: "PRIVATE_NAME", company: "PRIVATE_ORG", department: "PRIVATE_DEPT", title: "PRIVATE_ROLE")
            _ = try await transport.sendNameTagPayload(input, profile: profile)
            #expect(session.recordedRequests.count == 2)
            for request in session.recordedRequests {
                let data = try #require(request.httpBody)
                let raw = try #require(String(data: data, encoding: .utf8))
                #expect(!raw.contains("PRIVATE_"))
                let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                #expect(json["name"] as? String == "DEMO")
                if mode == .business {
                    #expect(json["fatigueScore"] as? Int == 35)
                    #expect(json["sleepinessScore"] as? Int == 55)
                } else {
                    #expect(json["fatigueScore"] == nil)
                    #expect(json["sleepinessScore"] == nil)
                }
            }
        }
    }

    @MainActor
    @Test func tokenVaultMigrationRemovesLegacyValueOnlyAfterSuccessfulSave() throws {
        let suiteName = "ConditionMonitorTests.vault.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let legacyKey = "condition_monitor.nametag.wifi_auth_token"
        defaults.set("synthetic-token", forKey: legacyKey)
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults))
        #expect(store.nameTagAuthToken == "synthetic-token")
        #expect(defaults.string(forKey: legacyKey) == nil)
        store.nameTagAuthToken = "replacement-token"
        #expect(try TestTokenVault(defaults: defaults).read() == "replacement-token")
        store.deleteAllAppData()
        #expect(try TestTokenVault(defaults: defaults).read() == nil)
    }

    @MainActor
    @Test func tokenVaultFailureKeepsLegacyTokenForRetry() throws {
        let suite = "ConditionMonitorTests.vaultFailure.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacyKey = "condition_monitor.nametag.wifi_auth_token"
        defaults.set("synthetic-token", forKey: legacyKey)
        let store = MockConditionStore(userDefaults: defaults, tokenVault: FailingTokenVault())
        #expect(store.nameTagAuthToken.isEmpty)
        #expect(store.nameTagTokenStorageError != nil)
        #expect(defaults.string(forKey: legacyKey) == "synthetic-token")
    }

    @Test func scoreLevelMappingMatchesRequirements() {
        #expect(ScoreLevel(score: 0) == .low)
        #expect(ScoreLevel(score: 19) == .low)
        #expect(ScoreLevel(score: 20) == .slightlyLow)
        #expect(ScoreLevel(score: 39) == .slightlyLow)
        #expect(ScoreLevel(score: 40) == .moderate)
        #expect(ScoreLevel(score: 59) == .moderate)
        #expect(ScoreLevel(score: 60) == .high)
        #expect(ScoreLevel(score: 79) == .high)
        #expect(ScoreLevel(score: 80) == .veryHigh)
        #expect(ScoreLevel(score: 100) == .veryHigh)
    }

    @Test func sufficiencyStatusMappingMatchesThresholds() {
        #expect(SufficiencyStatus(percent: 100) == .sufficient)
        #expect(SufficiencyStatus(percent: 85) == .sufficient)
        #expect(SufficiencyStatus(percent: 84) == .partial)
        #expect(SufficiencyStatus(percent: 70) == .partial)
        #expect(SufficiencyStatus(percent: 69) == .insufficient)
        #expect(SufficiencyStatus(percent: 0) == .insufficient)
    }

    @Test func switchingModePreservesScoresAndPersistsMode() throws {
        let suiteName = "ConditionMonitorTests.mode.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        let initialFatigue = store.fatigueSnapshot.score
        let initialSleepiness = store.sleepinessSnapshot.score

        #expect(store.displayMode == .business)
        store.displayMode = .casual

        #expect(store.fatigueSnapshot.score == initialFatigue)
        #expect(store.sleepinessSnapshot.score == initialSleepiness)

        let reloadedStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(reloadedStore.displayMode == .casual)
    }

    @Test func sleepGoalDefaultsToEightHoursAndPersists() throws {
        let suiteName = "ConditionMonitorTests.sleepGoal.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(store.sleepGoalHours == 8.0)

        store.sleepGoalHours = 7.5
        let reloadedStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(reloadedStore.sleepGoalHours == 7.5)
    }

    @Test func recordingCorrectionDoesNotOverwriteEstimatedScoresAndPersists() throws {
        let suiteName = "ConditionMonitorTests.correction.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        let beforeCount = store.correctionHistory.count
        let beforeScore = store.fatigueSnapshot.score

        store.recordCorrection(for: .fatigue, choice: .moreSevere)

        #expect(store.correctionHistory.count == beforeCount + 1)
        #expect(store.correctionHistory.first?.choice == .moreSevere)
        #expect(store.fatigueSnapshot.score == beforeScore)

        let reloadedStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(reloadedStore.correctionHistory.count == beforeCount + 1)
        #expect(reloadedStore.correctionHistory.first?.choice == .moreSevere)
    }

    @Test func mockHistoryIncludesMissingDaysAsNilNotZero() throws {
        let suiteName = "ConditionMonitorTests.history.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults))
        #expect(store.dailyHistory.count == 30)
        #expect(store.dailyHistory.contains { $0.fatigueScore == nil && $0.sleepinessScore == nil })
    }

    // MARK: - Stage 2 Tests

    @Test func profileSaveRejectsBlankNameAndPersistsValidProfile() throws {
        let suiteName = "ConditionMonitorTests.profile.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)

        // 氏名が空白のみの場合は保存拒否
        let rejected = store.saveProfile(
            UserProfile(name: "   ", company: "株式会社テスト", department: "", title: "")
        )
        #expect(rejected == false)
        #expect(store.profile.trimmedName.isEmpty)

        // 必須氏名＋一部任意項目の保存
        let saved = store.saveProfile(
            UserProfile(name: " 佐藤 次郎 ", company: "佐藤工業", department: "", title: "現場主任")
        )
        #expect(saved == true)
        #expect(store.profile.visibleOptionalFields == ["佐藤工業", "現場主任"])

        // 再読み込みしても SwiftData から復元される
        let reloadedStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(reloadedStore.profile.name == "佐藤 次郎")
        #expect(reloadedStore.profile.company == "佐藤工業")
        #expect(reloadedStore.profile.department == "")
        #expect(reloadedStore.profile.title == "現場主任")
        #expect(reloadedStore.profile.visibleOptionalFields == ["佐藤工業", "現場主任"])
    }

    @Test func displayModesPersistAcrossReload() throws {
        let suiteName = "ConditionMonitorTests.displaySettings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)

        store.initialDisplayMode = .casual
        store.nameTagDisplayMode = .casual
        store.displayMode = .casual

        let reloaded = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(reloaded.initialDisplayMode == .casual)
        #expect(reloaded.nameTagDisplayMode == .casual)
        #expect(reloaded.displayMode == .casual)
    }

    @Test func messageSettingsPersistFavoritesManualAndResetAuto() throws {
        let suiteName = "ConditionMonitorTests.messages.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)

        store.toggleFavorite(messageId: "msg_full_power")
        store.selectManualMessage("msg_battery_low")

        #expect(store.isManualCasualMessage == true)
        #expect(store.activeCasualMessage.id == "msg_battery_low")

        let reloaded = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(reloaded.isManualCasualMessage == true)
        #expect(reloaded.activeCasualMessage.id == "msg_battery_low")
        #expect(reloaded.casualMessages.first(where: { $0.id == "msg_full_power" })?.isFavorite == true)

        reloaded.resetToAutoMessage()
        #expect(reloaded.isManualCasualMessage == false)
        #expect(reloaded.activeCasualMessage.id == reloaded.autoSelectedCasualMessageId)
    }

    @Test func autoCasualMessageStaysStableWithinSameStateAndUpdatesOnStateChange() throws {
        let suiteName = "ConditionMonitorTests.messageStability.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)

        // 未取得初期状態は insufficient
        #expect(store.currentStateKey == "insufficient")

        // (42, 64) -> medium_high へ遷移
        store.updateAutoCasualMessageIfNeeded(fatigueScore: 42, sleepinessScore: 64)
        #expect(store.lastStateKey == "medium_high")
        let mediumHighAutoId = store.autoSelectedCasualMessageId

        // 同一状態バンド内 (50, 72) -> medium_high のまま変わらないこと
        store.updateAutoCasualMessageIfNeeded(fatigueScore: 50, sleepinessScore: 72)
        #expect(store.lastStateKey == "medium_high")
        #expect(store.autoSelectedCasualMessageId == mediumHighAutoId)

        // 別状態 (15, 15) -> low_low へ変化したら更新されること
        store.updateAutoCasualMessageIfNeeded(fatigueScore: 15, sleepinessScore: 15)
        #expect(store.lastStateKey == "low_low")
        #expect(store.autoSelectedCasualMessageId != mediumHighAutoId)
    }

    @Test func nameTagPayloadOmitsEmptyOptionalFieldsAndRespectsMode() throws {
        let suiteName = "ConditionMonitorTests.nameTag.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)

        store.saveProfile(UserProfile(name: "鈴木 一郎", company: "", department: "開発部", title: ""))
        store.nameTagDisplayMode = .casual

        let payload = store.buildNameTagPayload()
        #expect(payload.name == "鈴木 一郎")
        #expect(payload.optionalAffiliationLines == ["開発部"])
        #expect(payload.displayMode == .casual)
        #expect(payload.casualMessageText == store.activeCasualMessage.text)
    }

    @Test func deleteAllAppDataClearsSwiftDataAndResetsUserDefaults() throws {
        let suiteName = "ConditionMonitorTests.deleteAll.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)

        store.saveProfile(UserProfile(name: "高橋 三郎", company: "テスト社", department: "安全部", title: "課長"))
        store.displayMode = .casual
        store.initialDisplayMode = .casual
        store.nameTagDisplayMode = .casual
        store.sleepGoalHours = 6.5
        store.toggleFavorite(messageId: "msg_full_power")
        store.selectManualMessage("msg_battery_low")
        store.recordCorrection(for: .fatigue, choice: .moreSevere)

        store.deleteAllAppData()

        #expect(store.profile.trimmedName.isEmpty)
        #expect(store.profile.visibleOptionalFields.isEmpty)
        #expect(store.displayMode == .business)
        #expect(store.initialDisplayMode == .business)
        #expect(store.nameTagDisplayMode == .business)
        #expect(store.sleepGoalHours == 8.0)
        #expect(store.favoriteCasualMessagesCount == 0)
        #expect(store.isManualCasualMessage == false)
        #expect(store.correctionHistory.isEmpty)

        // 再生成しても削除済み状態が維持されること
        let reloaded = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(reloaded.profile.trimmedName.isEmpty)
        #expect(reloaded.favoriteCasualMessagesCount == 0)
        #expect(reloaded.correctionHistory.isEmpty)
        #expect(reloaded.sleepGoalHours == 8.0)
    }

    // MARK: - Stage 3 Tests (HealthKit Unit Conversion, Sleep Processing, Error & State)

    @Test func unitConversionConvertsHRVRestingHeartRateAndActiveEnergyCorrectly() {
        let hrvSecondsQuantity = HKQuantity(unit: .second(), doubleValue: 0.045)
        let hrvMillisQuantity = HKQuantity(unit: .secondUnit(with: .milli), doubleValue: 38.5)
        #expect(abs(HealthUnitConverter.hrvMilliseconds(from: hrvSecondsQuantity) - 45.0) < 0.0001)
        #expect(abs(HealthUnitConverter.hrvMilliseconds(from: hrvMillisQuantity) - 38.5) < 0.0001)

        let rhrBpmQuantity = HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: 62.0)
        let rhrHertzQuantity = HKQuantity(unit: .hertz(), doubleValue: 1.0)
        #expect(abs(HealthUnitConverter.restingHeartRateBPM(from: rhrBpmQuantity) - 62.0) < 0.0001)
        #expect(abs(HealthUnitConverter.restingHeartRateBPM(from: rhrHertzQuantity) - 60.0) < 0.0001)

        let energyKcalQuantity = HKQuantity(unit: .kilocalorie(), doubleValue: 485.2)
        let energyCalQuantity = HKQuantity(unit: .smallCalorie(), doubleValue: 150_000.0)
        #expect(abs(HealthUnitConverter.activeEnergyKilocalories(from: energyKcalQuantity) - 485.2) < 0.0001)
        #expect(abs(HealthUnitConverter.activeEnergyKilocalories(from: energyCalQuantity) - 150.0) < 0.0001)
    }

    @Test func activeEnergyAggregationDistinguishesMissingDaysFromZeroMeasuredDaysInLocalTimezone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))

        let referenceDate = makeDate(2026, 12, 8, 12, 0, calendar: calendar)
        let days = HealthDataProcessor.localDayWindow(referenceDate: referenceDate, days: 3, calendar: calendar)
        let dayMinus2 = days[0] // 2026-12-06
        let dayMinus1 = days[1] // 2026-12-07
        let today = days[2]     // 2026-12-08

        // JST 2026-12-07 00:30 (UTC では 2026-12-06 15:30) はローカル日付 12/07 に帰属すること
        let jstEarlyMorning = makeDate(2026, 12, 7, 0, 30, calendar: calendar)
        let jstAfternoon = makeDate(2026, 12, 7, 15, 0, calendar: calendar)
        // 12/08 は実測値が 0.0 kcal のサンプルが存在する日、12/06 はサンプル自体が存在しない日
        let samples: [(measuredAt: Date, kilocalories: Double)] = [
            (jstEarlyMorning, 120.5),
            (jstAfternoon, 230.0),
            (makeDate(2026, 12, 8, 9, 0, calendar: calendar), 0.0)
        ]

        let result = HealthDataProcessor.aggregateActiveEnergySamples(
            samples,
            days: days,
            calendar: calendar
        )

        #expect(result[dayMinus2]?.totalKilocalories == nil)
        #expect(abs((result[dayMinus1]?.totalKilocalories ?? -1) - 350.5) < 0.0001)
        #expect(result[today]?.totalKilocalories == 0.0)
    }

    @Test func missingDaysAreNotTreatedAsZeroAcrossMetrics() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let referenceDate = makeDate(2026, 12, 8, 12, 0, calendar: calendar)

        let day10 = makeDate(2026, 12, 6, 8, 0, calendar: calendar)
        let day11 = makeDate(2026, 12, 7, 8, 0, calendar: calendar)
        let hrvSamples = [
            HealthMetricSample(kind: .hrv, measuredAt: day10, value: 42.0),
            HealthMetricSample(kind: .hrv, measuredAt: day11, value: 44.0)
        ]
        let rhrSamples = [
            HealthMetricSample(kind: .restingHeartRate, measuredAt: day11, value: 60.0)
        ]
        let windowDays = HealthDataProcessor.localDayWindow(referenceDate: referenceDate, days: 14, calendar: calendar)
        let energyByDay = HealthDataProcessor.aggregateActiveEnergySamples([], days: windowDays, calendar: calendar)

        let snapshot = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: referenceDate,
            calendar: calendar,
            hrvSamples: hrvSamples,
            restingHeartRateSamples: rhrSamples,
            sleepSegments: [],
            activeEnergyByDay: energyByDay,
            earliestAuthorizedDates: [:],
            metricErrors: [:]
        )

        // 指標ごとに有効日数を独立管理
        #expect(snapshot.hrvAvailableDaysCount == 2)
        #expect(snapshot.restingHeartRateAvailableDaysCount == 1)
        #expect(snapshot.sleepAvailableDaysCount == 0)
        #expect(snapshot.activeEnergyAvailableDaysCount == 0)

        // 欠測日は 0 ではなく nil
        let missingDay = calendar.startOfDay(for: makeDate(2026, 12, 5, 0, 0, calendar: calendar))
        #expect(snapshot.dailyHRVRepresentative(for: missingDay) == nil)
        #expect(snapshot.dailyRestingHeartRateRepresentative(for: missingDay) == nil)
        #expect(snapshot.activeEnergyByDay[missingDay]?.totalKilocalories == nil)
        #expect(snapshot.recent72HoursSleepHours == nil)
        #expect(snapshot.summary(for: .sleep)?.status == .noDataFound)
        #expect(snapshot.summary(for: .activeEnergy)?.status == .noDataFound)
    }

    @Test func sleepCrossMidnightAssignedToEndLocalDayAndInBedExcluded() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let referenceDate = makeDate(2026, 12, 8, 12, 0, calendar: calendar)

        let sleepStart = makeDate(2026, 12, 7, 23, 0, calendar: calendar)
        let sleepEnd = makeDate(2026, 12, 8, 6, 30, calendar: calendar)
        let inBedStart = makeDate(2026, 12, 7, 22, 30, calendar: calendar)
        let inBedEnd = makeDate(2026, 12, 8, 7, 0, calendar: calendar)

        let segments = [
            RawSleepSegment(startDate: inBedStart, endDate: inBedEnd, category: .inBed),
            RawSleepSegment(startDate: sleepStart, endDate: makeDate(2026, 12, 8, 2, 0, calendar: calendar), category: .asleepCore),
            RawSleepSegment(startDate: makeDate(2026, 12, 8, 2, 0, calendar: calendar), endDate: makeDate(2026, 12, 8, 4, 0, calendar: calendar), category: .asleepDeep),
            RawSleepSegment(startDate: makeDate(2026, 12, 8, 4, 0, calendar: calendar), endDate: sleepEnd, category: .asleepREM)
        ]

        let result = HealthDataProcessor.processSleepSegments(
            segments,
            referenceDate: referenceDate,
            calendar: calendar
        )

        let endDay = calendar.startOfDay(for: makeDate(2026, 12, 8, 0, 0, calendar: calendar))
        let startDay = calendar.startOfDay(for: makeDate(2026, 12, 7, 0, 0, calendar: calendar))

        #expect(result.sessions.count == 1)
        let session = try #require(result.sessions.first)
        #expect(session.assignedLocalDay == endDay)
        #expect(session.isMainSleep == true)
        // inBed (8.5h) は含めず、実睡眠 7.5時間のみになること
        #expect(abs(session.sleepDurationHours - 7.5) < 0.0001)
        #expect(result.summariesByDay[startDay] == nil)
        #expect(abs((result.summariesByDay[endDay]?.mainSleepHours ?? 0) - 7.5) < 0.0001)
    }

    @Test func sleepDeduplicatesOverlappingSegmentsAndGivesAsleepPriorityOverAwake() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let referenceDate = makeDate(2026, 12, 8, 12, 0, calendar: calendar)

        // Watch と iPhone などで重複する睡眠区間 + 一部重複する awake
        let segments = [
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 0, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 4, 0, calendar: calendar),
                category: .asleepCore,
                isAppleWatchSource: true
            ),
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 1, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 5, 0, calendar: calendar),
                category: .asleepUnspecified,
                isAppleWatchSource: false
            ),
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 2, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 2, 30, calendar: calendar),
                category: .awake,
                isAppleWatchSource: false
            ),
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 5, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 5, 20, calendar: calendar),
                category: .awake,
                isAppleWatchSource: true
            ),
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 5, 20, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 6, 0, calendar: calendar),
                category: .asleepLegacy,
                isAppleWatchSource: false
            )
        ]

        let result = HealthDataProcessor.processSleepSegments(
            segments,
            referenceDate: referenceDate,
            calendar: calendar
        )

        #expect(result.sessions.count == 1)
        let session = try #require(result.sessions.first)
        // 0:00-5:00 (5.0h) + 5:20-6:00 (40m) = 5時間40分 (5.6667h)
        #expect(abs(session.sleepDurationSeconds - (5 * 3600 + 40 * 60)) < 0.1)
        // 2:00-2:30 の awake は Asleep と重複しているため除外され、5:00-5:20 の 20分のみ awake になること
        #expect(abs(session.awakeDurationMinutes - 20.0) < 0.1)
    }

    @Test func sleepMergesWithin90MinutesAndSplitsBeyond90MinutesAndClassifiesMainVsNap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let referenceDate = makeDate(2026, 12, 8, 20, 0, calendar: calendar)

        let segments = [
            // 主睡眠パーツ1: 00:00 - 03:00 (3h)
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 0, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 3, 0, calendar: calendar),
                category: .asleepCore
            ),
            // ちょうど90分の中断 (03:00 - 04:30 awake) -> 同一セッションへ統合
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 3, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 4, 30, calendar: calendar),
                category: .awake
            ),
            // 主睡眠パーツ2: 04:30 - 07:30 (3h) -> 合計 6h
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 4, 30, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 7, 30, calendar: calendar),
                category: .asleepREM
            ),
            // 90分超の空き後の昼寝: 14:00 - 14:45 (45m) -> 別セッション（昼寝）
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 14, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 8, 14, 45, calendar: calendar),
                category: .asleepCore
            )
        ]

        let result = HealthDataProcessor.processSleepSegments(
            segments,
            referenceDate: referenceDate,
            calendar: calendar
        )

        #expect(result.sessions.count == 2)
        let today = calendar.startOfDay(for: referenceDate)
        let summary = try #require(result.summariesByDay[today])

        #expect(abs((summary.mainSleep?.sleepDurationHours ?? 0) - 6.0) < 0.0001)
        #expect(summary.naps.count == 1)
        #expect(abs((summary.naps.first?.sleepDurationHours ?? 0) - 0.75) < 0.0001)
        #expect(abs((summary.totalSleepHours ?? 0) - 6.75) < 0.0001)
        #expect(abs((summary.awakeMinutes ?? 0) - 90.0) < 0.1)
    }

    @Test func recent72HoursSleepIncludesNapsClipsWindowAndReturnsNilWhenLimited() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let referenceDate = makeDate(2026, 12, 8, 12, 0, calendar: calendar)
        // 72時間前 = 2026-12-05 12:00

        let segments = [
            // 境界をまたぐ睡眠: 12/05 10:00 - 14:00 -> 72時間窓内は 12:00-14:00 の 2.0h のみ計上
            RawSleepSegment(
                startDate: makeDate(2026, 12, 5, 10, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 5, 14, 0, calendar: calendar),
                category: .asleepCore
            ),
            // 12/06 主睡眠: 23:00 - 12/07 06:00 (7.0h)
            RawSleepSegment(
                startDate: makeDate(2026, 12, 6, 23, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 7, 6, 0, calendar: calendar),
                category: .asleepDeep
            ),
            // 12/07 昼寝: 13:00 - 13:30 (0.5h)
            RawSleepSegment(
                startDate: makeDate(2026, 12, 7, 13, 0, calendar: calendar),
                endDate: makeDate(2026, 12, 7, 13, 30, calendar: calendar),
                category: .asleepCore
            )
        ]

        let fullResult = HealthDataProcessor.processSleepSegments(
            segments,
            referenceDate: referenceDate,
            calendar: calendar
        )
        #expect(abs((fullResult.recent72HoursSleepHours ?? 0) - 9.5) < 0.0001)

        // 許可開始日時が 72時間前より新しい場合（期間制限）は 0 と断定せず nil
        let limitedEarliest = makeDate(2026, 12, 6, 0, 0, calendar: calendar)
        let limitedResult = HealthDataProcessor.processSleepSegments(
            segments,
            referenceDate: referenceDate,
            calendar: calendar,
            earliestAuthorizedDate: limitedEarliest
        )
        #expect(limitedResult.recent72HoursSleepHours == nil)
    }

    @Test func healthKitServiceSuccessAndStoreStateReflectsLiveDataWithoutOverwritingMockScores() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let referenceDate = makeDate(2026, 12, 8, 10, 0, calendar: calendar)
        let todayStart = calendar.startOfDay(for: referenceDate)

        let mockClient = MockHealthKitStoreClient(
            isHealthDataAvailable: true,
            hrvSamples: [
                HealthMetricSample(kind: .hrv, measuredAt: makeDate(2026, 12, 8, 6, 30, calendar: calendar), value: 46.2)
            ],
            rhrSamples: [
                HealthMetricSample(kind: .restingHeartRate, measuredAt: makeDate(2026, 12, 8, 6, 35, calendar: calendar), value: 58.0)
            ],
            sleepSegments: [
                RawSleepSegment(
                    startDate: makeDate(2026, 12, 7, 23, 30, calendar: calendar),
                    endDate: makeDate(2026, 12, 8, 6, 30, calendar: calendar),
                    category: .asleepCore
                )
            ],
            activeEnergyByDay: [
                todayStart: DailyActiveEnergySummary(localDay: todayStart, totalKilocalories: 510.0)
            ]
        )

        let service = HealthKitService(client: mockClient)
        let suiteName = "ConditionMonitorTests.hkSuccess.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service,
            now: referenceDate
        )

        #expect(store.fatigueSnapshot.score == nil)
        #expect(store.sleepinessSnapshot.score == nil)

        await store.requestHealthKitAuthorizationAndFetch(referenceDate: referenceDate, calendar: calendar)

        #expect(mockClient.didRequestAuthorization == true)
        #expect(store.hasRequestedHealthKitAuthorization == true)
        #expect(store.isLoadingHealthKit == false)
        #expect(store.healthKitErrorMessage == nil)
        #expect(store.lastHealthKitFetchDate == referenceDate)

        let snapshot = try #require(store.healthDataSnapshot)
        #expect(snapshot.hrvAvailableDaysCount == 1)
        #expect(snapshot.restingHeartRateAvailableDaysCount == 1)
        #expect(snapshot.sleepAvailableDaysCount == 1)
        #expect(snapshot.activeEnergyAvailableDaysCount == 1)
        #expect(snapshot.summary(for: .hrv)?.status == .available(daysCount: 1, sampleCount: 1))
        #expect(abs((snapshot.recent72HoursSleepHours ?? 0) - 7.0) < 0.0001)
        #expect(store.healthKitSettingsRowSummary == "取得済み（4/4指標）")

        // Stage 4: 当日1日分のみのため個人基準値（7日以上）が未確立となりスコア非表示（基準値作成中）
        #expect(store.fatigueSnapshot.score == nil)
        #expect(store.sleepinessSnapshot.score == nil)
        #expect(store.fatigueSnapshot.overallStatus == .buildingBaseline)
        #expect(store.estimateHistory.count == 1)
        #expect(!store.dataStatusSummary.contains("開発用サンプル"))
    }

    @Test func healthKitErrorAndUnavailableDeviceStatesAreHandledGracefully() async throws {
        let suiteName = "ConditionMonitorTests.hkError.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        // 1. 取得エラー時
        let failingProvider = StubErrorHealthDataProvider(
            isHealthDataAvailable: true,
            errorToThrow: HealthKitServiceError.queryFailed("HealthKit データの読み取りに失敗しました")
        )
        let errorStore = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: failingProvider
        )

        await errorStore.refreshHealthData()
        #expect(errorStore.isLoadingHealthKit == false)
        #expect(errorStore.healthKitErrorMessage == "HealthKit データの読み取りに失敗しました")
        #expect(errorStore.healthKitSettingsRowSummary == "データを取得できませんでした")
        let errorSnapshot = try #require(errorStore.healthDataSnapshot)
        #expect(errorSnapshot.metricSummaries.allSatisfy { summary in
            if case .failed = summary.status { return true }
            return false
        })

        // 2. HealthKit 非対応端末時
        let unavailableClient = MockHealthKitStoreClient(isHealthDataAvailable: false)
        let unavailableService = HealthKitService(client: unavailableClient)
        let unavailableStore = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: unavailableService
        )

        #expect(unavailableStore.isHealthKitAvailableOnDevice == false)
        #expect(unavailableStore.healthKitSettingsRowSummary == "この端末では利用不可")

        await unavailableStore.requestHealthKitAuthorizationAndFetch()
        #expect(unavailableClient.didRequestAuthorization == false)
        #expect(unavailableStore.healthKitErrorMessage == HealthKitServiceError.healthDataUnavailable.localizedDescription)
        #expect(unavailableStore.healthDataSnapshot?.metricSummaries.allSatisfy {
            $0.status == .unavailableOnDevice
        } == true)
    }

    // MARK: - Stage 4 Tests: 個人基準値計算 (PersonalBaselineCalculator)

    @Test func baselineCalculatorComputesMedianMADScaleAndExcludesTargetDayD() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let targetDate = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let targetDay = calendar.startOfDay(for: targetDate)

        // [D-14, D-1] のうち 10日分の HRV（偶数個：中央値 44.0, MAD 4.0）
        let hrvValues = [38.0, 40.0, 40.0, 42.0, 44.0, 44.0, 46.0, 48.0, 50.0, 52.0]
        var hrvSamples: [HealthMetricSample] = hrvValues.enumerated().map { index, value in
            let day = calendar.date(byAdding: .day, value: -(14 - index), to: targetDay)!
            return HealthMetricSample(
                kind: .hrv,
                measuredAt: calendar.date(byAdding: .hour, value: 7, to: day)!,
                value: value
            )
        }
        // 当日 D の極端値（999ms）と異常値（0, -5）は基準値に含まれないこと
        hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: makeDate(2026, 12, 15, 7, 0, calendar: calendar), value: 999.0))
        hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: makeDate(2026, 12, 14, 7, 0, calendar: calendar), value: 0.0))

        // 安静時心拍数 8日分（全て 60.0 -> MAD = 0 -> σ_min = 2.0 が適用される）
        let rhrSamples = (1...8).map { offset -> HealthMetricSample in
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            return HealthMetricSample(
                kind: .restingHeartRate,
                measuredAt: calendar.date(byAdding: .hour, value: 7, to: day)!,
                value: 60.0,
                isAppleWatchSource: true
            )
        }

        // 活動エネルギー 10日分（中央値 1000.0, MAD 20.0 -> σ_min = max(80, 0.15*1000) = 150.0）
        let windowDays = HealthDataProcessor.localDayWindow(referenceDate: targetDate, days: 15, calendar: calendar)
        var activeEnergyByDay: [Date: DailyActiveEnergySummary] = [:]
        for index in 0..<10 {
            let day = calendar.date(byAdding: .day, value: -(14 - index), to: targetDay)!
            let kcal = index < 5 ? 980.0 : 1020.0
            activeEnergyByDay[day] = DailyActiveEnergySummary(localDay: day, totalKilocalories: kcal)
        }

        // 主睡眠 6日分のみ（7日未満 -> 未確立）
        let sleepSegments = (1...6).map { offset -> RawSleepSegment in
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            let end = calendar.date(byAdding: .hour, value: 7, to: day)!
            let start = end.addingTimeInterval(-7 * 3600)
            return RawSleepSegment(startDate: start, endDate: end, category: .asleepCore)
        }

        let snapshot = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: targetDate,
            calendar: calendar,
            hrvSamples: hrvSamples,
            restingHeartRateSamples: rhrSamples,
            sleepSegments: sleepSegments,
            activeEnergyByDay: activeEnergyByDay,
            earliestAuthorizedDates: [:],
            metricErrors: [:]
        )

        let baseline = PersonalBaselineCalculator.calculate(
            from: snapshot,
            evaluationDate: targetDate,
            calendar: calendar
        )

        // HRV: 10日 -> 確立済み, M=44, MAD=4, S=1.4826*4=5.9304 (> 5.0)
        #expect(baseline.hrv.effectiveDaysCount == 10)
        #expect(baseline.hrv.status == .established)
        #expect(baseline.hrv.isUsable == true)
        #expect(abs((baseline.hrv.median ?? 0) - 44.0) < 0.0001)
        #expect(abs((baseline.hrv.mad ?? 0) - 4.0) < 0.0001)
        #expect(abs((baseline.hrv.scale ?? 0) - (1.4826 * 4.0)) < 0.0001)

        // RHR: 8日 -> 暫定, M=60, MAD=0, S=2.0 (ゼロ除算回避)
        #expect(baseline.restingHeartRate.effectiveDaysCount == 8)
        #expect(baseline.restingHeartRate.status == .provisional)
        #expect(baseline.restingHeartRate.isUsable == true)
        #expect(abs((baseline.restingHeartRate.median ?? 0) - 60.0) < 0.0001)
        #expect(abs((baseline.restingHeartRate.mad ?? -1) - 0.0) < 0.0001)
        #expect(abs((baseline.restingHeartRate.scale ?? 0) - 2.0) < 0.0001)

        // ActiveEnergy: 10日 -> M=1000, MAD=20, σ_min = 150.0 (> 1.4826*20 = 29.652)
        #expect(baseline.activeEnergy.effectiveDaysCount == 10)
        #expect(abs((baseline.activeEnergy.median ?? 0) - 1000.0) < 0.0001)
        #expect(abs((baseline.activeEnergy.sigmaMin ?? 0) - 150.0) < 0.0001)
        #expect(abs((baseline.activeEnergy.scale ?? 0) - 150.0) < 0.0001)

        // MainSleep: 6日 (<7日) -> 未確立・使用不可
        #expect(baseline.mainSleep.effectiveDaysCount == 6)
        #expect(baseline.mainSleep.status == .unestablished)
        #expect(baseline.mainSleep.isUsable == false)
        #expect(baseline.mainSleep.median == nil)
        #expect(windowDays.count == 15)
    }

    // MARK: - Stage 4 Tests: 潜在的疲労度 (FatigueEstimator)

    @Test func fatigueEstimatorComputesAllFourComponentsAndRespectsDirectionsAndRepresentativeRules() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let targetDay = calendar.startOfDay(for: evalDate)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: targetDay)!

        // 基準値: HRV=50(S=5), RHR=60(S=2), Sleep=7.0h(S=0.5), Active=400(S=80)
        // 当日D:
        // HRV: [-5, 0, 40, 45, 50] -> 有効値中央値 45 -> d=(50-45)/5=1.0 -> s_hrv=45
        // RHR: Watch [62, 64, 66] (中央値 64) + 非Watch [75] -> Watch優先 64 -> d=(64-60)/2=2.0 -> s_rhr=70
        // Sleep: 6.5h (Goal=8.0) -> d_base=(7-6.5)/0.5=1.0, d_goal=(8-6.5)/1=1.5 -> d=1.15 -> s_sleep=48.75
        // Activity(D-1): 560 kcal -> d=(560-400)/80=2.0 -> s_act=15+22*2=59
        // Total = round(0.30*45 + 0.25*70 + 0.30*48.75 + 0.15*59) = round(54.475) = 54
        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50.0,
            baselineRHR: 60.0,
            baselineSleepHours: 7.0,
            baselineActiveEnergy: 400.0,
            baselineAwakeMinutes: 15.0,
            todayHRVSamples: [
                HealthMetricSample(kind: .hrv, measuredAt: evalDate.addingTimeInterval(-3600), value: -5.0),
                HealthMetricSample(kind: .hrv, measuredAt: evalDate.addingTimeInterval(-3000), value: 0.0),
                HealthMetricSample(kind: .hrv, measuredAt: evalDate.addingTimeInterval(-2400), value: 40.0),
                HealthMetricSample(kind: .hrv, measuredAt: evalDate.addingTimeInterval(-1800), value: 45.0),
                HealthMetricSample(kind: .hrv, measuredAt: evalDate.addingTimeInterval(-1200), value: 50.0)
            ],
            todayRHRSamples: [
                HealthMetricSample(kind: .restingHeartRate, measuredAt: evalDate.addingTimeInterval(-3600), value: 62.0, isAppleWatchSource: true),
                HealthMetricSample(kind: .restingHeartRate, measuredAt: evalDate.addingTimeInterval(-2400), value: 64.0, isAppleWatchSource: true),
                HealthMetricSample(kind: .restingHeartRate, measuredAt: evalDate.addingTimeInterval(-1200), value: 66.0, isAppleWatchSource: true),
                HealthMetricSample(kind: .restingHeartRate, measuredAt: evalDate.addingTimeInterval(-600), value: 75.0, isAppleWatchSource: false)
            ],
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 560.0,
            calendarYesterday: yesterday
        )

        let baseline = PersonalBaselineCalculator.calculate(from: snapshot, evaluationDate: evalDate, calendar: calendar)
        let result = FatigueEstimator.estimate(
            from: snapshot,
            baseline: baseline,
            sleepGoalHours: 8.0,
            evaluationDate: evalDate,
            calendar: calendar
        )

        #expect(result.sufficiencyPercent == 100)
        #expect(result.sufficiencyStatus == .sufficient)
        #expect(result.overallStatus == .normal)
        #expect(result.missingItems.isEmpty)
        #expect(abs((result.subScores["hrv"] ?? -1) - 45.0) < 0.0001)
        #expect(abs((result.subScores["rhr"] ?? -1) - 70.0) < 0.0001)
        #expect(abs((result.subScores["sleep"] ?? -1) - 48.75) < 0.0001)
        #expect(abs((result.subScores["activity"] ?? -1) - 59.0) < 0.0001)
        #expect(result.score == 54)
        #expect(result.scoreLevel == .moderate)
    }

    @Test func fatigueActivityLowDoesNotWorsenScoreAndActivityAloneDoesNotProduceScore() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let targetDay = calendar.startOfDay(for: evalDate)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: targetDay)!

        // 1. 活動量が通常より低い場合 (200 < 400) -> d_act = 0 -> s_act = 15.0（悪化しない）
        let lowActivitySnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50.0,
            baselineRHR: 60.0,
            baselineSleepHours: 8.0,
            baselineActiveEnergy: 400.0,
            todayHRV: 50.0,
            todayRHR: 60.0,
            todayMainSleepHours: 8.0,
            yesterdayActiveEnergy: 200.0,
            calendarYesterday: yesterday
        )
        let baseline1 = PersonalBaselineCalculator.calculate(from: lowActivitySnapshot, evaluationDate: evalDate, calendar: calendar)
        let res1 = FatigueEstimator.estimate(from: lowActivitySnapshot, baseline: baseline1, sleepGoalHours: 8.0, evaluationDate: evalDate, calendar: calendar)
        #expect(abs((res1.subScores["activity"] ?? -1) - 15.0) < 0.0001)
        // 0.3*20 + 0.25*20 + 0.3*20 + 0.15*15 = 19.25 -> 19
        #expect(res1.score == 19)

        // 2. 活動量のみ利用可能・他すべて欠損 -> 充足度 15% (<70%) -> スコア非表示 nil
        let activityOnlySnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50.0,
            baselineRHR: 60.0,
            baselineSleepHours: 8.0,
            baselineActiveEnergy: 400.0,
            todayHRV: nil,
            todayRHR: nil,
            todayMainSleepHours: nil,
            yesterdayActiveEnergy: 900.0,
            calendarYesterday: yesterday
        )
        let baseline2 = PersonalBaselineCalculator.calculate(from: activityOnlySnapshot, evaluationDate: evalDate, calendar: calendar)
        let res2 = FatigueEstimator.estimate(from: activityOnlySnapshot, baseline: baseline2, sleepGoalHours: 8.0, evaluationDate: evalDate, calendar: calendar)
        #expect(res2.sufficiencyPercent == 15)
        #expect(res2.sufficiencyStatus == .insufficient)
        #expect(res2.score == nil)
    }

    // MARK: - Stage 4 Tests: 眠気リスク (SleepinessEstimator)

    @Test func sleepinessEstimatorHandlesAllComponentsAndWakePiecewiseAndAwakeMissingRule() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))

        // 起床時刻 06:00, 評価時刻 20:00 -> h = 14.0時間 (12超〜16区間: 25 + 6.25*(14-12) = 37.5)
        let evalDate14h = makeDate(2026, 12, 15, 20, 0, calendar: calendar)
        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate14h,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineSleepHours: 7.0,
            baselineAwakeMinutes: 15.0,
            todayMainSleepHours: 6.0,      // 00:00..06:00 -> 6.0h, 目標8.0 -> s_goal=65, s_base=70 -> s_recent=67.5
            todayAwakeMinutes: 25.0,       // hasAwakeMeasurement=true -> d=(25-15)/5=2 -> s_awake=70
            todayNapHours: 1.0,            // 昼寝 1.0h が 72h 合計に含まれること
            pastTwoDaysSleepHours: [6.0, 6.0], // 72h合計 = 6 + 6 + 6 + 1(昼寝) = 19.0h -> Δ_72h=5 -> s_72h=85
            wakeTimeHour: 6
        )

        let baseline = PersonalBaselineCalculator.calculate(from: snapshot, evaluationDate: evalDate14h, calendar: calendar)
        let result = SleepinessEstimator.estimate(
            from: snapshot,
            baseline: baseline,
            sleepGoalHours: 8.0,
            evaluationDate: evalDate14h,
            calendar: calendar
        )

        // 0.40*67.5 + 0.30*85.0 + 0.20*37.5 + 0.10*70.0 = 27.0 + 25.5 + 7.5 + 7.0 = 67.0
        #expect(result.sufficiencyPercent == 100)
        #expect(abs((result.subScores["recent_sleep"] ?? -1) - 67.5) < 0.0001)
        #expect(abs((result.subScores["sleep_debt_72h"] ?? -1) - 85.0) < 0.0001)
        #expect(abs((result.subScores["time_since_wake"] ?? -1) - 37.5) < 0.0001)
        #expect(abs((result.subScores["sleep_awake"] ?? -1) - 70.0) < 0.0001)
        #expect(result.score == 67)

        // 起床後経過時間の全区分線形チェック
        #expect(abs((SleepinessEstimator.wakeElapsedScore(hours: 8.0) ?? -1) - 20.0) < 0.0001)
        #expect(abs((SleepinessEstimator.wakeElapsedScore(hours: 12.0) ?? -1) - 25.0) < 0.0001)
        #expect(abs((SleepinessEstimator.wakeElapsedScore(hours: 14.0) ?? -1) - 37.5) < 0.0001)
        #expect(abs((SleepinessEstimator.wakeElapsedScore(hours: 16.0) ?? -1) - 50.0) < 0.0001)
        #expect(abs((SleepinessEstimator.wakeElapsedScore(hours: 18.0) ?? -1) - 75.0) < 0.0001)
        #expect(abs((SleepinessEstimator.wakeElapsedScore(hours: 22.0) ?? -1) - 100.0) < 0.0001)
        #expect(SleepinessEstimator.wakeElapsedScore(hours: 48.0) == 100.0)
        #expect(SleepinessEstimator.wakeElapsedScore(hours: 48.1) == nil)

        // 中断未計測（hasAwakeMeasurement == false）の場合は 0分とせず欠損扱い -> 充足度 90%
        let unmeasuredAwakeSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate14h,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineSleepHours: 7.0,
            baselineAwakeMinutes: 15.0,
            todayMainSleepHours: 6.0,
            todayAwakeMinutes: nil,
            todayNapHours: 1.0,
            pastTwoDaysSleepHours: [6.0, 6.0],
            wakeTimeHour: 6
        )
        let unmeasuredRes = SleepinessEstimator.estimate(
            from: unmeasuredAwakeSnapshot,
            baseline: baseline,
            sleepGoalHours: 8.0,
            evaluationDate: evalDate14h,
            calendar: calendar
        )
        #expect(unmeasuredRes.sufficiencyPercent == 90)
        #expect(unmeasuredRes.subScores["sleep_awake"] == nil)
        #expect(unmeasuredRes.missingItems.contains("睡眠中の中断（awake）"))
        // 再正規化: (0.4*67.5 + 0.3*85 + 0.2*37.5) / 0.9 = 60.0 / 0.9 = 66.6667 -> 67
        #expect(unmeasuredRes.score == 67)
    }

    // MARK: - Stage 4 Tests: データ充足度境界 & 再正規化 (§7.3全組み合わせ)

    @Test func fatigueSufficiencyCombinationsAndRenormalizationMatchSpec() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: evalDate))!

        func runCase(hrv: Double?, rhr: Double?, sleep: Double?, act: Double?) -> FatigueEstimateResult {
            let snapshot = makeDeterministicStage4Snapshot(
                evaluationDate: evalDate,
                calendar: calendar,
                baselineDaysCount: 10,
                baselineHRV: 50.0,
                baselineRHR: 60.0,
                baselineSleepHours: 7.0,
                baselineActiveEnergy: 400.0,
                todayHRV: hrv,
                todayRHR: rhr,
                todayMainSleepHours: sleep,
                yesterdayActiveEnergy: act,
                calendarYesterday: yesterday
            )
            let baseline = PersonalBaselineCalculator.calculate(from: snapshot, evaluationDate: evalDate, calendar: calendar)
            return FatigueEstimator.estimate(from: snapshot, baseline: baseline, sleepGoalHours: 8.0, evaluationDate: evalDate, calendar: calendar)
        }

        // 100% (4要素)
        let c100 = runCase(hrv: 45, rhr: 64, sleep: 6.5, act: 560)
        #expect(c100.sufficiencyPercent == 100)
        #expect(c100.sufficiencyStatus == .sufficient)
        #expect(c100.score == 54)

        // 85% (活動量のみ欠損 -> 十分境界)
        let c85 = runCase(hrv: 45, rhr: 64, sleep: 6.5, act: nil)
        #expect(c85.sufficiencyPercent == 85)
        #expect(c85.sufficiencyStatus == .sufficient)
        // (0.3*45 + 0.25*70 + 0.3*48.75) / 0.85 = 45.625 / 0.85 = 53.676 -> 54
        #expect(c85.score == 54)

        // 75% (RHRのみ欠損 -> 一部不足)
        let c75 = runCase(hrv: 45, rhr: nil, sleep: 6.5, act: 560)
        #expect(c75.sufficiencyPercent == 75)
        #expect(c75.sufficiencyStatus == .partial)
        // (0.3*45 + 0.3*48.75 + 0.15*59) / 0.75 = 36.975 / 0.75 = 49.3 -> 49
        #expect(c75.score == 49)

        // 70% (HRVのみ欠損 -> 70%境界、nilを0点にせず再正規化)
        let c70HrvMissing = runCase(hrv: nil, rhr: 64, sleep: 6.5, act: 560)
        #expect(c70HrvMissing.sufficiencyPercent == 70)
        #expect(c70HrvMissing.sufficiencyStatus == .partial)
        // (0.25*70 + 0.3*48.75 + 0.15*59) / 0.70 = 40.975 / 0.70 = 58.5357 -> 59 (0点補完なら 41 になってしまう)
        #expect(c70HrvMissing.score == 59)

        // 70% (主睡眠のみ欠損)
        let c70SleepMissing = runCase(hrv: 45, rhr: 64, sleep: nil, act: 560)
        #expect(c70SleepMissing.sufficiencyPercent == 70)
        #expect(c70SleepMissing.sufficiencyStatus == .partial)
        #expect(c70SleepMissing.score != nil)

        // 55% (HRV + 活動量欠損 -> 70%未満で非表示)
        let c55 = runCase(hrv: nil, rhr: 64, sleep: 6.5, act: nil)
        #expect(c55.sufficiencyPercent == 55)
        #expect(c55.sufficiencyStatus == .insufficient)
        #expect(c55.score == nil)

        // 30% (睡眠のみ利用可能 -> 非表示)
        let c30 = runCase(hrv: nil, rhr: nil, sleep: 6.5, act: nil)
        #expect(c30.sufficiencyPercent == 30)
        #expect(c30.sufficiencyStatus == .insufficient)
        #expect(c30.score == nil)
    }

    @Test func sleepinessSufficiencyCombinationsAndRenormalizationMatchSpec() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 20, 0, calendar: calendar)

        // 90% (睡眠中断のみ欠損)
        let s90Snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineSleepHours: 7.0,
            baselineAwakeMinutes: 15.0,
            todayMainSleepHours: 6.0,
            todayAwakeMinutes: nil,
            pastTwoDaysSleepHours: [7.0, 7.0],
            wakeTimeHour: 6
        )
        let s90Base = PersonalBaselineCalculator.calculate(from: s90Snapshot, evaluationDate: evalDate, calendar: calendar)
        let s90 = SleepinessEstimator.estimate(from: s90Snapshot, baseline: s90Base, sleepGoalHours: 8.0, evaluationDate: evalDate, calendar: calendar)
        #expect(s90.sufficiencyPercent == 90)
        #expect(s90.sufficiencyStatus == .sufficient)
        #expect(s90.score != nil)

        // 80% (起床後経過のみ欠損: 72hのみあり、当日主睡眠があるがwakeが48h超の場合はwakeがnilになるシナリオ)
        let oldWakeEval = makeDate(2026, 12, 18, 12, 0, calendar: calendar) // D-3 06:00 起床 -> 78h経過(>48h -> nil)
        let s80And70BaseSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineSleepHours: 7.0,
            baselineAwakeMinutes: 15.0,
            todayMainSleepHours: 6.0,
            todayAwakeMinutes: 25.0,
            pastTwoDaysSleepHours: [7.0, 7.0],
            wakeTimeHour: 6
        )
        // Wake time を 50時間前にしたスナップショットを作成（主睡眠自体は D 帰属のまま wake 経過時間だけ >48h は起こり得ないため、
        // 境界テストは最新主睡眠が D-2 06:00 (54h前) ＋ D には別指標…という代わりに
        // 当日Dの主睡眠なし (recent_sleep & awake nil) の場合は 30%+0% になる。
        // よって 80% / 70% は awake=nil ＆ wake=nil の代わりに recent_sleep(40%) + 72h(30%) + awake(10%) = 80% となる
        // 評価時刻が最新主睡眠終了から 49時間後のケース、および SleepinessEstimator.estimate の独立検証を行う）
        _ = oldWakeEval
        _ = s80And70BaseSnapshot

        // 当日主睡眠(06:00終了) + 72h + awake が揃い、評価時刻だけ起床後49時間 (12/17 07:00) にずらすのではなく、
        // SleepinessEstimator に直近主睡眠 D の評価対象日として 49h 後を渡すと wake=nil -> 40+30+10 = 80%、awakeも未計測なら 40+30 = 70%
        let eval49hAfterWake = makeDate(2026, 12, 17, 7, 0, calendar: calendar)
        let s80Snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineSleepHours: 7.0,
            baselineAwakeMinutes: 15.0,
            todayMainSleepHours: 6.0,
            todayAwakeMinutes: 25.0,
            pastTwoDaysSleepHours: [7.0, 7.0],
            wakeTimeHour: 6
        )
        // todayMainSleep を targetDay(12/17) の前々日(12/15) ではなく、12/17 の主睡眠が nil で、12/15 06:00 起床のケース：
        // recent_sleep=nil (0%), 72h=available (30%), wake=49h->nil (0%), awake=nil (0%) -> 30% (<70% -> 非表示)
        let s30Base = PersonalBaselineCalculator.calculate(from: s80Snapshot, evaluationDate: eval49hAfterWake, calendar: calendar)
        let s30Res = SleepinessEstimator.estimate(from: s80Snapshot, baseline: s30Base, sleepGoalHours: 8.0, evaluationDate: eval49hAfterWake, calendar: calendar)
        #expect(s30Res.sufficiencyPercent == 30)
        #expect(s30Res.score == nil)

        // 直近主睡眠のみ利用可能 (40%) -> 非表示
        let limitedEarliest = makeDate(2026, 12, 14, 0, 0, calendar: calendar) // 72h未満制限で72h nil
        let onlyRecentSleep = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: evalDate,
            calendar: calendar,
            hrvSamples: [],
            restingHeartRateSamples: [],
            sleepSegments: s80Snapshot.allSleepSessions.filter { $0.assignedLocalDay < calendar.startOfDay(for: evalDate) }.flatMap { session in
                [RawSleepSegment(startDate: session.startDate, endDate: session.endDate, category: .asleepCore)]
            } + [
                RawSleepSegment(
                    startDate: makeDate(2026, 12, 15, 0, 0, calendar: calendar),
                    endDate: makeDate(2026, 12, 15, 6, 0, calendar: calendar),
                    category: .asleepUnspecified
                )
            ],
            activeEnergyByDay: [:],
            earliestAuthorizedDates: [.sleep: limitedEarliest],
            metricErrors: [:]
        )
        // 40%(recent) + 20%(wake) = 60% (<70% -> 非表示)
        let onlyRecentBase = PersonalBaselineCalculator.calculate(from: onlyRecentSleep, evaluationDate: evalDate, calendar: calendar)
        let s60Res = SleepinessEstimator.estimate(from: onlyRecentSleep, baseline: onlyRecentBase, sleepGoalHours: 8.0, evaluationDate: evalDate, calendar: calendar)
        #expect(s60Res.sufficiencyPercent == 60)
        #expect(s60Res.score == nil)

        // ScoreSufficiencyEvaluator 直接境界チェック (80%, 70%, 40%)
        let eval80 = ScoreSufficiencyEvaluator.evaluate(components: [
            ScoreSufficiencyEvaluator.ComponentInput(id: "recent_sleep", weightPercent: 40, subScore: 60.0),
            ScoreSufficiencyEvaluator.ComponentInput(id: "sleep_debt_72h", weightPercent: 30, subScore: 80.0),
            ScoreSufficiencyEvaluator.ComponentInput(id: "time_since_wake", weightPercent: 20, subScore: nil),
            ScoreSufficiencyEvaluator.ComponentInput(id: "sleep_awake", weightPercent: 10, subScore: 50.0)
        ])
        #expect(eval80.sufficiencyPercent == 80)
        #expect(eval80.sufficiencyStatus == .partial)
        // (0.4*60 + 0.3*80 + 0.1*50) / 0.8 = 53 / 0.8 = 66.25 -> 66
        #expect(eval80.score == 66)

        let eval70 = ScoreSufficiencyEvaluator.evaluate(components: [
            ScoreSufficiencyEvaluator.ComponentInput(id: "recent_sleep", weightPercent: 40, subScore: 60.0),
            ScoreSufficiencyEvaluator.ComponentInput(id: "sleep_debt_72h", weightPercent: 30, subScore: 80.0),
            ScoreSufficiencyEvaluator.ComponentInput(id: "time_since_wake", weightPercent: 20, subScore: nil),
            ScoreSufficiencyEvaluator.ComponentInput(id: "sleep_awake", weightPercent: 10, subScore: nil)
        ])
        #expect(eval70.sufficiencyPercent == 70)
        #expect(eval70.sufficiencyStatus == .partial)
        // (0.4*60 + 0.3*80) / 0.7 = 48 / 0.7 = 68.5714 -> 69
        #expect(eval70.score == 69)

        let eval40 = ScoreSufficiencyEvaluator.evaluate(components: [
            ScoreSufficiencyEvaluator.ComponentInput(id: "recent_sleep", weightPercent: 40, subScore: 60.0),
            ScoreSufficiencyEvaluator.ComponentInput(id: "sleep_debt_72h", weightPercent: 30, subScore: nil),
            ScoreSufficiencyEvaluator.ComponentInput(id: "time_since_wake", weightPercent: 20, subScore: nil),
            ScoreSufficiencyEvaluator.ComponentInput(id: "sleep_awake", weightPercent: 10, subScore: nil)
        ])
        #expect(eval40.sufficiencyPercent == 40)
        #expect(eval40.sufficiencyStatus == .insufficient)
        #expect(eval40.score == nil)
    }

    // MARK: - Stage 4 Tests: Store統合・永続化・CASUAL・睡眠目標・本人補正・エラー処理

    @Test func storeEvaluatesSavesMultipleDailyRecordsReloadsAndHandlesCorrectionsAndSleepGoal() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let morningEval = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let eveningEval = makeDate(2026, 12, 15, 20, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: morningEval))!

        let morningSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: morningEval,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50.0,
            baselineRHR: 60.0,
            baselineSleepHours: 7.0,
            baselineActiveEnergy: 400.0,
            baselineAwakeMinutes: 15.0,
            todayHRV: 50.0,
            todayRHR: 60.0,
            todayMainSleepHours: 7.0,
            todayAwakeMinutes: 15.0,
            pastTwoDaysSleepHours: [7.0, 7.0],
            yesterdayActiveEnergy: 400.0,
            calendarYesterday: yesterday,
            wakeTimeHour: 6
        )

        let eveningSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: eveningEval,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50.0,
            baselineRHR: 60.0,
            baselineSleepHours: 7.0,
            baselineActiveEnergy: 400.0,
            baselineAwakeMinutes: 15.0,
            todayHRV: 40.0,
            todayRHR: 66.0,
            todayMainSleepHours: 7.0,
            todayAwakeMinutes: 15.0,
            pastTwoDaysSleepHours: [7.0, 7.0],
            yesterdayActiveEnergy: 400.0,
            calendarYesterday: yesterday,
            wakeTimeHour: 6
        )

        let provider = SequencedStubHealthDataProvider(snapshots: [morningSnapshot, eveningSnapshot])
        let suiteName = "ConditionMonitorTests.stage4Store.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: morningEval
        )

        // 1回目（朝）更新
        await store.refreshConditionData(referenceDate: morningEval, calendar: calendar)
        let morningFatigue = try #require(store.fatigueSnapshot.score)
        let morningSleepiness = try #require(store.sleepinessSnapshot.score)
        #expect(store.estimateHistory.count == 1)
        #expect(store.fatigueSnapshot.overallStatus == .normal)
        #expect(!store.fatigueSnapshot.reasonText.isEmpty)

        // 手動選択中の CASUAL メッセージが次の更新で勝手に上書きされないこと
        store.selectManualMessage("msg_full_power")
        let manualId = store.selectedCasualMessageId

        // 2回目（夜・同日複数回更新）-> 過去レコードを上書きせず2件目を保存
        await store.refreshConditionData(referenceDate: eveningEval, calendar: calendar)
        let eveningFatigue = try #require(store.fatigueSnapshot.score)
        #expect(eveningFatigue > morningFatigue)
        #expect(store.estimateHistory.count == 2)
        #expect(store.estimateHistory[1].fatigueScore == morningFatigue)
        #expect(store.estimateHistory[0].fatigueScore == eveningFatigue)
        #expect(store.dailyHistory.last?.evaluationCount == 2)

        // 手動メッセージが維持され、自動復帰で実状態メッセージへ戻ること
        #expect(store.isManualCasualMessage == true)
        #expect(store.activeCasualMessage.id == manualId)
        store.resetToAutoMessage()
        #expect(store.isManualCasualMessage == false)
        #expect(store.activeCasualMessage.id == store.autoSelectedCasualMessageId)

        // 本人補正を記録しても推定値・履歴は変わらないこと
        let scoreBeforeCorrection = store.fatigueSnapshot.score
        let historyCountBefore = store.estimateHistory.count
        store.recordCorrection(for: .fatigue, choice: .moreSevere, at: eveningEval)
        #expect(store.fatigueSnapshot.score == scoreBeforeCorrection)
        #expect(store.estimateHistory.count == historyCountBefore)
        #expect(store.correctionHistory.first?.estimatedScoreAtResponse == scoreBeforeCorrection)

        // 睡眠目標変更で即座に再計算されること（8.0h -> 6.5h に下げると眠気スコアが下がる）
        let sleepinessAtGoal8 = try #require(store.sleepinessSnapshot.score)
        store.sleepGoalHours = 6.5
        let sleepinessAtGoal65 = try #require(store.sleepinessSnapshot.score)
        #expect(sleepinessAtGoal65 < sleepinessAtGoal8)
        #expect(morningSleepiness >= 0)

        // SwiftData 永続化再読み込み：過去の推定結果が上書きされず復元されること
        let reloaded = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: eveningEval
        )
        #expect(reloaded.estimateHistory.count == 2)
        #expect(reloaded.estimateHistory[0].fatigueScore == eveningFatigue)
        #expect(reloaded.estimateHistory[1].fatigueScore == morningFatigue)
        #expect(reloaded.fatigueSnapshot.score == eveningFatigue)
        #expect(reloaded.hasFreshEvaluationResult == false)
        #expect(reloaded.correctionHistory.count == 1)
    }

    @Test func healthKitErrorPreservesPriorHistoryAndMarksFailureExplicitly() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t1 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t2 = makeDate(2026, 12, 15, 15, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t1))!

        let okSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t1,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50.0,
            baselineRHR: 60.0,
            baselineSleepHours: 7.0,
            baselineActiveEnergy: 400.0,
            todayHRV: 50.0,
            todayRHR: 60.0,
            todayMainSleepHours: 7.0,
            yesterdayActiveEnergy: 400.0,
            calendarYesterday: yesterday
        )

        let provider = SequencedStubHealthDataProvider(
            snapshots: [okSnapshot],
            failAfterIndex: 1,
            error: HealthKitServiceError.queryFailed("通信失敗テスト")
        )

        let suiteName = "ConditionMonitorTests.stage4Error.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t1
        )

        await store.refreshConditionData(referenceDate: t1, calendar: calendar)
        let firstScore = try #require(store.fatigueSnapshot.score)
        #expect(store.hasFreshEvaluationResult == true)
        #expect(store.estimateHistory.count == 1)

        // 2回目はエラー発生 -> 履歴を増やさず、前回日時を明示し hasFreshEvaluationResult == false にすること
        await store.refreshConditionData(referenceDate: t2, calendar: calendar)
        #expect(store.hasFreshEvaluationResult == false)
        #expect(store.evaluationErrorMessage == "通信失敗テスト")
        #expect(store.lastEvaluatedAt == t1)
        #expect(store.lastUpdatedAt == t1)
        #expect(store.fatigueSnapshot.score == firstScore)
        #expect(store.estimateHistory.count == 1)
        #expect(store.dataStatusSummary.contains("前回の評価"))
    }

    // MARK: - Stage 5 Tests: オンボーディング・共有・自動更新・名札連携準備

    @Test func onboardingStatePersistsAndRestoresNormalLaunchAfterCompletion() throws {
        let suiteName = "ConditionMonitorTests.onboardingPersist.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let firstStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(firstStore.hasCompletedOnboarding == false)
        #expect(firstStore.shouldShowOnboardingOnLaunch == true)

        firstStore.completeOnboarding()
        #expect(firstStore.hasCompletedOnboarding == true)
        #expect(firstStore.shouldShowOnboardingOnLaunch == false)

        let relaunchedStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(relaunchedStore.hasCompletedOnboarding == true)
        #expect(relaunchedStore.shouldShowOnboardingOnLaunch == false)
    }

    @Test func existingStage4UserSkipsOnboardingAutomaticallyWithoutErasingData() throws {
        let suiteName = "ConditionMonitorTests.existingUserMigration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        // Stage 4 の既存ユーザーデータ（hasCompletedOnboarding キー未設定の状態）を模擬
        defaults.set(DisplayMode.casual.rawValue, forKey: "condition_monitor.display_mode")
        defaults.set(7.5, forKey: "condition_monitor.sleep_goal_hours")

        let context = ModelContext(container)
        context.insert(UserProfileRecord(
            id: "primary",
            name: "既存 太郎",
            company: "既存建設",
            department: "安全部",
            title: "班長",
            updatedAt: .now
        ))
        context.insert(ConditionEstimateRecord(
            evaluatedAt: .now,
            targetDate: Calendar.current.startOfDay(for: .now),
            fatigueScore: 42,
            sleepinessScore: 35,
            fatigueLevelRaw: ScoreLevel.moderate.rawValue,
            sleepinessLevelRaw: ScoreLevel.slightlyLow.rawValue,
            fatigueOverallStatusRaw: OverallEvaluationStatus.normal.rawValue,
            sleepinessOverallStatusRaw: OverallEvaluationStatus.normal.rawValue,
            fatigueSufficiencyPercent: 100,
            sleepinessSufficiencyPercent: 100,
            fatigueMissingItems: [],
            sleepinessMissingItems: [],
            baselineSummaryText: "既存基準値",
            fatigueReasonText: "既存理由",
            sleepinessReasonText: "既存眠気理由",
            dataSummary: "既存サマリー",
            healthKitFetchedAt: .now
        ))
        try context.save()

        let migratedStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(migratedStore.hasCompletedOnboarding == true)
        #expect(migratedStore.shouldShowOnboardingOnLaunch == false)
        #expect(migratedStore.profile.trimmedName == "既存 太郎")
        #expect(migratedStore.estimateHistory.count == 1)
        #expect(migratedStore.displayMode == .casual)
        #expect(migratedStore.sleepGoalHours == 7.5)
    }

    @Test func onboardingProfileValidationRejectsBlankName() throws {
        let suiteName = "ConditionMonitorTests.onboardingValidation.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container)
        #expect(store.saveProfile(UserProfile(name: "  \n ", company: "会社", department: "部署", title: "役職")) == false)
        #expect(store.profile.trimmedName.isEmpty)
        #expect(store.saveProfile(UserProfile(name: "山田 花子", company: "", department: "工事部", title: "")) == true)
        #expect(store.profile.trimmedName == "山田 花子")
        #expect(store.profile.visibleOptionalFields == ["工事部"])
    }

    @Test func autoRefreshIntervalAndPreconditionsAreEnforced() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t10min = makeDate(2026, 12, 15, 9, 10, calendar: calendar)
        let t35min = makeDate(2026, 12, 15, 9, 35, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let snapshot1 = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 50,
            todayRHR: 60,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )
        let snapshot2 = makeDeterministicStage4Snapshot(
            evaluationDate: t35min,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 42,
            todayRHR: 65,
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 450,
            calendarYesterday: yesterday
        )

        let provider = SequencedStubHealthDataProvider(snapshots: [snapshot1, snapshot2])
        let suiteName = "ConditionMonitorTests.autoRefreshInterval.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )

        // オンボーディング未完了・権限未要求の間は自動更新を実行しない
        #expect(store.shouldPerformAutoRefresh(at: t0) == false)
        #expect(await store.performAutoRefreshIfNeeded(now: t0, calendar: calendar) == false)

        // オンボーディング完了 + 初回手動取得で t0 の取得を記録
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .onboarding)
        #expect(store.hasRequestedHealthKitAuthorization == true)
        #expect(store.lastHealthKitFetchDate == t0)

        // 10分後は30分未満のため自動更新しない
        #expect(store.shouldPerformAutoRefresh(at: t10min) == false)
        #expect(await store.performAutoRefreshIfNeeded(now: t10min, calendar: calendar) == false)
        #expect(store.estimateHistory.count == 1)

        // 35分後は30分以上経過しているため自動更新が実行される
        #expect(store.shouldPerformAutoRefresh(at: t35min) == true)
        #expect(await store.performAutoRefreshIfNeeded(now: t35min, calendar: calendar) == true)
        #expect(store.lastRefreshTrigger == .automatic)
        #expect(store.lastAutoRefreshAttemptDate == t35min)
        #expect(store.lastHealthKitFetchDate == t35min)
        #expect(store.estimateHistory.count == 2)
    }

    @Test func autoRefreshPreventsConcurrentExecutionAndSkipsDuplicateRecords() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t40 = makeDate(2026, 12, 15, 9, 40, calendar: calendar)
        let t90 = makeDate(2026, 12, 15, 10, 30, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 50,
            todayRHR: 60,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )

        let slowProvider = SlowStubHealthDataProvider(snapshot: snapshot, delayNanoseconds: 120_000_000)
        let suiteName = "ConditionMonitorTests.autoConcurrency.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: slowProvider,
            now: t0
        )
        store.completeOnboarding()
        store.hasRequestedHealthKitAuthorization = true

        // 同時に2回自動更新を起動しても 1回のみ実行されること
        async let firstRun = store.performAutoRefreshIfNeeded(now: t0, calendar: calendar)
        async let secondRun = store.performAutoRefreshIfNeeded(now: t0, calendar: calendar)
        let results = await (firstRun, secondRun)
        #expect(results.0 == true)
        #expect(results.1 == false)
        #expect(slowProvider.fetchCount == 1)
        #expect(store.estimateHistory.count == 1)

        // 同日かつ内容が完全に同一の自動更新では不要な履歴レコードを増やさないこと
        let didRunAt40 = await store.performAutoRefreshIfNeeded(now: t40, calendar: calendar)
        #expect(didRunAt40 == true)
        #expect(slowProvider.fetchCount == 2)
        #expect(store.estimateHistory.count == 1)

        // 手動更新の場合は同日更新履歴として明示記録されること
        await store.refreshConditionData(referenceDate: t90, calendar: calendar, trigger: .manual)
        #expect(store.estimateHistory.count == 2)
    }

    @Test func autoRefreshFailureProtectsPriorHistoryAndDoesNotOverwriteScores() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t45 = makeDate(2026, 12, 15, 9, 45, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let okSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 46,
            todayRHR: 63,
            todayMainSleepHours: 6.8,
            yesterdayActiveEnergy: 420,
            calendarYesterday: yesterday
        )

        let provider = SequencedStubHealthDataProvider(
            snapshots: [okSnapshot],
            failAfterIndex: 1,
            error: HealthKitServiceError.queryFailed("自動更新テストエラー")
        )
        let suiteName = "ConditionMonitorTests.autoError.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        let initialScore = try #require(store.fatigueSnapshot.score)
        #expect(store.estimateHistory.count == 1)

        // 45分後の自動更新が失敗しても、過去履歴件数・スコア・評価日時は保護される
        let didRun = await store.performAutoRefreshIfNeeded(now: t45, calendar: calendar)
        #expect(didRun == true)
        #expect(store.isAutoRefreshing == false)
        #expect(store.isLoadingHealthKit == false)
        #expect(store.hasFreshEvaluationResult == false)
        #expect(store.fatigueSnapshot.score == initialScore)
        #expect(store.estimateHistory.count == 1)
        #expect(store.lastEvaluatedAt == t0)
        #expect(store.dataStatusSummary.contains("自動更新エラー"))
    }

    @Test func casualSharePayloadExcludesHealthNumbersAndDefaultProfileInfo() throws {
        let message = CasualMessageItem(
            id: "msg_eco_mode",
            text: "本日は省エネモードで営業中。",
            stateKey: "medium_high",
            stateDescription: "疲労中程度・眠気高め",
            isFavorite: false
        )
        let profile = UserProfile(
            name: "田中 健太",
            company: "東京建設株式会社",
            department: "安全管理部",
            title: "現場監督"
        )

        // 既定：氏名・所属・健康数値を含まない
        let defaultPayload = CasualShareContentBuilder.buildPayload(
            message: message,
            profile: profile
        )
        #expect(defaultPayload.messageText == "本日は省エネモードで営業中。")
        #expect(defaultPayload.includeName == false)
        #expect(defaultPayload.includeAffiliation == false)
        #expect(defaultPayload.displayName == nil)
        #expect(defaultPayload.affiliationLines.isEmpty)
        #expect(defaultPayload.shareText.contains("本日は省エネモードで営業中。"))
        #expect(!defaultPayload.shareText.contains("田中 健太"))
        #expect(!defaultPayload.shareText.contains("東京建設株式会社"))
        #expect(!defaultPayload.shareText.contains("疲労度"))
        #expect(!defaultPayload.shareText.contains("眠気リスク"))
        #expect(!defaultPayload.shareText.contains("HRV"))
        #expect(defaultPayload.shareText.rangeOfCharacter(from: .decimalDigits) == nil)

        // 明示選択時のみ氏名・所属を含め、依然として健康数値は含まない
        let optInPayload = CasualShareContentBuilder.buildPayload(
            message: message,
            profile: profile,
            includeName: true,
            includeAffiliation: true
        )
        #expect(optInPayload.displayName == "田中 健太")
        #expect(optInPayload.affiliationLines == ["東京建設株式会社", "安全管理部", "現場監督"])
        #expect(optInPayload.shareText.contains("田中 健太"))
        #expect(optInPayload.shareText.contains("東京建設株式会社 / 安全管理部 / 現場監督"))
        #expect(optInPayload.shareText.rangeOfCharacter(from: .decimalDigits) == nil)
    }

    @Test func nameTagPayloadsHandleBusinessCasualNilScoresAndStaleness() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t30m = makeDate(2026, 12, 15, 9, 30, calendar: calendar)
        let t2h = makeDate(2026, 12, 15, 11, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let suiteName = "ConditionMonitorTests.nameTagStage5.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        // 1. nil スコア時：0点や架空数値を表示せず "—" 扱い＋未評価判定
        let emptyStore = MockConditionStore(userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults), modelContainer: container, now: t0)
        emptyStore.saveProfile(UserProfile(name: "名札 テスト", company: "", department: "技術部", title: ""))
        let emptyBusiness = emptyStore.buildNameTagPayload(displayMode: .business)
        #expect(emptyBusiness.fatigueScore == nil)
        #expect(emptyBusiness.sleepinessScore == nil)
        #expect(emptyBusiness.businessFatigueDisplayText.contains("—"))
        #expect(!emptyBusiness.businessFatigueDisplayText.contains("0"))
        #expect(emptyBusiness.businessSleepinessDisplayText.contains("—"))
        #expect(emptyBusiness.stalenessBadgeText(relativeTo: t0, hasEvaluatedData: false)?.contains("未評価") == true)

        // 2. 実推定反映後：BUSINESS は数値あり、CASUAL は健康数値 nil・メッセージのみ、鮮度判定も正確
        let okSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 44,
            todayRHR: 64,
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 500,
            calendarYesterday: yesterday
        )
        let provider = SequencedStubHealthDataProvider(snapshots: [okSnapshot])
        let activeStore = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        await activeStore.refreshConditionData(referenceDate: t0, calendar: calendar)

        let businessPayload = activeStore.buildNameTagPayload(displayMode: .business)
        let casualPayload = activeStore.buildNameTagPayload(displayMode: .casual)

        #expect(businessPayload.fatigueScore != nil)
        #expect(businessPayload.sleepinessScore != nil)
        #expect(businessPayload.updatedAt == t0)

        #expect(casualPayload.displayMode == .casual)
        #expect(casualPayload.fatigueScore == nil)
        #expect(casualPayload.sleepinessScore == nil)
        #expect(casualPayload.fatigueLevelText == nil)
        #expect(casualPayload.sleepinessLevelText == nil)
        #expect(!casualPayload.casualMessageText.isEmpty)

        // 30分後は最新（nil）、2時間後は「古い情報」警告
        #expect(businessPayload.isStale(relativeTo: t30m) == false)
        #expect(businessPayload.stalenessBadgeText(relativeTo: t30m, hasEvaluatedData: true) == nil)
        #expect(businessPayload.isStale(relativeTo: t2h) == true)
        #expect(businessPayload.stalenessBadgeText(relativeTo: t2h, hasEvaluatedData: true)?.contains("古い情報") == true)
    }

    // MARK: - Stage 6 Tests: HealthKit Observer & Background Delivery

    @MainActor
    @Test func stage6ObserverQueriesAreNotDuplicatedAcrossRepeatedRegistrations() throws {
        let suiteName = "ConditionMonitorTests.stage6Dedup.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let client = MockObserverHealthKitStoreClient(isHealthDataAvailable: true)
        let service = HealthKitService(client: client)
        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service
        )

        // 起動直後 + フォアグラウンド復帰などを想定して複数回呼び出しても重複登録されないこと
        store.startHealthKitBackgroundObservation()
        store.ensureHealthKitObserversRegistered()
        store.ensureHealthKitObserversRegistered()

        #expect(client.startObserverCallCount == 4)
        #expect(Set(client.startedObserverKinds) == Set(HealthKitMetricKind.allCases))
        #expect(store.observationSnapshot.observerState == .registered)
        #expect(store.observationSnapshot.registeredObserverCount == 4)

        // stopObservingChanges 後は再登録できること
        service.stopObservingChanges()
        #expect(client.stopObserverCallCount == 4)
        #expect(service.currentObservationSnapshot().observerState == .notRegistered)

        store.startHealthKitBackgroundObservation()
        #expect(client.startObserverCallCount == 8)
        #expect(store.observationSnapshot.registeredObserverCount == 4)

        // HealthKit 非対応端末では登録を行わないこと
        let unavailableClient = MockObserverHealthKitStoreClient(isHealthDataAvailable: false)
        let unavailableService = HealthKitService(client: unavailableClient)
        let unavailableStore = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: unavailableService
        )
        unavailableStore.startHealthKitBackgroundObservation()
        #expect(unavailableClient.startObserverCallCount == 0)
        #expect(unavailableStore.observationSnapshot.observerState == .unavailable)
    }

    @MainActor
    @Test func stage6BackgroundDeliveryRegistrationSuccessUpdatesState() async throws {
        let suiteName = "ConditionMonitorTests.stage6BDSuccess.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let client = MockObserverHealthKitStoreClient(isHealthDataAvailable: true)
        let service = HealthKitService(client: client)
        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service
        )

        await store.requestHealthKitAuthorizationAndFetch()

        #expect(client.enableBackgroundDeliveryCalls.count == 4)
        #expect(client.enableBackgroundDeliveryCalls.allSatisfy { $0.frequency == .hourly })
        #expect(store.observationSnapshot.isBackgroundDeliveryEntitlementAvailable == true)
        #expect(store.observationSnapshot.overallBackgroundDeliveryStatusText == "登録済み（4指標）")

        for kind in HealthKitMetricKind.allCases {
            let metricState = try #require(store.observationSnapshot.metricStates[kind])
            #expect(metricState.isObserverRegistered == true)
            #expect(metricState.backgroundDeliveryStatus == .enabled(frequencyLabel: HealthKitUpdateFrequency.hourly.displayLabel))
        }

        await store.disableHealthKitBackgroundDelivery()
        #expect(client.disableBackgroundDeliveryKinds.count == 4)
        #expect(store.observationSnapshot.overallBackgroundDeliveryStatusText == "無効")
    }

    @MainActor
    @Test func stage6BackgroundDeliveryRegistrationFailureRecordsErrorAndKeepsForegroundRefreshWorking() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let suiteName = "ConditionMonitorTests.stage6BDFail.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        // 1. OS側の enableBackgroundDelivery が一部/全指標で失敗する場合
        let client = MockObserverHealthKitStoreClient(
            isHealthDataAvailable: true,
            hrvSamples: [HealthMetricSample(kind: .hrv, measuredAt: t0.addingTimeInterval(-1800), value: 48)],
            rhrSamples: [HealthMetricSample(kind: .restingHeartRate, measuredAt: t0.addingTimeInterval(-1800), value: 60, isAppleWatchSource: true)],
            activeEnergyByDay: [yesterday: DailyActiveEnergySummary(localDay: yesterday, totalKilocalories: 450)]
        )
        client.enableBackgroundDeliveryErrorByKind = [
            .hrv: HealthKitServiceError.queryFailed("Entitlement authorization missing on profile")
        ]
        let service = HealthKitService(client: client)
        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service,
            now: t0
        )

        await store.requestHealthKitAuthorizationAndFetch(referenceDate: t0, calendar: calendar)

        let hrvObsState = try #require(store.observationSnapshot.metricStates[.hrv])
        if case .failed(let reason) = hrvObsState.backgroundDeliveryStatus {
            #expect(reason.contains("Entitlement"))
        } else {
            Issue.record("Expected failed background delivery status for HRV")
        }
        #expect(store.observationSnapshot.metricStates[.sleep]?.backgroundDeliveryStatus == .enabled(frequencyLabel: HealthKitUpdateFrequency.hourly.displayLabel))
        // 既存のフォアグラウンド更新は維持されること
        await store.refreshConditionData(referenceDate: t0.addingTimeInterval(600), calendar: calendar, trigger: .manual)
        #expect(store.lastHealthKitFetchDate != nil)
        #expect(store.healthKitErrorMessage == nil)

        // 2. Entitlement 自体が利用不可な構成でもクラッシュせずフォアグラウンド更新が継続すること
        let noEntitlementClient = MockObserverHealthKitStoreClient(isHealthDataAvailable: true)
        let noEntitlementService = HealthKitService(
            client: noEntitlementClient,
            isBackgroundDeliveryEntitlementAvailable: false,
            backgroundDeliveryCapabilityDescription: "Personal Team プロファイルに Background Delivery entitlement が含まれていません。"
        )
        let noEntitlementStore = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: noEntitlementService,
            now: t0
        )
        await noEntitlementStore.requestHealthKitAuthorizationAndFetch(referenceDate: t0, calendar: calendar)
        #expect(noEntitlementClient.enableBackgroundDeliveryCalls.isEmpty)
        #expect(noEntitlementStore.observationSnapshot.isBackgroundDeliveryEntitlementAvailable == false)
        #expect(noEntitlementStore.observationSnapshot.overallBackgroundDeliveryStatusText == "利用不可")
    }

    @MainActor
    @Test func stage6ObserverNotificationTriggersExistingFetchAndScoringFlow() async throws {
        let calendar = Calendar.current
        let t0 = Date.now
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!
        let wakeHour = calendar.component(.hour, from: t0) >= 7 ? 6 : 0

        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 44,
            todayRHR: 64,
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 500,
            calendarYesterday: yesterday,
            wakeTimeHour: wakeHour
        )

        let client = MockObserverHealthKitStoreClient(isHealthDataAvailable: true)
        client.configureSamples(from: snapshot)
        let service = HealthKitService(client: client)

        let suiteName = "ConditionMonitorTests.stage6TriggerFlow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service,
            now: t0
        )
        store.completeOnboarding()
        store.hasRequestedHealthKitAuthorization = true
        store.startHealthKitBackgroundObservation()

        let completed = CompletionCounter()
        client.simulateNotification(for: .hrv) {
            completed.increment()
        }

        // Observer 経由の非同期更新と Completion Handler 完了を待機
        for _ in 0..<50 {
            if completed.count > 0 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(completed.count == 1)
        #expect(client.fetchHRVCallCount == 1)
        #expect(store.lastRefreshTrigger == .healthKitObserver)
        #expect(store.lastObserverNotificationDate != nil)
        #expect(store.lastObserverRefreshDate != nil)
        #expect(store.lastObserverRefreshSucceeded == true)
        #expect(store.fatigueSnapshot.score != nil)
        #expect(store.sleepinessSnapshot.score != nil)
        #expect(store.estimateHistory.count == 1)
    }

    @MainActor
    @Test func stage6ObserverRefreshIsNotBlockedByThirtyMinuteAutoRefreshInterval() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t5 = makeDate(2026, 12, 15, 9, 5, calendar: calendar) // 5分後 (< 30分)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let firstSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 50,
            todayRHR: 60,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )
        let secondSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t5,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 36,
            todayRHR: 68,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )

        let provider = CountingSequencedStubHealthDataProvider(snapshots: [firstSnapshot, secondSnapshot])
        let suiteName = "ConditionMonitorTests.stage6Bypass30m.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        let initialFatigue = try #require(store.fatigueSnapshot.score)
        #expect(provider.fetchCount == 1)

        // 5分後のライフサイクル自動更新は30分制限でスキップされること
        let autoRan = await store.performAutoRefreshIfNeeded(now: t5, calendar: calendar)
        #expect(autoRan == false)
        #expect(provider.fetchCount == 1)

        // 同じ5分後でも Observer 通知起点の更新は30分制限で妨げられないこと
        let completionCounter = CompletionCounter()
        await store.handleHealthKitObserverNotification(
            for: .hrv,
            error: nil,
            receivedAt: t5,
            calendar: calendar,
            completion: { completionCounter.increment() }
        )

        #expect(completionCounter.count == 1)
        #expect(provider.fetchCount == 2)
        #expect(store.lastRefreshTrigger == .healthKitObserver)
        #expect(store.lastObserverRefreshSucceeded == true)
        #expect(store.fatigueSnapshot.score != initialFatigue)
    }

    @MainActor
    @Test func stage6ConcurrentObserverNotificationsCoalesceIntoSingleFollowUpRefresh() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 48,
            todayRHR: 62,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 420,
            calendarYesterday: yesterday
        )

        let gatedProvider = GatedObserverStubHealthDataProvider(snapshot: snapshot)
        let suiteName = "ConditionMonitorTests.stage6Coalesce.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: gatedProvider,
            now: t0
        )
        store.completeOnboarding()
        store.hasRequestedHealthKitAuthorization = true

        // 1回目の更新を開始して途中で止める
        let firstTask = Task {
            await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        }
        await gatedProvider.waitUntilFetchStarted(count: 1)
        #expect(store.isLoadingHealthKit == true)

        // 更新中に4つの指標から連続で Observer 通知が届いても無制限にキューイングされないこと
        let c1 = CompletionCounter()
        let c2 = CompletionCounter()
        let c3 = CompletionCounter()
        let c4 = CompletionCounter()

        await store.handleHealthKitObserverNotification(for: .hrv, error: nil, receivedAt: t0.addingTimeInterval(1), calendar: calendar) { c1.increment() }
        await store.handleHealthKitObserverNotification(for: .restingHeartRate, error: nil, receivedAt: t0.addingTimeInterval(2), calendar: calendar) { c2.increment() }
        await store.handleHealthKitObserverNotification(for: .sleep, error: nil, receivedAt: t0.addingTimeInterval(3), calendar: calendar) { c3.increment() }
        await store.handleHealthKitObserverNotification(for: .activeEnergy, error: nil, receivedAt: t0.addingTimeInterval(4), calendar: calendar) { c4.increment() }

        #expect(gatedProvider.fetchCount == 1)
        // まとめられた追加更新が完了するまで待機中
        #expect(c1.count == 0)

        // 1回目の fetch を解放し、続いてまとめられた 1 回分の追従 fetch も解放する
        gatedProvider.releaseNextFetch()
        await gatedProvider.waitUntilFetchStarted(count: 2)
        gatedProvider.releaseNextFetch()
        await firstTask.value

        // 合計2回（初回1回 + まとめ追従1回）のみ実行され、5回実行されないこと
        #expect(gatedProvider.fetchCount == 2)
        #expect(c1.count == 1)
        #expect(c2.count == 1)
        #expect(c3.count == 1)
        #expect(c4.count == 1)
        #expect(store.lastRefreshTrigger == .healthKitObserver)
    }

    @MainActor
    @Test func stage6ObserverRefreshFailurePreservesPriorScoresAndHistory() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t1 = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let okSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 44,
            todayRHR: 64,
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 500,
            calendarYesterday: yesterday
        )

        let provider = CountingSequencedStubHealthDataProvider(
            snapshots: [okSnapshot],
            failAfterIndex: 1,
            error: HealthKitServiceError.queryFailed("バックグラウンド取得タイムアウト")
        )
        let suiteName = "ConditionMonitorTests.stage6FailurePreserve.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)

        let initialFatigue = try #require(store.fatigueSnapshot.score)
        let initialSleepiness = try #require(store.sleepinessSnapshot.score)
        #expect(store.estimateHistory.count == 1)

        let completionCounter = CompletionCounter()
        await store.handleHealthKitObserverNotification(
            for: .restingHeartRate,
            error: nil,
            receivedAt: t1,
            calendar: calendar,
            completion: { completionCounter.increment() }
        )

        #expect(completionCounter.count == 1)
        #expect(store.fatigueSnapshot.score == initialFatigue)
        #expect(store.sleepinessSnapshot.score == initialSleepiness)
        #expect(store.estimateHistory.count == 1)
        #expect(store.lastEvaluatedAt == t0)
        #expect(store.lastObserverRefreshSucceeded == false)
        #expect(store.lastObserverRefreshErrorMessage?.contains("タイムアウト") == true)
        #expect(store.dataStatusSummary.contains("バックグラウンド検知エラー"))
    }

    @MainActor
    @Test func stage6RepeatedIdenticalObserverEvaluationsSuppressDuplicateHistory() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t1 = makeDate(2026, 12, 15, 9, 10, calendar: calendar)
        let t2 = makeDate(2026, 12, 15, 9, 20, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let sameSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 48,
            todayRHR: 61,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )

        let provider = CountingSequencedStubHealthDataProvider(snapshots: [sameSnapshot, sameSnapshot, sameSnapshot])
        let suiteName = "ConditionMonitorTests.stage6SameHistory.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        #expect(store.estimateHistory.count == 1)

        // 同一内容の Observer 通知が短時間に複数回届いても履歴が重複増殖しないこと
        await store.handleHealthKitObserverNotification(for: .hrv, error: nil, receivedAt: t1, calendar: calendar) {}
        await store.handleHealthKitObserverNotification(for: .activeEnergy, error: nil, receivedAt: t2, calendar: calendar) {}

        #expect(provider.fetchCount == 3)
        #expect(store.estimateHistory.count == 1)
        #expect(store.lastObserverRefreshSucceeded == true)
    }

    @MainActor
    @Test func stage6ChangedDataViaObserverInsertsNewHistoryRecordIncludingDeletions() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let t1 = makeDate(2026, 12, 15, 11, 0, calendar: calendar)
        let t2 = makeDate(2026, 12, 15, 12, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let snapshot1 = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 50,
            todayRHR: 60,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )
        // データ追加・更新によりスコアが変化したケース
        let snapshot2 = makeDeterministicStage4Snapshot(
            evaluationDate: t1,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 35,
            todayRHR: 70,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )
        // データ削除を想定し当日 HRV / RHR がなくなったケース（0 を代入せず欠損扱い・充足度低下で再計算）
        let snapshot3Deleted = makeDeterministicStage4Snapshot(
            evaluationDate: t2,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: nil,
            todayRHR: nil,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 400,
            calendarYesterday: yesterday
        )

        let provider = CountingSequencedStubHealthDataProvider(snapshots: [snapshot1, snapshot2, snapshot3Deleted])
        let suiteName = "ConditionMonitorTests.stage6ChangedHistory.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        let score1 = try #require(store.fatigueSnapshot.score)
        #expect(store.estimateHistory.count == 1)

        // スコア変化時は新しい履歴が保存されること
        await store.handleHealthKitObserverNotification(for: .hrv, error: nil, receivedAt: t1, calendar: calendar) {}
        let score2 = try #require(store.fatigueSnapshot.score)
        #expect(score2 != score1)
        #expect(store.estimateHistory.count == 2)

        // 削除により充足度が変化した場合も再計算・履歴保存されること（0代入による低スコアではなく充足度不足）
        await store.handleHealthKitObserverNotification(for: .hrv, error: nil, receivedAt: t2, calendar: calendar) {}
        #expect(store.estimateHistory.count == 3)
        #expect(store.fatigueSnapshot.score == nil)
        #expect(store.fatigueSnapshot.sufficiencyPercent == 45)
    }

    @MainActor
    @Test func stage6ObserverCompletionHandlerIsCalledOnceOnSuccessFailureAndObserverError() async throws {
        // 1. OnceCompletionBox の 1 回のみ実行保証 & deinit フォールバック保証
        let directCounter = CompletionCounter()
        let box = OnceCompletionBox {
            directCounter.increment()
        }
        box.completeOnce()
        box.completeOnce()
        box.completeOnce()
        #expect(directCounter.count == 1)

        let deinitCounter = CompletionCounter()
        do {
            let scopedBox = OnceCompletionBox {
                deinitCounter.increment()
            }
            _ = scopedBox
        }
        #expect(deinitCounter.count == 1)

        // 2. Observer 自体のエラー / オンボーディング未完了 / 取得成功 / 取得失敗すべてで 1 回呼ばれること
        let suiteName = "ConditionMonitorTests.stage6Completion.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let failProvider = StubErrorHealthDataProvider(
            isHealthDataAvailable: true,
            errorToThrow: HealthKitServiceError.queryFailed("read failed")
        )
        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: failProvider
        )

        // オンボーディング未完了時でも Completion Handler は 1 回呼ばれる
        let preOnboardingCounter = CompletionCounter()
        await store.handleHealthKitObserverNotification(for: .sleep, error: nil) {
            preOnboardingCounter.increment()
        }
        #expect(preOnboardingCounter.count == 1)

        store.completeOnboarding()

        // Observer 自身がエラーを返した場合でも 1 回呼ばれる
        let observerErrorCounter = CompletionCounter()
        await store.handleHealthKitObserverNotification(
            for: .sleep,
            error: HealthKitServiceError.queryFailed("observer failed")
        ) {
            observerErrorCounter.increment()
        }
        #expect(observerErrorCounter.count == 1)
        #expect(store.lastObserverRefreshSucceeded == false)

        // 取得処理中にエラーが起きた場合でも 1 回呼ばれる
        let fetchErrorCounter = CompletionCounter()
        await store.handleHealthKitObserverNotification(for: .hrv, error: nil) {
            fetchErrorCounter.increment()
        }
        #expect(fetchErrorCounter.count == 1)
        #expect(store.lastObserverRefreshSucceeded == false)
    }

    // MARK: - Test Helpers

    private func makeDeterministicStage4Snapshot(
        evaluationDate: Date,
        calendar: Calendar,
        baselineDaysCount: Int,
        baselineHRV: Double? = nil,
        baselineRHR: Double? = nil,
        baselineSleepHours: Double? = nil,
        baselineActiveEnergy: Double? = nil,
        baselineAwakeMinutes: Double? = nil,
        todayHRV: Double? = nil,
        todayHRVSamples: [HealthMetricSample]? = nil,
        todayRHR: Double? = nil,
        todayRHRSamples: [HealthMetricSample]? = nil,
        todayMainSleepHours: Double? = nil,
        todayAwakeMinutes: Double? = nil,
        todayNapHours: Double? = nil,
        pastTwoDaysSleepHours: [Double] = [],
        yesterdayActiveEnergy: Double? = nil,
        calendarYesterday: Date? = nil,
        wakeTimeHour: Int = 6
    ) -> HealthDataSnapshot {
        let targetDay = calendar.startOfDay(for: evaluationDate)
        var hrvSamples: [HealthMetricSample] = []
        var rhrSamples: [HealthMetricSample] = []
        var sleepSegments: [RawSleepSegment] = []
        var energyByDay: [Date: DailyActiveEnergySummary] = [:]

        for offset in 1...max(1, baselineDaysCount) {
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            let sampleTime = calendar.date(byAdding: .hour, value: wakeTimeHour, to: day)!

            if let baselineHRV {
                hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: sampleTime, value: baselineHRV))
            }
            if let baselineRHR {
                rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: sampleTime, value: baselineRHR, isAppleWatchSource: true))
            }

            let sleepHoursForDay: Double?
            if offset == 1 && pastTwoDaysSleepHours.count >= 1 {
                sleepHoursForDay = pastTwoDaysSleepHours[0]
            } else if offset == 2 && pastTwoDaysSleepHours.count >= 2 {
                sleepHoursForDay = pastTwoDaysSleepHours[1]
            } else {
                sleepHoursForDay = baselineSleepHours
            }

            if let sleepHoursForDay {
                let end = calendar.date(byAdding: .hour, value: wakeTimeHour, to: day)!
                if let baselineAwakeMinutes, baselineAwakeMinutes > 0 {
                    let totalSpan = sleepHoursForDay * 3600 + baselineAwakeMinutes * 60
                    let start = end.addingTimeInterval(-totalSpan)
                    let mid = start.addingTimeInterval(sleepHoursForDay * 1800)
                    let awakeEnd = mid.addingTimeInterval(baselineAwakeMinutes * 60)
                    sleepSegments.append(RawSleepSegment(startDate: start, endDate: mid, category: .asleepCore))
                    sleepSegments.append(RawSleepSegment(startDate: mid, endDate: awakeEnd, category: .awake))
                    sleepSegments.append(RawSleepSegment(startDate: awakeEnd, endDate: end, category: .asleepCore))
                } else {
                    let start = end.addingTimeInterval(-sleepHoursForDay * 3600)
                    sleepSegments.append(RawSleepSegment(startDate: start, endDate: end, category: .asleepCore))
                }
            }

            if let baselineActiveEnergy {
                // yesterdayActiveEnergy == nil のテスト時は D-1 を欠測にしつつ [D-14, D-2] に baselineDaysCount 日分を配置する
                let energyDayOffset = (yesterdayActiveEnergy == nil) ? -(offset + 1) : -offset
                if energyDayOffset >= -14, let energyDay = calendar.date(byAdding: .day, value: energyDayOffset, to: targetDay) {
                    energyByDay[energyDay] = DailyActiveEnergySummary(localDay: energyDay, totalKilocalories: baselineActiveEnergy)
                }
            }
        }

        if let todayHRVSamples {
            hrvSamples.append(contentsOf: todayHRVSamples)
        } else if let todayHRV {
            hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: evaluationDate.addingTimeInterval(-1800), value: todayHRV))
        }

        if let todayRHRSamples {
            rhrSamples.append(contentsOf: todayRHRSamples)
        } else if let todayRHR {
            rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: evaluationDate.addingTimeInterval(-1800), value: todayRHR, isAppleWatchSource: true))
        }

        if let todayMainSleepHours {
            let wakeEnd = calendar.date(byAdding: .hour, value: wakeTimeHour, to: targetDay)!
            if let todayAwakeMinutes {
                if todayAwakeMinutes > 0 {
                    let totalSpan = todayMainSleepHours * 3600 + todayAwakeMinutes * 60
                    let sleepStart = wakeEnd.addingTimeInterval(-totalSpan)
                    let mid = sleepStart.addingTimeInterval(todayMainSleepHours * 1800)
                    let awakeEnd = mid.addingTimeInterval(todayAwakeMinutes * 60)
                    sleepSegments.append(RawSleepSegment(startDate: sleepStart, endDate: mid, category: .asleepCore))
                    sleepSegments.append(RawSleepSegment(startDate: mid, endDate: awakeEnd, category: .awake))
                    sleepSegments.append(RawSleepSegment(startDate: awakeEnd, endDate: wakeEnd, category: .asleepCore))
                } else {
                    let sleepStart = wakeEnd.addingTimeInterval(-todayMainSleepHours * 3600)
                    sleepSegments.append(RawSleepSegment(startDate: sleepStart, endDate: wakeEnd, category: .asleepCore))
                }
            } else {
                // todayAwakeMinutes == nil の場合は詳細ステージなし（hasAwakeMeasurement == false）
                let sleepStart = wakeEnd.addingTimeInterval(-todayMainSleepHours * 3600)
                sleepSegments.append(RawSleepSegment(startDate: sleepStart, endDate: wakeEnd, category: .asleepUnspecified))
            }
        }

        if let todayNapHours, todayNapHours > 0 {
            let napStart = calendar.date(byAdding: .hour, value: wakeTimeHour + 6, to: targetDay)!
            let napEnd = napStart.addingTimeInterval(todayNapHours * 3600)
            sleepSegments.append(RawSleepSegment(startDate: napStart, endDate: napEnd, category: .asleepCore))
        }

        if let yesterdayActiveEnergy {
            let yDay = calendarYesterday ?? calendar.date(byAdding: .day, value: -1, to: targetDay)!
            energyByDay[yDay] = DailyActiveEnergySummary(localDay: yDay, totalKilocalories: yesterdayActiveEnergy)
        }

        return HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: evaluationDate,
            calendar: calendar,
            hrvSamples: hrvSamples,
            restingHeartRateSamples: rhrSamples,
            sleepSegments: sleepSegments,
            activeEnergyByDay: energyByDay,
            earliestAuthorizedDates: [:],
            metricErrors: [:]
        )
    }

    private func makeDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int,
        _ minute: Int,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components)!
    }

    // MARK: - Stage 7 Tests: Raspberry Pi Wi-Fi NameTag Transport & Wire JSON

    @Test func stage7WirePayloadMappingBusinessCasualAndNilScores() throws {
        var calendar = Calendar(identifier: .gregorian)
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        calendar.timeZone = tokyo
        let t0 = makeDate(2026, 12, 8, 9, 0, calendar: calendar)

        let profile = UserProfile(
            name: " 田中 健太 ",
            company: "東京建設株式会社",
            department: "   ",
            title: "現場監督"
        )

        // 1. BUSINESS with valid scores
        let businessPayload = NameTagPayload(
            displayMode: .business,
            name: profile.trimmedName,
            optionalAffiliationLines: profile.visibleOptionalFields,
            fatigueScore: 65,
            fatigueLevelText: "高い",
            sleepinessScore: 42,
            sleepinessLevelText: "中程度",
            casualMessageText: "快適巡航モード、視界良好です。",
            updatedAt: t0
        )
        let businessWire = NameTagWirePayload.make(from: businessPayload, profile: profile, timeZone: tokyo)
        let businessData = try JSONEncoder().encode(businessWire)
        let businessJSON = try #require(try JSONSerialization.jsonObject(with: businessData) as? [String: Any])

        #expect(businessJSON["mode"] as? String == "business")
        #expect(businessJSON["name"] as? String == "田中 健太")
        #expect(businessJSON["company"] as? String == "東京建設株式会社")
        #expect(businessJSON["department"] == nil)
        #expect(businessJSON["role"] as? String == "現場監督")
        #expect(businessJSON["fatigueScore"] as? Int == 65)
        #expect(businessJSON["fatigueLevel"] as? String == "高い")
        #expect(businessJSON["sleepinessScore"] as? Int == 42)
        #expect(businessJSON["sleepinessLevel"] as? String == "中程度")
        #expect(businessJSON["message"] == nil)
        #expect(businessJSON["updatedAt"] as? String == "2026-12-08T09:00:00+09:00")

        // 2. BUSINESS with nil scores must encode explicit null (never 0)
        let nilScorePayload = NameTagPayload(
            displayMode: .business,
            name: "佐藤 花子",
            optionalAffiliationLines: [],
            fatigueScore: nil,
            fatigueLevelText: nil,
            sleepinessScore: nil,
            sleepinessLevelText: nil,
            casualMessageText: "準備中",
            updatedAt: t0
        )
        let nilWire = NameTagWirePayload.make(from: nilScorePayload, profile: nil, timeZone: tokyo)
        let nilData = try JSONEncoder().encode(nilWire)
        let nilJSON = try #require(try JSONSerialization.jsonObject(with: nilData) as? [String: Any])
        #expect(nilJSON["fatigueScore"] is NSNull)
        #expect(nilJSON["sleepinessScore"] is NSNull)

        // 3. CASUAL must never include health numbers or health score keys
        let casualPayload = NameTagPayload(
            displayMode: .casual,
            name: profile.trimmedName,
            optionalAffiliationLines: profile.visibleOptionalFields,
            fatigueScore: 65,
            fatigueLevelText: "高い",
            sleepinessScore: 42,
            sleepinessLevelText: "中程度",
            casualMessageText: "今日は少しゆっくり。",
            updatedAt: t0
        )
        let casualWire = NameTagWirePayload.make(from: casualPayload, profile: profile, timeZone: tokyo)
        let casualData = try JSONEncoder().encode(casualWire)
        let casualJSON = try #require(try JSONSerialization.jsonObject(with: casualData) as? [String: Any])
        #expect(casualJSON["mode"] as? String == "casual")
        #expect(casualJSON["message"] as? String == "今日は少しゆっくり。")
        #expect(casualJSON["fatigueScore"] == nil)
        #expect(casualJSON["fatigueLevel"] == nil)
        #expect(casualJSON["sleepinessScore"] == nil)
        #expect(casualJSON["sleepinessLevel"] == nil)
        let casualRawString = String(decoding: casualData, as: UTF8.self)
        #expect(!casualRawString.contains("fatigueScore"))
        #expect(!casualRawString.contains("sleepinessScore"))
        #expect(!casualRawString.contains("65"))
        #expect(!casualRawString.contains("42"))
    }

    @Test func stage7WiFiConfigurationValidatesLocalOnlyAndRejectsPublicHosts() throws {
        let defaultConfig = NameTagWiFiConfiguration()
        #expect(defaultConfig.host.isEmpty)
        #expect(defaultConfig.port == 5001)

        for localHost in ["192.168.50.42", "10.0.0.5", "172.16.12.3", "127.0.0.1", "raspberrypi.local", "localhost"] {
            let cfg = NameTagWiFiConfiguration(host: localHost, port: 5001, authToken: "secret-token")
            let url = try cfg.validatedBaseURL()
            #expect(url.scheme == "http")
            #expect(url.port == 5001)
        }

        for publicHost in ["example.com", "8.8.8.8", "1.1.1.1", "api.openai.com"] {
            let cfg = NameTagWiFiConfiguration(host: publicHost, port: 5001, authToken: "secret-token")
            #expect(throws: WiFiNameTagTransportError.nonLocalHostRejected(publicHost)) {
                try cfg.validatedBaseURL()
            }
        }

        let schemeConfig = NameTagWiFiConfiguration(host: "http://192.168.50.42", port: 5001, authToken: "secret-token")
        #expect(throws: WiFiNameTagTransportError.self) {
            try schemeConfig.validatedBaseURL()
        }

        let emptyTokenConfig = NameTagWiFiConfiguration(host: "192.168.50.42", port: 5001, authToken: "   ")
        #expect(throws: WiFiNameTagTransportError.self) {
            try emptyTokenConfig.validatedBaseURL()
        }
    }

    @Test func stage7WiFiTransportTestConnectionAndSendSuccess() async throws {
        // PlaceholderNameTagTransport remains preserved for compatibility
        let placeholder = PlaceholderNameTagTransport()
        #expect(placeholder.isConnected == false)

        let session = StubWiFiHTTPSession()
        let config = NameTagWiFiConfiguration(host: "192.168.50.42", port: 5001, authToken: "pi-secret-token")
        let transport = WiFiNameTagTransport(configuration: config, session: session)

        session.enqueueJSONResponse(
            statusCode: 200,
            object: [
                "status": "ok",
                "service": "conditionmonitor-nametag",
                "displayBackend": "framebuffer:/dev/fb1",
                "touchAvailable": true
            ]
        )

        let health = try await transport.testConnection()
        #expect(health.status == "ok")
        #expect(health.touchAvailable == true)

        session.enqueueJSONResponse(
            statusCode: 200,
            object: [
                "status": "ok",
                "mode": "business",
                "receivedAt": "2026-12-08T09:00:00+09:00",
                "rendered": true
            ]
        )

        let payload = NameTagPayload(
            displayMode: .business,
            name: "田中 健太",
            optionalAffiliationLines: ["安全管理部"],
            fatigueScore: 55,
            fatigueLevelText: "中程度",
            sleepinessScore: 30,
            sleepinessLevelText: "やや低い",
            casualMessageText: "テスト",
            updatedAt: Date(timeIntervalSince1970: 1_796_688_000)
        )
        let profile = UserProfile(name: "田中 健太", company: "", department: "安全管理部", title: "")
        let sendResp = try await transport.sendNameTagPayload(payload, profile: profile)
        #expect(sendResp.status == "ok")
        #expect(sendResp.rendered == true)

        let requests = session.recordedRequests
        #expect(requests.count == 2)
        #expect(requests[0].httpMethod == "GET")
        #expect(requests[0].url?.path == "/health")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer pi-secret-token")
        #expect(requests[1].httpMethod == "POST")
        #expect(requests[1].url?.path == "/api/nametag")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer pi-secret-token")
    }

    @Test func stage7WiFiTransportHandlesTimeoutUnauthorizedAndConnectionFailure() async throws {
        let session = StubWiFiHTTPSession()
        let config = NameTagWiFiConfiguration(host: "192.168.50.42", port: 5001, authToken: "token", timeoutSeconds: 2.0)
        let transport = WiFiNameTagTransport(configuration: config, session: session)

        session.enqueueError(URLError(.timedOut))
        do {
            _ = try await transport.testConnection()
            Issue.record("Expected timeout error")
        } catch let error as WiFiNameTagTransportError {
            #expect(error == .timedOut)
        }

        session.enqueueError(URLError(.cannotConnectToHost))
        do {
            _ = try await transport.testConnection()
            Issue.record("Expected unreachable error")
        } catch let error as WiFiNameTagTransportError {
            if case .unreachable = error {
                #expect(Bool(true))
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        session.enqueueJSONResponse(statusCode: 401, object: ["error": "Unauthorized"])
        do {
            _ = try await transport.testConnection()
            Issue.record("Expected unauthorized error")
        } catch let error as WiFiNameTagTransportError {
            #expect(error == .unauthorized)
        }

        session.enqueueJSONResponse(statusCode: 400, object: ["error": "Invalid JSON body"])
        let payload = NameTagPayload(
            displayMode: .casual,
            name: "テスト",
            optionalAffiliationLines: [],
            fatigueScore: nil,
            fatigueLevelText: nil,
            sleepinessScore: nil,
            sleepinessLevelText: nil,
            casualMessageText: "テストメッセージ",
            updatedAt: .now
        )
        do {
            _ = try await transport.sendNameTagPayload(payload, profile: nil)
            Issue.record("Expected invalidPayloadRejected error")
        } catch let error as WiFiNameTagTransportError {
            if case .invalidPayloadRejected = error {
                #expect(Bool(true))
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @MainActor
    @Test func stage7StoreDoesNotAutoSendOnHealthKitRefreshAndClearsWiFiStateOnDelete() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 8, 9, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 44,
            todayRHR: 64,
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 450,
            calendarYesterday: yesterday
        )

        let session = StubWiFiHTTPSession()
        let suiteName = "ConditionMonitorTests.stage7Store.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: SequencedStubHealthDataProvider(snapshots: [snapshot]),
            wifiSession: session,
            now: t0
        )

        // Initial IP must not be hardcoded
        #expect(store.nameTagServerHost.isEmpty)
        #expect(store.nameTagServerPort == 5001)
        #expect(store.nameTagTransport.isConnected == false)

        store.saveProfile(UserProfile(name: "鈴木 一郎", company: "開発株式会社", department: "", title: ""))
        store.nameTagServerHost = "192.168.50.55"
        store.nameTagServerPort = 5001
        store.nameTagAuthToken = "shared-secret-token"

        // HealthKit refresh and observer notification MUST NOT auto-send to Raspberry Pi
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        await store.handleHealthKitObserverNotification(for: .hrv, error: nil, receivedAt: t0, calendar: calendar) {}
        let requestsAfterHealthKit = session.recordedRequests
        #expect(requestsAfterHealthKit.isEmpty)

        // Explicit connection test
        session.enqueueJSONResponse(
            statusCode: 200,
            object: ["status": "ok", "displayBackend": "mock", "touchAvailable": false]
        )
        let testOK = await store.testNameTagConnection(now: t0)
        #expect(testOK == true)
        #expect(store.nameTagTransport.isConnected == true)
        #expect(store.lastNameTagConnectionTestSucceeded == true)

        // Explicit send in CASUAL mode
        store.nameTagDisplayMode = .casual
        session.enqueueJSONResponse(
            statusCode: 200,
            object: ["status": "ok", "mode": "casual", "rendered": true]
        )
        let sendOK = await store.sendCurrentNameTagPayload(now: t0)
        #expect(sendOK == true)
        #expect(store.lastNameTagSendSucceeded == true)
        #expect(store.lastNameTagSendDate == t0)

        let requestsAfterSend = session.recordedRequests
        #expect(requestsAfterSend.count == 2)
        let sentBody = try #require(requestsAfterSend[1].httpBody)
        let sentJSON = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(sentJSON["mode"] as? String == "casual")
        #expect(sentJSON["fatigueScore"] == nil)
        #expect(sentJSON["sleepinessScore"] == nil)

        // Settings & status persist locally; deleteAllAppData wipes them
        let reloaded = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            wifiSession: session,
            now: t0
        )
        #expect(reloaded.nameTagServerHost == "192.168.50.55")
        #expect(reloaded.nameTagAuthToken == "shared-secret-token")
        #expect(reloaded.lastNameTagSendSucceeded == true)

        reloaded.deleteAllAppData()
        #expect(reloaded.nameTagServerHost.isEmpty)
        #expect(reloaded.nameTagServerPort == 5001)
        #expect(reloaded.nameTagAuthToken.isEmpty)
        #expect(reloaded.lastNameTagSendDate == nil)
        #expect(reloaded.lastNameTagConnectionTestSucceeded == nil)
    }

    // MARK: - Stage 8 Tests

    @MainActor
    @Test func stage8TimezoneShiftPreservesEstimatedDayAndCorrectionDayHistory() async throws {
        var tokyoCalendar = Calendar(identifier: .gregorian)
        tokyoCalendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))

        var losAngelesCalendar = Calendar(identifier: .gregorian)
        losAngelesCalendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))

        // 2026-12-15 00:30 JST == 2026-12-14 07:30 PST (日付境界をまたぐタイムゾーン差)
        let evalDate = makeDate(2026, 12, 15, 0, 30, calendar: tokyoCalendar)
        let yesterdayTokyo = tokyoCalendar.date(byAdding: .day, value: -1, to: tokyoCalendar.startOfDay(for: evalDate))!

        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: evalDate,
            calendar: tokyoCalendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 42,
            todayRHR: 65,
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 480,
            calendarYesterday: yesterdayTokyo,
            wakeTimeHour: 0
        )

        let suiteName = "ConditionMonitorTests.stage8Timezone.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: SequencedStubHealthDataProvider(snapshots: [snapshot]),
            now: evalDate
        )
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: evalDate, calendar: tokyoCalendar, trigger: .manual)
        store.recordCorrection(for: .fatigue, choice: .moreSevere, at: evalDate, calendar: tokyoCalendar)

        let reloaded = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            now: evalDate
        )

        // 別タイムゾーン (America/Los_Angeles) で 2026-12-15 を照会しても記録日がズレないこと
        let dec15LA = makeDate(2026, 12, 15, 12, 0, calendar: losAngelesCalendar)
        let dec14LA = makeDate(2026, 12, 14, 12, 0, calendar: losAngelesCalendar)

        let dec15Estimates = reloaded.estimateHistory(for: dec15LA, calendar: losAngelesCalendar)
        let dec14Estimates = reloaded.estimateHistory(for: dec14LA, calendar: losAngelesCalendar)
        #expect(dec15Estimates.count == 1)
        #expect(dec14Estimates.isEmpty)

        let dec15Corrections = reloaded.correctionHistory(for: dec15LA, calendar: losAngelesCalendar)
        let dec14Corrections = reloaded.correctionHistory(for: dec14LA, calendar: losAngelesCalendar)
        #expect(dec15Corrections.count == 1)
        #expect(dec14Corrections.isEmpty)
    }

    @MainActor
    @Test func stage8PreOnboardingObserverDoesNotRecordErrorAndManualRefreshRecoversBackgroundDelivery() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let client = MockObserverHealthKitStoreClient(
            isHealthDataAvailable: true,
            hrvSamples: [HealthMetricSample(kind: .hrv, measuredAt: t0.addingTimeInterval(-1800), value: 48)],
            rhrSamples: [HealthMetricSample(kind: .restingHeartRate, measuredAt: t0.addingTimeInterval(-1800), value: 60, isAppleWatchSource: true)],
            activeEnergyByDay: [yesterday: DailyActiveEnergySummary(localDay: yesterday, totalKilocalories: 450)]
        )
        client.enableBackgroundDeliveryErrorByKind = [
            .hrv: HealthKitServiceError.queryFailed("transient failure")
        ]
        let service = HealthKitService(client: client)

        let suiteName = "ConditionMonitorTests.stage8ObserverRecovery.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service,
            now: t0
        )

        // オンボーディング・権限要求前の Observer エラーは失敗状態や通知回数を汚染せず CompletionHandler のみ1回呼ぶ
        let preCounter = CompletionCounter()
        await store.handleHealthKitObserverNotification(
            for: .hrv,
            error: HealthKitServiceError.queryFailed("pre-onboarding"),
            receivedAt: t0,
            calendar: calendar
        ) {
            preCounter.increment()
        }
        #expect(preCounter.count == 1)
        #expect(store.observerNotificationCount == 0)
        #expect(store.lastObserverRefreshSucceeded == nil)
        #expect(store.lastObserverRefreshErrorMessage == nil)

        // 初回権限取得時に HRV の Background Delivery 登録が一時失敗する
        store.completeOnboarding()
        await store.requestHealthKitAuthorizationAndFetch(referenceDate: t0, calendar: calendar)
        if case .failed = store.observationSnapshot.metricStates[.hrv]?.backgroundDeliveryStatus {
            // expected
        } else {
            Issue.record("Expected initial HRV background delivery failure")
        }

        // 一時障害が解消した状態で手動更新を行うと自動リカバリすること
        client.enableBackgroundDeliveryErrorByKind = [:]
        await store.refreshConditionData(referenceDate: t0.addingTimeInterval(600), calendar: calendar, trigger: .manual)
        #expect(store.observationSnapshot.metricStates[.hrv]?.backgroundDeliveryStatus == .enabled(frequencyLabel: HealthKitUpdateFrequency.hourly.displayLabel))
        #expect(store.observationSnapshot.overallBackgroundDeliveryStatusText == "登録済み（4指標）")
    }

    @MainActor
    @Test func stage8ModeSwitchingAndPastRecordsRemainImmutableAcrossLaterRecalculation() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let day1 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let day2 = makeDate(2026, 12, 16, 9, 0, calendar: calendar)

        let snapDay1 = makeDeterministicStage4Snapshot(
            evaluationDate: day1,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 35,
            todayRHR: 70,
            todayMainSleepHours: 5.5,
            yesterdayActiveEnergy: 520,
            calendarYesterday: calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: day1))!
        )
        let snapDay2 = makeDeterministicStage4Snapshot(
            evaluationDate: day2,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 55,
            todayRHR: 58,
            todayMainSleepHours: 8.0,
            yesterdayActiveEnergy: 380,
            calendarYesterday: calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: day2))!
        )

        let suiteName = "ConditionMonitorTests.stage8Immutable.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: SequencedStubHealthDataProvider(snapshots: [snapDay1, snapDay2]),
            now: day1
        )
        store.completeOnboarding()

        await store.refreshConditionData(referenceDate: day1, calendar: calendar, trigger: .manual)
        let day1Fatigue = try #require(store.fatigueSnapshot.score)
        let day1Sleepiness = try #require(store.sleepinessSnapshot.score)

        // BUSINESS / CASUAL 切替と本人補正で推定値が変化しないこと
        store.displayMode = .casual
        #expect(store.fatigueSnapshot.score == day1Fatigue)
        #expect(store.sleepinessSnapshot.score == day1Sleepiness)
        store.recordCorrection(for: .fatigue, choice: .lessSevere, at: day1, calendar: calendar)
        #expect(store.fatigueSnapshot.score == day1Fatigue)
        store.displayMode = .business
        #expect(store.fatigueSnapshot.score == day1Fatigue)

        // 翌日データで再評価しても Day1 の保存済み履歴スコアが書き換わらないこと
        await store.refreshConditionData(referenceDate: day2, calendar: calendar, trigger: .manual)
        let day1History = store.estimateHistory(for: day1, calendar: calendar)
        #expect(day1History.count == 1)
        #expect(day1History.first?.fatigueScore == day1Fatigue)
        #expect(day1History.first?.sleepinessScore == day1Sleepiness)
        #expect(store.estimateHistory.count == 2)
    }

    @MainActor
    @Test func stage8InvalidPortInputBlocksWiFiRequestsAndDeleteCancelsInFlightFetch() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let snapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 48,
            todayRHR: 62,
            todayMainSleepHours: 7,
            yesterdayActiveEnergy: 420,
            calendarYesterday: yesterday
        )

        let gatedProvider = GatedObserverStubHealthDataProvider(snapshot: snapshot)
        let session = StubWiFiHTTPSession()
        let suiteName = "ConditionMonitorTests.stage8PortAndDelete.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: gatedProvider,
            wifiSession: session,
            now: t0
        )
        store.completeOnboarding()
        store.saveProfile(UserProfile(name: "テスト 太郎", company: "", department: "", title: ""))
        store.nameTagServerHost = "192.168.50.55"
        store.nameTagServerPort = 5001
        store.nameTagAuthToken = "secret-token"

        // 空欄・範囲外ポート入力時は旧ポート(5001)へサイレント送信せず明示エラーを返し、HTTP通信しないこと
        _ = store.updateNameTagPortInput("")
        #expect(store.nameTagPortValidationError != nil)
        let emptyTestOK = await store.testNameTagConnection(now: t0)
        #expect(emptyTestOK == false)
        #expect(session.recordedRequests.isEmpty)

        _ = store.updateNameTagPortInput("99999")
        #expect(store.nameTagPortValidationError != nil)
        let rangeSendOK = await store.sendCurrentNameTagPayload(now: t0)
        #expect(rangeSendOK == false)
        #expect(store.lastNameTagSendSucceeded == false)
        #expect(session.recordedRequests.isEmpty)

        _ = store.updateNameTagPortInput("5001")
        #expect(store.nameTagPortValidationError == nil)

        // 非同期 HealthKit 取得中に deleteAllAppData() が実行された場合、完了後の遅延反映を抑止すること
        let fetchTask = Task {
            await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        }
        await gatedProvider.waitUntilFetchStarted(count: 1)
        store.deleteAllAppData()
        gatedProvider.releaseNextFetch()
        await fetchTask.value

        #expect(store.estimateHistory.isEmpty)
        #expect(store.fatigueSnapshot.score == nil)
        #expect(store.hasCompletedOnboarding == false)
    }

    // MARK: - Stage 9 Tests

    @MainActor
    @Test func stage9ObserverNotificationCountPersistsAcrossReloadAndResetsOnDelete() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let client = MockObserverHealthKitStoreClient(
            isHealthDataAvailable: true,
            hrvSamples: [HealthMetricSample(kind: .hrv, measuredAt: t0.addingTimeInterval(-1800), value: 48)],
            rhrSamples: [HealthMetricSample(kind: .restingHeartRate, measuredAt: t0.addingTimeInterval(-1800), value: 60, isAppleWatchSource: true)],
            activeEnergyByDay: [yesterday: DailyActiveEnergySummary(localDay: yesterday, totalKilocalories: 450)]
        )
        let service = HealthKitService(client: client)

        let suiteName = "ConditionMonitorTests.stage9ObserverCount.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service,
            now: t0
        )
        store.completeOnboarding()
        store.hasRequestedHealthKitAuthorization = true

        let counter = CompletionCounter()
        await store.handleHealthKitObserverNotification(for: .hrv, error: nil, receivedAt: t0, calendar: calendar) {
            counter.increment()
        }
        await store.handleHealthKitObserverNotification(for: .sleep, error: nil, receivedAt: t0.addingTimeInterval(60), calendar: calendar) {
            counter.increment()
        }
        #expect(counter.count == 2)
        #expect(store.observerNotificationCount == 2)

        let reloaded = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service,
            now: t0
        )
        #expect(reloaded.observerNotificationCount == 2)
        #expect(reloaded.lastObserverNotificationDate != nil)

        reloaded.deleteAllAppData()
        #expect(reloaded.observerNotificationCount == 0)
        #expect(reloaded.lastObserverNotificationDate == nil)
        #expect(reloaded.lastSuccessfulRefreshTrigger == nil)
    }

    // MARK: - Stage 10 Regression Tests

    @MainActor
    @Test func stage10ErrorSnapshotAndSleepGoalChangePreserveScoresAndSuccessfulTrigger() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let tFail = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: t0))!

        let okSnapshot = makeDeterministicStage4Snapshot(
            evaluationDate: t0,
            calendar: calendar,
            baselineDaysCount: 10,
            baselineHRV: 50,
            baselineRHR: 60,
            baselineSleepHours: 7,
            baselineActiveEnergy: 400,
            todayHRV: 44,
            todayRHR: 64,
            todayMainSleepHours: 6.5,
            yesterdayActiveEnergy: 430,
            calendarYesterday: yesterday
        )
        let errorSnapshot = HealthDataSnapshot.empty(
            isHealthDataAvailable: true,
            fetchedAt: tFail,
            calendar: calendar,
            overallErrorMessage: "HealthKit取得失敗（テスト）"
        )

        let provider = SequencedStubHealthDataProvider(snapshots: [okSnapshot, errorSnapshot])
        let suiteName = "ConditionMonitorTests.stage10ErrorPreservation.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        store.completeOnboarding()
        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)

        let initialFatigue = try #require(store.fatigueSnapshot.score)
        let initialSleepiness = try #require(store.sleepinessSnapshot.score)
        #expect(store.lastSuccessfulRefreshTrigger == RefreshTrigger.manual)
        #expect(store.lastHealthKitFetchDate == t0)

        // 全指標失敗スナップショットを受け取っても、前回のスコア・成功取得日時・成功トリガーを保持すること
        await store.refreshConditionData(referenceDate: tFail, calendar: calendar, trigger: .automatic)
        #expect(store.hasFreshEvaluationResult == false)
        #expect(store.healthKitErrorMessage == "HealthKit取得失敗（テスト）")
        #expect(store.fatigueSnapshot.score == initialFatigue)
        #expect(store.sleepinessSnapshot.score == initialSleepiness)
        #expect(store.lastEvaluatedAt == t0)
        #expect(store.lastHealthKitFetchDate == t0)
        #expect(store.lastSuccessfulRefreshTrigger == RefreshTrigger.manual)

        // エラースナップショット保持中に睡眠目標を変更・再計算しても前回スコアを上書きしないこと
        store.sleepGoalHours = 7.5
        #expect(store.fatigueSnapshot.score == initialFatigue)
        #expect(store.sleepinessSnapshot.score == initialSleepiness)
        #expect(store.lastEvaluatedAt == t0)
        #expect(store.estimateHistory.count == 1)

        await store.recalculateBaselineAndScores(
            fetchFromHealthKitIfPossible: false,
            referenceDate: tFail,
            calendar: calendar
        )
        #expect(store.fatigueSnapshot.score == initialFatigue)
        #expect(store.sleepinessSnapshot.score == initialSleepiness)
        #expect(store.evaluationErrorMessage != nil)
        #expect(store.estimateHistory.count == 1)
    }

    @MainActor
    @Test func stage10DeleteAllAppDataPreventsStaleBackgroundDeliveryOverwrite() async throws {
        let client = GatedBackgroundDeliveryHealthKitClient()
        let service = HealthKitService(client: client)
        let suiteName = "ConditionMonitorTests.stage10BgDeliveryRace.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service
        )
        store.completeOnboarding()
        store.hasRequestedHealthKitAuthorization = true

        let enableTask = Task { @MainActor in
            await store.enableHealthKitBackgroundDelivery(frequency: .hourly)
        }
        await client.waitUntilFirstEnableStarts()

        // Background Delivery有効化の非同期完了前に全データ削除を実行
        store.deleteAllAppData()
        client.releaseAllEnables()
        _ = await enableTask.value

        #expect(store.hasRequestedHealthKitAuthorization == false)
        #expect(store.observationSnapshot.observerState == ObserverRegistrationState.notRegistered)
        #expect(store.observationSnapshot.orderedMetricStates.allSatisfy { state in
            if case .enabled = state.backgroundDeliveryStatus {
                return false
            }
            return true
        })
    }

    // MARK: - Stage 11 Tests: 潜在的疲労度（HRV/RHR・活動エネルギー）＆ 最近の傾向

    @Test func stage11HRVAndRHRIndependentAndDirectionalAndMissingCases() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: evalDate))!

        func runCase(hrv: Double?, rhr: Double?, sleep: Double? = 8.0, act: Double? = 400.0) -> FatigueEstimateResult {
            let snapshot = makeDeterministicStage4Snapshot(
                evaluationDate: evalDate,
                calendar: calendar,
                baselineDaysCount: 10,
                baselineHRV: 50.0,
                baselineRHR: 60.0,
                baselineSleepHours: 8.0,
                baselineActiveEnergy: 400.0,
                todayHRV: hrv,
                todayRHR: rhr,
                todayMainSleepHours: sleep,
                yesterdayActiveEnergy: act,
                calendarYesterday: yesterday
            )
            let baseline = PersonalBaselineCalculator.calculate(from: snapshot, evaluationDate: evalDate, calendar: calendar)
            return FatigueEstimator.estimate(
                from: snapshot,
                baseline: baseline,
                sleepGoalHours: 8.0,
                evaluationDate: evalDate,
                calendar: calendar
            )
        }

        // 1. HRVだけが低下 (40 ms -> d=2.0 -> sub=70, RHR=60 -> sub=20)
        let hrvDrop = runCase(hrv: 40.0, rhr: 60.0)
        #expect(abs((hrvDrop.subScores["hrv"] ?? -1) - 70.0) < 0.0001)
        #expect(abs((hrvDrop.subScores["rhr"] ?? -1) - 20.0) < 0.0001)
        // round(0.30*70 + 0.25*20 + 0.30*20 + 0.15*15) = round(34.25) = 34
        #expect(hrvDrop.score == 34)

        // 2. 安静時心拍数だけが上昇 (HRV=50 -> sub=20, RHR=64 bpm -> d=2.0 -> sub=70)
        let rhrRise = runCase(hrv: 50.0, rhr: 64.0)
        #expect(abs((rhrRise.subScores["hrv"] ?? -1) - 20.0) < 0.0001)
        #expect(abs((rhrRise.subScores["rhr"] ?? -1) - 70.0) < 0.0001)
        // round(0.30*20 + 0.25*70 + 0.30*20 + 0.15*15) = round(31.75) = 32
        #expect(rhrRise.score == 32)

        // 3. 両方が悪化 (独立指標維持・推測重複抑制係数未導入)
        let bothWorse = runCase(hrv: 40.0, rhr: 64.0)
        #expect(abs((bothWorse.subScores["hrv"] ?? -1) - 70.0) < 0.0001)
        #expect(abs((bothWorse.subScores["rhr"] ?? -1) - 70.0) < 0.0001)
        // round(0.30*70 + 0.25*70 + 0.30*20 + 0.15*15) = round(46.75) = 47
        #expect(bothWorse.score == 47)
        #expect(bothWorse.elements.first(where: { $0.id == "hrv" })?.directionNote.contains("低め") == true)
        #expect(bothWorse.elements.first(where: { $0.id == "rhr" })?.directionNote.contains("高め") == true)

        // 4. 両方が改善 (HRV=60 -> d=-2 -> sub=0, RHR=56 -> d=-2 -> sub=0)
        let bothBetter = runCase(hrv: 60.0, rhr: 56.0)
        #expect(abs((bothBetter.subScores["hrv"] ?? -1) - 0.0) < 0.0001)
        #expect(abs((bothBetter.subScores["rhr"] ?? -1) - 0.0) < 0.0001)
        // round(0.30*0 + 0.25*0 + 0.30*20 + 0.15*15) = round(8.25) = 8
        #expect(bothBetter.score == 8)

        // 5. 逆方向に変化
        let opposite1 = runCase(hrv: 40.0, rhr: 56.0)
        #expect(abs((opposite1.subScores["hrv"] ?? -1) - 70.0) < 0.0001)
        #expect(abs((opposite1.subScores["rhr"] ?? -1) - 0.0) < 0.0001)
        let opposite2 = runCase(hrv: 60.0, rhr: 64.0)
        #expect(abs((opposite2.subScores["hrv"] ?? -1) - 0.0) < 0.0001)
        #expect(abs((opposite2.subScores["rhr"] ?? -1) - 70.0) < 0.0001)

        // 6. HRV欠損（RHR・睡眠・活動で70%境界評価）
        let hrvMissing = runCase(hrv: nil, rhr: 64.0)
        #expect(hrvMissing.sufficiencyPercent == 70)
        #expect(hrvMissing.subScores["hrv"] == nil)
        #expect(hrvMissing.missingItems.contains("心拍変動（HRV）"))
        // round((0.25*70 + 0.30*20 + 0.15*15) / 0.70) = round(25.75 / 0.70) = 37
        #expect(hrvMissing.score == 37)

        // 7. 安静時心拍数欠損（HRV・睡眠・活動で75%評価）
        let rhrMissing = runCase(hrv: 40.0, rhr: nil)
        #expect(rhrMissing.sufficiencyPercent == 75)
        #expect(rhrMissing.subScores["rhr"] == nil)
        #expect(rhrMissing.missingItems.contains("安静時心拍数"))
        // round((0.30*70 + 0.30*20 + 0.15*15) / 0.75) = round(29.25 / 0.75) = 39
        #expect(rhrMissing.score == 39)

        // 両方欠損時は充足度45% (<70%) で非表示
        let bothMissing = runCase(hrv: nil, rhr: nil)
        #expect(bothMissing.sufficiencyPercent == 45)
        #expect(bothMissing.score == nil)
    }

    @Test func stage11ActiveEnergyMinorIncreaseIgnoredAndPersonalScaleCases() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let targetDay = calendar.startOfDay(for: evalDate)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: targetDay)!

        func runUniformActivityCase(yesterdayKcal: Double?, baselineDaysCount: Int = 10) -> FatigueEstimateResult {
            let snapshot = makeDeterministicStage4Snapshot(
                evaluationDate: evalDate,
                calendar: calendar,
                baselineDaysCount: baselineDaysCount,
                baselineHRV: 50.0,
                baselineRHR: 60.0,
                baselineSleepHours: 8.0,
                baselineActiveEnergy: 400.0,
                todayHRV: 50.0,
                todayRHR: 60.0,
                todayMainSleepHours: 8.0,
                yesterdayActiveEnergy: yesterdayKcal,
                calendarYesterday: yesterday
            )
            let baseline = PersonalBaselineCalculator.calculate(from: snapshot, evaluationDate: evalDate, calendar: calendar)
            return FatigueEstimator.estimate(
                from: snapshot,
                baseline: baseline,
                sleepGoalHours: 8.0,
                evaluationDate: evalDate,
                calendar: calendar
            )
        }

        // 1. 通常範囲 (400 kcal -> d = 0 -> sub = 15.0)
        let normal = runUniformActivityCase(yesterdayKcal: 400.0)
        #expect(abs((normal.subScores["activity"] ?? -1) - 15.0) < 0.0001)
        #expect(normal.score == 19)

        // 2. 軽微な増加 (430 kcal -> d = 0.375 < 0.5 -> 中立 sub = 15.0, スコア上昇なし)
        let minorIncrease = runUniformActivityCase(yesterdayKcal: 430.0)
        #expect(abs((minorIncrease.subScores["activity"] ?? -1) - 15.0) < 0.0001)
        #expect(minorIncrease.score == normal.score)
        #expect(minorIncrease.elements.first(where: { $0.id == "activity" })?.directionNote.contains("軽微な増加は中立扱い") == true)

        // 境界直下 (439.9 kcal -> d = 0.49875 < 0.5 -> 中立 sub = 15.0)
        let justBelowThreshold = runUniformActivityCase(yesterdayKcal: 439.9)
        #expect(abs((justBelowThreshold.subScores["activity"] ?? -1) - 15.0) < 0.0001)

        // 3. 明確な増加 (480 kcal -> d = 1.0 -> sub = 37.0)
        let clearIncrease = runUniformActivityCase(yesterdayKcal: 480.0)
        #expect(abs((clearIncrease.subScores["activity"] ?? -1) - 37.0) < 0.0001)
        // round(0.3*20 + 0.25*20 + 0.3*20 + 0.15*37) = round(22.55) = 23
        #expect(clearIncrease.score == 23)
        #expect(clearIncrease.elements.first(where: { $0.id == "activity" })?.directionNote.contains("明確に高め") == true)

        // 4. 大幅な増加 (560 kcal -> d = 2.0 -> sub = 59.0)
        let largeIncrease = runUniformActivityCase(yesterdayKcal: 560.0)
        #expect(abs((largeIncrease.subScores["activity"] ?? -1) - 59.0) < 0.0001)
        #expect(largeIncrease.elements.first(where: { $0.id == "activity" })?.directionNote.contains("大幅に高め") == true)

        // 5. 活動量減少 (200 kcal -> d < 0 -> 下限 15.0, 疲労軽減扱いしない)
        let decreased = runUniformActivityCase(yesterdayKcal: 200.0)
        #expect(abs((decreased.subScores["activity"] ?? -1) - 15.0) < 0.0001)
        #expect(decreased.score == 19)

        // 6. データ欠損 (nil -> 再正規化 85%)
        let missing = runUniformActivityCase(yesterdayKcal: nil)
        #expect(missing.subScores["activity"] == nil)
        #expect(missing.sufficiencyPercent == 85)
        #expect(missing.missingItems.contains("活動エネルギー（前日）"))
        #expect(missing.score == 20)

        // 7. 個人ベースライン不足（主要3指標は10日、活動量だけ6日で未確立）
        var hrvSamples: [HealthMetricSample] = []
        var rhrSamples: [HealthMetricSample] = []
        var sleepSegments: [RawSleepSegment] = []
        var energyByDay: [Date: DailyActiveEnergySummary] = [:]
        for offset in 1...10 {
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            let sampleTime = calendar.date(byAdding: .hour, value: 6, to: day)!
            hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: sampleTime, value: 50.0))
            rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: sampleTime, value: 60.0, isAppleWatchSource: true))
            sleepSegments.append(RawSleepSegment(startDate: sampleTime.addingTimeInterval(-8 * 3600), endDate: sampleTime, category: .asleepCore))
            if offset <= 6 {
                energyByDay[day] = DailyActiveEnergySummary(localDay: day, totalKilocalories: 400.0)
            }
        }
        hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: evalDate.addingTimeInterval(-1800), value: 50.0))
        rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: evalDate.addingTimeInterval(-1800), value: 60.0, isAppleWatchSource: true))
        let todayWake = calendar.date(byAdding: .hour, value: 6, to: targetDay)!
        sleepSegments.append(RawSleepSegment(startDate: todayWake.addingTimeInterval(-8 * 3600), endDate: todayWake, category: .asleepCore))

        let insufficientActSnapshot = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: evalDate,
            calendar: calendar,
            hrvSamples: hrvSamples,
            restingHeartRateSamples: rhrSamples,
            sleepSegments: sleepSegments,
            activeEnergyByDay: energyByDay,
            earliestAuthorizedDates: [:],
            metricErrors: [:]
        )
        let insufficientActBaseline = PersonalBaselineCalculator.calculate(from: insufficientActSnapshot, evaluationDate: evalDate, calendar: calendar)
        #expect(insufficientActBaseline.activeEnergy.isUsable == false)
        let insufficientActResult = FatigueEstimator.estimate(
            from: insufficientActSnapshot,
            baseline: insufficientActBaseline,
            sleepGoalHours: 8.0,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(insufficientActResult.subScores["activity"] == nil)
        #expect(insufficientActResult.missingItems.contains("活動エネルギー（前日）"))

        // 8. 個人基準値のばらつきが大きいケース (MAD=150 -> S_act=222.39 kcal)
        var highVarEnergy: [Date: DailyActiveEnergySummary] = [:]
        for offset in 2...14 {
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            let kcal = (offset % 2 == 0) ? 250.0 : 550.0
            highVarEnergy[day] = DailyActiveEnergySummary(localDay: day, totalKilocalories: kcal)
        }
        // D-1 に 400 -> 14日 [250x6, 400x1, 550x7] ではなく中央値400・MAD150を保つため D-15 までではなく [D-14..D-2] 13日 + D-1=500 で検証:
        // D-14..D-2: 6個250, 7個550 -> 500を入れると 250x6, 500x1, 550x7 -> 14日のうち下位7番目=500, 上位7番目=550にならないよう D-14..D-1 全て250/550交互にし、D-1だけ差し替えてテスト
        highVarEnergy[yesterday] = DailyActiveEnergySummary(localDay: yesterday, totalKilocalories: 500.0)
        // 確実な M=400, MAD=150 (D-14..D-1) を作るため、D-14..D-2 (13日): 250x6 + 400x1 + 550x6, D-1=500(対象外!) -> 評価日Dのベースラインは[D-14, D-1]のため D-1も含まれる！
        // したがって D-14..D-2 を 250x6, 400x2, 550x5 にし D-1=500 とすると [250x6, 400x2, 500x1, 550x5] -> median=400, |v-400|=[150x6, 0x2, 100x1, 150x5] -> MAD=150!
        highVarEnergy.removeAll()
        for offset in 2...14 {
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            let kcal: Double
            if offset <= 7 {
                kcal = 250.0 // 6日
            } else if offset <= 9 {
                kcal = 400.0 // 2日
            } else {
                kcal = 550.0 // 5日
            }
            highVarEnergy[day] = DailyActiveEnergySummary(localDay: day, totalKilocalories: kcal)
        }
        highVarEnergy[yesterday] = DailyActiveEnergySummary(localDay: yesterday, totalKilocalories: 500.0) // +100 kcal -> d = 100 / (1.4826*150) = 0.4497 < 0.5

        let highVarSnapshot = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: evalDate,
            calendar: calendar,
            hrvSamples: hrvSamples,
            restingHeartRateSamples: rhrSamples,
            sleepSegments: sleepSegments,
            activeEnergyByDay: highVarEnergy,
            earliestAuthorizedDates: [:],
            metricErrors: [:]
        )
        let highVarBaseline = PersonalBaselineCalculator.calculate(from: highVarSnapshot, evaluationDate: evalDate, calendar: calendar)
        #expect(abs((highVarBaseline.activeEnergy.median ?? -1) - 400.0) < 0.0001)
        #expect(abs((highVarBaseline.activeEnergy.mad ?? -1) - 150.0) < 0.0001)
        let highVarMinor = FatigueEstimator.estimate(
            from: highVarSnapshot,
            baseline: highVarBaseline,
            sleepGoalHours: 8.0,
            evaluationDate: evalDate,
            calendar: calendar
        )
        // ばらつきが大きい人にとって +100 kcal は軽微（0.45*S < 0.5*S）なので中立 15.0
        #expect(abs((highVarMinor.subScores["activity"] ?? -1) - 15.0) < 0.0001)
    }

    @Test func stage11RecentTrendEvaluationAllCasesAndTodayScoreIsolation() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let targetDay = calendar.startOfDay(for: evalDate)

        // [D-14, D-1] に安定したベースライン値を敷きつつ、直近7日 ([D-6, D] / 活動量は [D-7, D-1]) を日別上書きできるヘルパー
        func makeTrendSnapshot(
            baselineDays: Int = 14,
            hrvByOffset: [Int: Double?] = [:],
            rhrByOffset: [Int: Double?] = [:],
            sleepByOffset: [Int: Double?] = [:],
            actByOffset: [Int: Double?] = [:]
        ) -> HealthDataSnapshot {
            var hrvSamples: [HealthMetricSample] = []
            var rhrSamples: [HealthMetricSample] = []
            var sleepSegments: [RawSleepSegment] = []
            var energyByDay: [Date: DailyActiveEnergySummary] = [:]

            for offset in 0...14 {
                let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
                let sampleTime = calendar.date(byAdding: .hour, value: 6, to: day)!
                let inBaseline = offset >= 1 && offset <= baselineDays

                let hrvValue: Double? = hrvByOffset[offset] ?? (inBaseline || offset == 0 ? 50.0 : nil)
                if let hrvValue {
                    hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: sampleTime, value: hrvValue))
                }

                let rhrValue: Double? = rhrByOffset[offset] ?? (inBaseline || offset == 0 ? 60.0 : nil)
                if let rhrValue {
                    rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: sampleTime, value: rhrValue, isAppleWatchSource: true))
                }

                let sleepValue: Double? = sleepByOffset[offset] ?? (inBaseline || offset == 0 ? 7.5 : nil)
                if let sleepValue {
                    sleepSegments.append(RawSleepSegment(startDate: sampleTime.addingTimeInterval(-sleepValue * 3600), endDate: sampleTime, category: .asleepCore))
                }

                let actValue: Double? = actByOffset[offset] ?? ((offset >= 1 && offset <= baselineDays) ? 400.0 : nil)
                if let actValue {
                    energyByDay[day] = DailyActiveEnergySummary(localDay: day, totalKilocalories: actValue)
                }
            }

            return HealthDataProcessor.buildSnapshot(
                isHealthDataAvailable: true,
                fetchedAt: evalDate,
                calendar: calendar,
                hrvSamples: hrvSamples,
                restingHeartRateSamples: rhrSamples,
                sleepSegments: sleepSegments,
                activeEnergyByDay: energyByDay,
                earliestAuthorizedDates: [:],
                metricErrors: [:]
            )
        }

        // 1. 疲労蓄積傾向（複数指標が同時に悪化：HRV低下 + RHR上昇 + 主睡眠減少）＋ 当日スコアへ非加算
        let accumulatingSnapshot = makeTrendSnapshot(
            hrvByOffset: [0: 42.0, 1: 42.0, 2: 43.0],
            rhrByOffset: [0: 63.0, 1: 63.0, 2: 63.0],
            sleepByOffset: [0: 6.5, 1: 6.5, 2: 6.5]
        )
        let accBaseline = PersonalBaselineCalculator.calculate(from: accumulatingSnapshot, evaluationDate: evalDate, calendar: calendar)
        let accEngine = ConditionScoringEngine.evaluate(
            snapshot: accumulatingSnapshot,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        let accFatigueOnly = FatigueEstimator.estimate(
            from: accumulatingSnapshot,
            baseline: accBaseline,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(accEngine.recentTrend.status == .accumulating)
        #expect(accEngine.fatigue.score == accFatigueOnly.score)

        // 2. おおむね安定（大きな変化なし）
        let stableSnapshot = makeTrendSnapshot()
        let stableEval = ConditionScoringEngine.evaluate(snapshot: stableSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(stableEval.recentTrend.status == .stable)

        // 3. 回復傾向（複数指標が同時に改善：HRV上昇 + RHR低下 + 主睡眠十分）
        let recoveringSnapshot = makeTrendSnapshot(
            hrvByOffset: [0: 57.0, 1: 57.0, 2: 56.0],
            rhrByOffset: [0: 57.0, 1: 57.0, 2: 57.0],
            sleepByOffset: [0: 8.5, 1: 8.5, 2: 8.5]
        )
        let recoveringEval = ConditionScoringEngine.evaluate(snapshot: recoveringSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(recoveringEval.recentTrend.status == .recovering)

        // 4. 判定不能（基準値6日未満）
        let shortBaselineSnapshot = makeTrendSnapshot(baselineDays: 6)
        let shortBaselineEval = ConditionScoringEngine.evaluate(snapshot: shortBaselineSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(shortBaselineEval.recentTrend.status == .indeterminate)

        // 5. HRVのみ変化（単一指標では疲労蓄積・回復と判定しない）
        let hrvOnlySnapshot = makeTrendSnapshot(hrvByOffset: [0: 40.0, 1: 40.0, 2: 40.0])
        let hrvOnlyEval = ConditionScoringEngine.evaluate(snapshot: hrvOnlySnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(hrvOnlyEval.recentTrend.status == .stable)

        // 6. 安静時心拍数のみ変化（悪化・改善いずれもおおむね安定）
        let rhrOnlyWorseSnapshot = makeTrendSnapshot(rhrByOffset: [0: 64.0, 1: 64.0, 2: 64.0])
        let rhrOnlyWorseEval = ConditionScoringEngine.evaluate(snapshot: rhrOnlyWorseSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(rhrOnlyWorseEval.recentTrend.status == .stable)
        let rhrOnlyBetterSnapshot = makeTrendSnapshot(rhrByOffset: [0: 56.0, 1: 56.0, 2: 56.0])
        let rhrOnlyBetterEval = ConditionScoringEngine.evaluate(snapshot: rhrOnlyBetterSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(rhrOnlyBetterEval.recentTrend.status == .stable)

        // 7. 複数指標が同時に悪化（HRV + 主睡眠）
        let multiWorseSnapshot = makeTrendSnapshot(
            hrvByOffset: [0: 42.0, 1: 42.0, 2: 42.0],
            sleepByOffset: [0: 6.5, 1: 6.5, 2: 6.5]
        )
        let multiWorseEval = ConditionScoringEngine.evaluate(snapshot: multiWorseSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(multiWorseEval.recentTrend.status == .accumulating)

        // 8. 複数指標が同時に改善（RHR + 主睡眠）
        let multiBetterSnapshot = makeTrendSnapshot(
            rhrByOffset: [0: 57.0, 1: 57.0, 2: 57.0],
            sleepByOffset: [0: 8.5, 1: 8.5, 2: 8.5]
        )
        let multiBetterEval = ConditionScoringEngine.evaluate(snapshot: multiBetterSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(multiBetterEval.recentTrend.status == .recovering)

        // 9. 一時的な変動（前半悪化後に基準付近へ戻った場合は疲労蓄積と判定しない）
        let transientSpikeSnapshot = makeTrendSnapshot(
            hrvByOffset: [5: 40.0, 4: 40.0, 2: 50.0, 1: 50.0, 0: 50.0],
            rhrByOffset: [5: 64.0, 4: 64.0, 2: 60.0, 1: 60.0, 0: 60.0],
            sleepByOffset: [5: 6.0, 4: 6.0, 2: 7.5, 1: 7.5, 0: 7.5]
        )
        let transientEval = ConditionScoringEngine.evaluate(snapshot: transientSpikeSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(transientEval.recentTrend.status == .stable)

        // 10. HRVと安静時心拍数が逆方向に変化（矛盾時は自律神経矛盾として安定判定）
        let conflictSnapshot = makeTrendSnapshot(
            hrvByOffset: [0: 42.0, 1: 42.0, 2: 42.0],
            rhrByOffset: [0: 57.0, 1: 57.0, 2: 57.0]
        )
        let conflictEval = ConditionScoringEngine.evaluate(snapshot: conflictSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(conflictEval.recentTrend.status == .stable)
        #expect(conflictEval.recentTrend.hasAutonomicConflict == true)

        // 11. 活動量の軽微な変化・低下では蓄積や回復に傾かないこと
        let minorActPlusOneWorse = makeTrendSnapshot(
            sleepByOffset: [0: 6.5, 1: 6.5, 2: 6.5],
            actByOffset: [1: 430.0, 2: 430.0, 3: 430.0] // d = 0.375 < 0.5
        )
        let minorActEval = ConditionScoringEngine.evaluate(snapshot: minorActPlusOneWorse, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(minorActEval.recentTrend.status == .stable)

        let lowActPlusOneBetter = makeTrendSnapshot(
            sleepByOffset: [0: 8.5, 1: 8.5, 2: 8.5],
            actByOffset: [1: 200.0, 2: 200.0, 3: 200.0]
        )
        let lowActEval = ConditionScoringEngine.evaluate(snapshot: lowActPlusOneBetter, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(lowActEval.recentTrend.status == .stable)

        // 12. データ欠損境界：主要2指標欠損は判定不能、直近3日中の有効日数不足も判定不能
        let twoPrimaryMissingSnapshot = makeTrendSnapshot(
            rhrByOffset: [0: nil, 1: nil, 2: nil, 3: nil, 4: nil, 5: nil, 6: nil],
            sleepByOffset: [0: nil, 1: nil, 2: nil, 3: nil, 4: nil, 5: nil, 6: nil]
        )
        let twoMissingEval = ConditionScoringEngine.evaluate(snapshot: twoPrimaryMissingSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(twoMissingEval.recentTrend.status == .indeterminate)

        let recentMissingSnapshot = makeTrendSnapshot(
            hrvByOffset: [0: nil, 1: nil, 2: nil],
            rhrByOffset: [0: nil, 1: nil, 2: nil]
        )
        let recentMissingEval = ConditionScoringEngine.evaluate(snapshot: recentMissingSnapshot, sleepGoalHours: 7.5, evaluationDate: evalDate, calendar: calendar)
        #expect(recentMissingEval.recentTrend.status == .indeterminate)
    }

    @MainActor
    @Test func stage11TrendDisplayConsistencyPersistenceHistoryRestoreAndFailureIsolation() async throws {
        // 1. BUSINESS / CASUAL 文言仕様と CASUAL 数値非表示の確認
        #expect(RecentFatigueTrendStatus.accumulating.businessIcon == "↗")
        #expect(RecentFatigueTrendStatus.accumulating.businessLabel == "疲労蓄積傾向")
        #expect(RecentFatigueTrendStatus.stable.businessIcon == "→")
        #expect(RecentFatigueTrendStatus.stable.businessLabel == "おおむね安定")
        #expect(RecentFatigueTrendStatus.recovering.businessIcon == "↘")
        #expect(RecentFatigueTrendStatus.recovering.businessLabel == "回復傾向")
        #expect(RecentFatigueTrendStatus.indeterminate.businessIcon == "—")
        #expect(RecentFatigueTrendStatus.indeterminate.businessLabel == "判定できません")

        #expect(RecentFatigueTrendStatus.accumulating.casualTitle == "😮💨 最近お疲れ気味")
        #expect(RecentFatigueTrendStatus.stable.casualTitle == "😌 いつもどおりの調子")
        #expect(RecentFatigueTrendStatus.recovering.casualTitle == "😊 回復してきています！")
        #expect(RecentFatigueTrendStatus.indeterminate.casualTitle == "データ不足のため判定できません")

        for status in RecentFatigueTrendStatus.allCases {
            let combinedCasual = status.casualTitle + (status.casualSupplement ?? "")
            #expect(combinedCasual.rangeOfCharacter(from: .decimalDigits) == nil)
        }

        // 2. Store 保存・モード切替不変性・履歴復元・失敗時保護・旧データ互換・削除リセット
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 15, 10, 0, calendar: calendar)
        let targetDay = calendar.startOfDay(for: t0)
        let tFail = makeDate(2026, 12, 15, 12, 0, calendar: calendar)

        var hrvSamples: [HealthMetricSample] = []
        var rhrSamples: [HealthMetricSample] = []
        var sleepSegments: [RawSleepSegment] = []
        var energyByDay: [Date: DailyActiveEnergySummary] = [:]
        for offset in 0...14 {
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            let sampleTime = calendar.date(byAdding: .hour, value: 6, to: day)!
            let isRecent = offset <= 2
            hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: sampleTime, value: isRecent ? 42.0 : 50.0))
            rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: sampleTime, value: isRecent ? 63.0 : 60.0, isAppleWatchSource: true))
            let sleepHours = isRecent ? 6.5 : 7.5
            sleepSegments.append(RawSleepSegment(startDate: sampleTime.addingTimeInterval(-sleepHours * 3600), endDate: sampleTime, category: .asleepCore))
            if offset >= 1 {
                energyByDay[day] = DailyActiveEnergySummary(localDay: day, totalKilocalories: 400.0)
            }
        }
        let accumulatingSnapshot = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: t0,
            calendar: calendar,
            hrvSamples: hrvSamples,
            restingHeartRateSamples: rhrSamples,
            sleepSegments: sleepSegments,
            activeEnergyByDay: energyByDay,
            earliestAuthorizedDates: [:],
            metricErrors: [:]
        )

        enum StubTrendError: LocalizedError {
            case failed
            var errorDescription: String? { "Stage 11 テスト用取得失敗" }
        }
        let provider = SequencedStubHealthDataProvider(
            snapshots: [accumulatingSnapshot],
            failAfterIndex: 1,
            error: StubTrendError.failed
        )

        let suiteName = "ConditionMonitorTests.stage11Trend.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        store.completeOnboarding()
        #expect(store.recentFatigueTrend.status == .indeterminate)

        await store.refreshConditionData(referenceDate: t0, calendar: calendar, trigger: .manual)
        #expect(store.recentFatigueTrend.status == .accumulating)
        let savedFatigueScore = try #require(store.fatigueSnapshot.score)
        #expect(store.estimateHistory.first?.recentTrendStatus == .accumulating)

        // BUSINESS / CASUAL 切替で判定結果と当日スコアが変わらないこと
        store.displayMode = .casual
        #expect(store.recentFatigueTrend.status == .accumulating)
        #expect(store.fatigueSnapshot.score == savedFatigueScore)
        store.displayMode = .business
        #expect(store.recentFatigueTrend.status == .accumulating)
        #expect(store.fatigueSnapshot.score == savedFatigueScore)

        // 再起動復元
        let relaunchedStore = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0.addingTimeInterval(600)
        )
        #expect(relaunchedStore.recentFatigueTrend.status == .accumulating)
        #expect(relaunchedStore.estimateHistory.first?.recentTrendStatus == .accumulating)

        // HealthKit 取得失敗時も前回の傾向・スコアを消去しないこと
        await relaunchedStore.refreshConditionData(referenceDate: tFail, calendar: calendar, trigger: .automatic)
        #expect(relaunchedStore.recentFatigueTrend.status == .accumulating)
        #expect(relaunchedStore.fatigueSnapshot.score == savedFatigueScore)

        // 全削除で判定不能へ初期化されること
        relaunchedStore.deleteAllAppData()
        #expect(relaunchedStore.recentFatigueTrend.status == .indeterminate)
        #expect(relaunchedStore.estimateHistory.isEmpty)

        // 旧履歴レコード (recentTrendStatusRaw == nil) は判定不能へフォールバックすること
        let legacyContext = ModelContext(container)
        legacyContext.insert(ConditionEstimateRecord(
            evaluatedAt: t0,
            targetDate: targetDay,
            targetDayKey: ConditionEstimateHistoryItem.localDayKey(for: targetDay, calendar: calendar),
            fatigueScore: 30,
            sleepinessScore: 25,
            fatigueLevelRaw: ScoreLevel.slightlyLow.rawValue,
            sleepinessLevelRaw: ScoreLevel.slightlyLow.rawValue,
            fatigueOverallStatusRaw: OverallEvaluationStatus.normal.rawValue,
            sleepinessOverallStatusRaw: OverallEvaluationStatus.normal.rawValue,
            fatigueSufficiencyPercent: 100,
            sleepinessSufficiencyPercent: 100,
            fatigueMissingItems: [],
            sleepinessMissingItems: [],
            baselineSummaryText: "旧履歴テスト",
            fatigueReasonText: "旧理由",
            sleepinessReasonText: "旧眠気理由",
            dataSummary: "旧データ要約",
            healthKitFetchedAt: t0
        ))
        try legacyContext.save()

        let legacyStore = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0.addingTimeInterval(1200)
        )
        #expect(legacyStore.recentFatigueTrend.status == .indeterminate)
        #expect(legacyStore.estimateHistory.first?.recentTrendStatus == .indeterminate)
    }

    // MARK: - Scoring Logic Improvement Tests (Section 11)

    private func makeHourlyBuckets(
        from start: Date,
        to end: Date,
        totalKilocalories: Double?
    ) -> [HourlyActiveEnergyBucket] {
        var buckets: [HourlyActiveEnergyBucket] = []
        let totalSeconds = end.timeIntervalSince(start)
        guard totalSeconds > 0 else { return [] }
        let hourlyValue = totalKilocalories.map { $0 / (totalSeconds / 3600.0) }
        var cursor = start
        while cursor < end {
            let next = min(end, cursor.addingTimeInterval(3600.0))
            buckets.append(
                HourlyActiveEnergyBucket(
                    startDate: cursor,
                    endDate: next,
                    kilocalories: hourlyValue
                )
            )
            cursor = next
        }
        return buckets
    }

    private func makeRollingCycleSnapshot(
        evaluationDate: Date,
        calendar: Calendar,
        baselineDaysCount: Int = 12,
        wakeHour: Int = 7,
        baselineMainSleepHours: Double = 7.5,
        baselineAwakeMinutes: Double? = 10.0,
        baselineHRV: Double? = 50.0,
        baselineRHR: Double? = 60.0,
        baselineDailyEnergyKcal: Double? = 480.0,
        baselineHRVContext: MeasurementContext = .awake,
        baselineRHRContext: MeasurementContext = .awake,
        includeTodayCurrentSleep: Bool = true,
        todayHRVSamples: [HealthMetricSample]? = nil,
        todayRHRSamples: [HealthMetricSample]? = nil,
        todayRollingEnergyKcal: Double? = 480.0,
        extraSleepSegments: [RawSleepSegment] = []
    ) -> HealthDataSnapshot {
        let targetDay = calendar.startOfDay(for: evaluationDate)
        var hrvSamples: [HealthMetricSample] = []
        var rhrSamples: [HealthMetricSample] = []
        var sleepSegments: [RawSleepSegment] = []
        var hourlyBuckets: [HourlyActiveEnergyBucket] = []

        var didSkipCurrentMainSleep = false
        for offset in 0...max(1, baselineDaysCount) {
            let day = calendar.date(byAdding: .day, value: -offset, to: targetDay)!
            let wakeEnd = calendar.date(byAdding: .hour, value: wakeHour, to: day)!
            if wakeEnd <= evaluationDate {
                if !includeTodayCurrentSleep && !didSkipCurrentMainSleep {
                    didSkipCurrentMainSleep = true
                } else {
                    let awakeSeconds = (baselineAwakeMinutes ?? 0) * 60.0
                    let totalSpan = baselineMainSleepHours * 3600.0 + awakeSeconds
                    let sleepStart = wakeEnd.addingTimeInterval(-totalSpan)
                    if let baselineAwakeMinutes, baselineAwakeMinutes > 0 {
                        let mid = sleepStart.addingTimeInterval(baselineMainSleepHours * 1800.0)
                        let awakeEnd = mid.addingTimeInterval(awakeSeconds)
                        sleepSegments.append(RawSleepSegment(startDate: sleepStart, endDate: mid, category: .asleepCore, isAppleWatchSource: true))
                        sleepSegments.append(RawSleepSegment(startDate: mid, endDate: awakeEnd, category: .awake, isAppleWatchSource: true))
                        sleepSegments.append(RawSleepSegment(startDate: awakeEnd, endDate: wakeEnd, category: .asleepREM, isAppleWatchSource: true))
                    } else {
                        sleepSegments.append(RawSleepSegment(startDate: sleepStart, endDate: wakeEnd, category: .asleepCore, isAppleWatchSource: true))
                    }
                }
            }
        }

        for offset in 1...max(1, baselineDaysCount) {
            let binEnd = evaluationDate.addingTimeInterval(-Double(offset) * 24.0 * 3600.0)
            let binStart = evaluationDate.addingTimeInterval(-Double(offset + 1) * 24.0 * 3600.0)
            let candidateDays = [calendar.startOfDay(for: binEnd), calendar.startOfDay(for: binStart)]

            if let baselineHRV {
                let ts = candidateDays.lazy.map { baseDay -> Date in
                    let sampleWake = calendar.date(byAdding: .hour, value: wakeHour, to: baseDay)!
                    return (baselineHRVContext == .duringSleep)
                        ? sampleWake.addingTimeInterval(-2.0 * 3600.0)
                        : sampleWake.addingTimeInterval(4.0 * 3600.0)
                }.first { $0 > binStart && $0 <= binEnd }
                if let ts {
                    hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: ts, value: baselineHRV, isAppleWatchSource: true))
                }
            }
            if let baselineRHR {
                let ts = candidateDays.lazy.map { baseDay -> Date in
                    let sampleWake = calendar.date(byAdding: .hour, value: wakeHour, to: baseDay)!
                    return (baselineRHRContext == .duringSleep)
                        ? sampleWake.addingTimeInterval(-2.0 * 3600.0)
                        : sampleWake.addingTimeInterval(4.0 * 3600.0)
                }.first { $0 > binStart && $0 <= binEnd }
                if let ts {
                    rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: ts, value: baselineRHR, isAppleWatchSource: true))
                }
            }
            if let baselineDailyEnergyKcal {
                hourlyBuckets.append(contentsOf: makeHourlyBuckets(from: binStart, to: binEnd, totalKilocalories: baselineDailyEnergyKcal))
            }
        }

        let evalDayWake = calendar.date(byAdding: .hour, value: wakeHour, to: targetDay)!
        let awakeDefaultTS = (evalDayWake <= evaluationDate)
            ? evaluationDate.addingTimeInterval(-1800.0)
            : evaluationDate.addingTimeInterval(-6.0 * 3600.0)
        let latestCompletedWake = (evalDayWake <= evaluationDate)
            ? evalDayWake
            : calendar.date(byAdding: .day, value: -1, to: evalDayWake)!
        let sleepDefaultTS = latestCompletedWake.addingTimeInterval(-2.0 * 3600.0)

        if let todayHRVSamples {
            hrvSamples.append(contentsOf: todayHRVSamples)
        } else if let baselineHRV {
            let defaultTS = (baselineHRVContext == .duringSleep) ? sleepDefaultTS : awakeDefaultTS
            hrvSamples.append(HealthMetricSample(kind: .hrv, measuredAt: defaultTS, value: baselineHRV, isAppleWatchSource: true))
        }

        if let todayRHRSamples {
            rhrSamples.append(contentsOf: todayRHRSamples)
        } else if let baselineRHR {
            let defaultTS = (baselineRHRContext == .duringSleep) ? sleepDefaultTS : awakeDefaultTS
            rhrSamples.append(HealthMetricSample(kind: .restingHeartRate, measuredAt: defaultTS, value: baselineRHR, isAppleWatchSource: true))
        }

        if let todayRollingEnergyKcal {
            let currentStart = evaluationDate.addingTimeInterval(-24.0 * 3600.0)
            hourlyBuckets.append(contentsOf: makeHourlyBuckets(from: currentStart, to: evaluationDate, totalKilocalories: todayRollingEnergyKcal))
        }

        sleepSegments.append(contentsOf: extraSleepSegments)

        let earliest = calendar.date(byAdding: .day, value: -16, to: targetDay)!
        return HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: evaluationDate,
            calendar: calendar,
            hrvSamples: hrvSamples.sorted { $0.measuredAt < $1.measuredAt },
            restingHeartRateSamples: rhrSamples.sorted { $0.measuredAt < $1.measuredAt },
            sleepSegments: sleepSegments.sorted { $0.startDate < $1.startDate },
            activeEnergyByDay: [:],
            hourlyActiveEnergyBuckets: hourlyBuckets.sorted { $0.startDate < $1.startDate },
            earliestAuthorizedDates: [
                .hrv: earliest,
                .restingHeartRate: earliest,
                .sleep: earliest,
                .activeEnergy: earliest
            ],
            metricErrors: [:]
        )
    }

    @Test func scoringImprovement1PostMidnightEvaluationUsesPriorSleepAndRollingMetrics() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 9, 1, 45, calendar: calendar)

        let snapshot = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 12,
            wakeHour: 7,
            baselineMainSleepHours: 7.5,
            baselineHRV: 50.0,
            baselineRHR: 60.0,
            baselineDailyEnergyKcal: 480.0,
            baselineHRVContext: .duringSleep,
            baselineRHRContext: .awake,
            todayHRVSamples: [
                HealthMetricSample(
                    kind: .hrv,
                    measuredAt: makeDate(2026, 12, 8, 4, 30, calendar: calendar),
                    value: 44.0,
                    isAppleWatchSource: true
                )
            ],
            todayRHRSamples: [
                HealthMetricSample(
                    kind: .restingHeartRate,
                    measuredAt: makeDate(2026, 12, 8, 12, 0, calendar: calendar),
                    value: 64.0,
                    isAppleWatchSource: true
                )
            ],
            todayRollingEnergyKcal: 600.0
        )

        let result = ConditionScoringEngine.evaluate(
            snapshot: snapshot,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )

        let boundary = try #require(result.sleepCycleBoundary)
        #expect(boundary.source == .medianWakeTime)
        #expect(abs(boundary.boundaryMinutesFromMidnight - 420.0) < 1.0)
        #expect(boundary.logicalTargetDay == makeDate(2026, 12, 8, 0, 0, calendar: calendar))
        #expect(result.fatigue.sufficiencyPercent == 100)
        #expect(result.fatigue.score != nil)
        #expect(result.sleepiness.sufficiencyPercent == 100)
        #expect(result.sleepiness.score != nil)
    }

    @Test func scoringImprovement2CrossMidnightSleepMergesIntoSingleSession() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 9, 9, 0, calendar: calendar)

        let segments: [RawSleepSegment] = [
            RawSleepSegment(
                startDate: makeDate(2026, 12, 8, 23, 30, calendar: calendar),
                endDate: makeDate(2026, 12, 9, 0, 30, calendar: calendar),
                category: .asleepCore,
                isAppleWatchSource: true
            ),
            RawSleepSegment(
                startDate: makeDate(2026, 12, 9, 0, 30, calendar: calendar),
                endDate: makeDate(2026, 12, 9, 0, 45, calendar: calendar),
                category: .awake,
                isAppleWatchSource: true
            ),
            RawSleepSegment(
                startDate: makeDate(2026, 12, 9, 0, 45, calendar: calendar),
                endDate: makeDate(2026, 12, 9, 6, 45, calendar: calendar),
                category: .asleepREM,
                isAppleWatchSource: true
            )
        ]

        let processed = HealthDataProcessor.processSleepSegments(
            segments,
            referenceDate: evalDate,
            calendar: calendar,
            cycleBoundaryMinutes: 300.0
        )

        #expect(processed.sessions.count == 1)
        let session = try #require(processed.sessions.first)
        #expect(session.isMainSleep == true)
        #expect(session.startDate == makeDate(2026, 12, 8, 23, 30, calendar: calendar))
        #expect(session.endDate == makeDate(2026, 12, 9, 6, 45, calendar: calendar))
        #expect(abs(session.sleepDurationHours - 7.0) < 0.001)
        #expect(abs(session.awakeDurationMinutes - 15.0) < 0.001)
        #expect(session.assignedSleepCycleDay == makeDate(2026, 12, 9, 0, 0, calendar: calendar))
    }

    @Test func scoringImprovement3CircularMedianBoundaryWithoutCurrentOrFutureLeakage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let evalDay = calendar.startOfDay(for: evalDate)

        let minuteOffsets = [-10, -5, 0, 5, 10, -10, -5, 0, 5, 10]
        var priorSessions: [SleepSession] = []
        for (idx, offsetMin) in minuteOffsets.enumerated() {
            let cycleDay = calendar.date(byAdding: .day, value: -(idx + 2), to: evalDay)!
            let wakeDate = cycleDay.addingTimeInterval(Double(offsetMin) * 60.0)
            let sleepStart = wakeDate.addingTimeInterval(-7.0 * 3600.0)
            priorSessions.append(
                SleepSession(
                    startDate: sleepStart,
                    endDate: wakeDate,
                    assignedLocalDay: calendar.startOfDay(for: wakeDate),
                    asleepIntervals: [SleepTimeInterval(startDate: sleepStart, endDate: wakeDate)],
                    awakeIntervals: [],
                    sleepDurationSeconds: 7.0 * 3600.0,
                    awakeDurationSeconds: 0,
                    unrecordedGapSeconds: 0,
                    hasAwakeMeasurement: false,
                    isMainSleep: true
                )
            )
        }

        let cleanBoundary = SleepCycleBoundaryCalculator.calculate(
            from: priorSessions,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(cleanBoundary.source == .medianWakeTime)
        #expect((cleanBoundary.meanResultantLength ?? 0) > 0.90)
        let circularDeltaFromMidnight = abs(
            SleepCycleBoundaryCalculator.signedCircularDeltaMinutes(cleanBoundary.boundaryMinutesFromMidnight, from: 0.0)
        )
        #expect(circularDeltaFromMidnight <= 15.0)

        let currentEnd = makeDate(2026, 12, 15, 8, 30, calendar: calendar)
        let futureEnd = makeDate(2026, 12, 16, 15, 0, calendar: calendar)
        let pollutedSessions = priorSessions + [
            SleepSession(
                startDate: currentEnd.addingTimeInterval(-7.0 * 3600.0),
                endDate: currentEnd,
                assignedLocalDay: evalDay,
                asleepIntervals: [SleepTimeInterval(startDate: currentEnd.addingTimeInterval(-7.0 * 3600.0), endDate: currentEnd)],
                awakeIntervals: [],
                sleepDurationSeconds: 7.0 * 3600.0,
                awakeDurationSeconds: 0,
                unrecordedGapSeconds: 0,
                hasAwakeMeasurement: false,
                isMainSleep: true
            ),
            SleepSession(
                startDate: futureEnd.addingTimeInterval(-8.0 * 3600.0),
                endDate: futureEnd,
                assignedLocalDay: calendar.startOfDay(for: futureEnd),
                asleepIntervals: [SleepTimeInterval(startDate: futureEnd.addingTimeInterval(-8.0 * 3600.0), endDate: futureEnd)],
                awakeIntervals: [],
                sleepDurationSeconds: 8.0 * 3600.0,
                awakeDurationSeconds: 0,
                unrecordedGapSeconds: 0,
                hasAwakeMeasurement: false,
                isMainSleep: true
            )
        ]

        let pollutedBoundary = SleepCycleBoundaryCalculator.calculate(
            from: pollutedSessions,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(abs(pollutedBoundary.boundaryMinutesFromMidnight - cleanBoundary.boundaryMinutesFromMidnight) < 0.0001)
        #expect(pollutedBoundary.validSleepDaysCount == cleanBoundary.validSleepDaysCount)
    }

    @Test func scoringImprovement4FallbackBoundaryOnInsufficientOrIrregularSleepAndDamping() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 9, 0, calendar: calendar)
        let evalDay = calendar.startOfDay(for: evalDate)

        var insufficientSessions: [SleepSession] = []
        for offset in 1...6 {
            let day = calendar.date(byAdding: .day, value: -offset, to: evalDay)!
            let end = calendar.date(byAdding: .hour, value: 8, to: day)!
            let start = end.addingTimeInterval(-7.0 * 3600.0)
            insufficientSessions.append(
                SleepSession(
                    startDate: start,
                    endDate: end,
                    assignedLocalDay: day,
                    asleepIntervals: [SleepTimeInterval(startDate: start, endDate: end)],
                    awakeIntervals: [],
                    sleepDurationSeconds: 7.0 * 3600.0,
                    awakeDurationSeconds: 0,
                    unrecordedGapSeconds: 0,
                    hasAwakeMeasurement: false,
                    isMainSleep: true
                )
            )
        }
        let insufficientResult = SleepCycleBoundaryCalculator.calculate(
            from: insufficientSessions,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(insufficientResult.source == .fallbackInsufficientData)
        #expect(insufficientResult.boundaryMinutesFromMidnight == 300.0)
        #expect(insufficientResult.isFallback == true)

        let irregularHours = [2, 11, 3, 12, 2, 13, 4, 14, 2, 12]
        var irregularSessions: [SleepSession] = []
        for (idx, hour) in irregularHours.enumerated() {
            let day = calendar.date(byAdding: .day, value: -(idx + 1), to: evalDay)!
            let end = calendar.date(byAdding: .hour, value: hour, to: day)!
            let start = end.addingTimeInterval(-6.5 * 3600.0)
            irregularSessions.append(
                SleepSession(
                    startDate: start,
                    endDate: end,
                    assignedLocalDay: day,
                    asleepIntervals: [SleepTimeInterval(startDate: start, endDate: end)],
                    awakeIntervals: [],
                    sleepDurationSeconds: 6.5 * 3600.0,
                    awakeDurationSeconds: 0,
                    unrecordedGapSeconds: 0,
                    hasAwakeMeasurement: false,
                    isMainSleep: true
                )
            )
        }
        let irregularResult = SleepCycleBoundaryCalculator.calculate(
            from: irregularSessions,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(irregularResult.source == .fallbackIrregularRhythm)
        #expect(irregularResult.boundaryMinutesFromMidnight == 300.0)
        #expect(irregularResult.isFallback == true)

        var regularEightAMSessions: [SleepSession] = []
        for offset in 1...10 {
            let day = calendar.date(byAdding: .day, value: -offset, to: evalDay)!
            let end = calendar.date(byAdding: .hour, value: 8, to: day)!
            let start = end.addingTimeInterval(-7.0 * 3600.0)
            regularEightAMSessions.append(
                SleepSession(
                    startDate: start,
                    endDate: end,
                    assignedLocalDay: day,
                    asleepIntervals: [SleepTimeInterval(startDate: start, endDate: end)],
                    awakeIntervals: [],
                    sleepDurationSeconds: 7.0 * 3600.0,
                    awakeDurationSeconds: 0,
                    unrecordedGapSeconds: 0,
                    hasAwakeMeasurement: false,
                    isMainSleep: true
                )
            )
        }
        let dampedResult = SleepCycleBoundaryCalculator.calculate(
            from: regularEightAMSessions,
            evaluationDate: evalDate,
            calendar: calendar,
            previousBoundaryMinutes: 360.0
        )
        #expect(dampedResult.source == .medianWakeTime)
        #expect(dampedResult.isDampedFromPrevious == true)
        #expect(abs(dampedResult.boundaryMinutesFromMidnight - 390.0) < 0.001)
    }

    @Test func scoringImprovement5NapIncludedIn72HourSleepTotal() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 15, 18, 0, calendar: calendar)

        var mainSegments: [RawSleepSegment] = []
        for day in [13, 14, 15] {
            mainSegments.append(
                RawSleepSegment(
                    startDate: makeDate(2026, 12, day, 0, 0, calendar: calendar),
                    endDate: makeDate(2026, 12, day, 6, 0, calendar: calendar),
                    category: .asleepCore,
                    isAppleWatchSource: true
                )
            )
        }
        let napSegment = RawSleepSegment(
            startDate: makeDate(2026, 12, 15, 13, 0, calendar: calendar),
            endDate: makeDate(2026, 12, 15, 14, 30, calendar: calendar),
            category: .asleepCore,
            isAppleWatchSource: true
        )

        let withoutNap = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: evalDate,
            calendar: calendar,
            hrvSamples: [],
            restingHeartRateSamples: [],
            sleepSegments: mainSegments,
            activeEnergyByDay: [:],
            earliestAuthorizedDates: [.sleep: makeDate(2026, 12, 1, 0, 0, calendar: calendar)],
            metricErrors: [:]
        )
        let withNap = HealthDataProcessor.buildSnapshot(
            isHealthDataAvailable: true,
            fetchedAt: evalDate,
            calendar: calendar,
            hrvSamples: [],
            restingHeartRateSamples: [],
            sleepSegments: mainSegments + [napSegment],
            activeEnergyByDay: [:],
            earliestAuthorizedDates: [.sleep: makeDate(2026, 12, 1, 0, 0, calendar: calendar)],
            metricErrors: [:]
        )

        #expect(withNap.allSleepSessions.filter { !$0.isMainSleep }.count == 1)
        #expect(abs((withoutNap.recent72HoursSleepHours ?? 0) - 18.0) < 0.001)
        #expect(abs((withNap.recent72HoursSleepHours ?? 0) - 19.5) < 0.001)
    }

    @Test func scoringImprovement6NapIncludingPostMidnightShortSleepNotTreatedAsMainSleep() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 10, 2, 15, calendar: calendar)

        let afternoonNap = RawSleepSegment(
            startDate: makeDate(2026, 12, 9, 14, 0, calendar: calendar),
            endDate: makeDate(2026, 12, 9, 15, 10, calendar: calendar),
            category: .asleepCore,
            isAppleWatchSource: true
        )
        let postMidnightShortNap = RawSleepSegment(
            startDate: makeDate(2026, 12, 10, 0, 20, calendar: calendar),
            endDate: makeDate(2026, 12, 10, 1, 50, calendar: calendar),
            category: .asleepCore,
            isAppleWatchSource: true
        )

        let snapshot = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 12,
            wakeHour: 6,
            baselineMainSleepHours: 7.0,
            extraSleepSegments: [afternoonNap, postMidnightShortNap]
        )
        let boundary = SleepCycleBoundaryCalculator.calculate(
            from: snapshot.allSleepSessions,
            evaluationDate: evalDate,
            calendar: calendar
        )
        let selectedMainSleep = HealthDataProcessor.latestCompletedMainSleep(
            in: snapshot,
            upTo: evalDate,
            cycleBoundary: boundary
        )

        let expectedMainEnd = makeDate(2026, 12, 9, 6, 0, calendar: calendar)
        #expect(selectedMainSleep?.endDate == expectedMainEnd)
        #expect(
            snapshot.allSleepSessions
                .filter { $0.endDate > expectedMainEnd && $0.endDate <= evalDate }
                .allSatisfy { !$0.isMainSleep }
        )

        let result = ConditionScoringEngine.evaluate(
            snapshot: snapshot,
            sleepGoalHours: 7.0,
            evaluationDate: evalDate,
            calendar: calendar
        )
        let wakeElement = try #require(result.sleepiness.elements.first { $0.id == "time_since_wake" })
        #expect(wakeElement.currentValueText.contains("20時間"))
    }

    @Test func scoringImprovement7MissingHRVAndRHRNotZeroAndContextMismatchAvoided() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 9, 14, 0, calendar: calendar)

        let missingHRVAndRHR = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 12,
            wakeHour: 7,
            baselineHRVContext: .awake,
            baselineRHRContext: .awake,
            todayHRVSamples: [],
            todayRHRSamples: []
        )
        let missingResult = ConditionScoringEngine.evaluate(
            snapshot: missingHRVAndRHR,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(missingResult.fatigue.subScores["hrv"] == nil)
        #expect(missingResult.fatigue.subScores["rhr"] == nil)
        #expect(missingResult.fatigue.missingItems.contains("心拍変動（HRV）"))
        #expect(missingResult.fatigue.missingItems.contains("安静時心拍数"))
        #expect(missingResult.fatigue.sufficiencyPercent == 45)
        #expect(missingResult.fatigue.score == nil)

        let mismatchedSnapshot = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 12,
            wakeHour: 7,
            baselineHRV: 55.0,
            baselineRHR: 56.0,
            baselineHRVContext: .duringSleep,
            baselineRHRContext: .duringSleep,
            todayHRVSamples: [
                HealthMetricSample(
                    kind: .hrv,
                    measuredAt: makeDate(2026, 12, 9, 12, 0, calendar: calendar),
                    value: 30.0,
                    isAppleWatchSource: true
                )
            ],
            todayRHRSamples: [
                HealthMetricSample(
                    kind: .restingHeartRate,
                    measuredAt: makeDate(2026, 12, 9, 12, 0, calendar: calendar),
                    value: 74.0,
                    isAppleWatchSource: true
                )
            ]
        )
        let mismatchResult = ConditionScoringEngine.evaluate(
            snapshot: mismatchedSnapshot,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(mismatchResult.fatigue.subScores["hrv"] == nil)
        #expect(mismatchResult.fatigue.subScores["rhr"] == nil)
        #expect(mismatchResult.fatigue.score == nil)
        let hrvElement = try #require(mismatchResult.fatigue.elements.first { $0.id == "hrv" })
        #expect(hrvElement.directionNote.contains("測定条件が異なる"))

        let matchedSnapshot = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 12,
            wakeHour: 7,
            baselineHRV: 55.0,
            baselineRHR: 56.0,
            baselineHRVContext: .duringSleep,
            baselineRHRContext: .duringSleep,
            todayHRVSamples: [
                HealthMetricSample(
                    kind: .hrv,
                    measuredAt: makeDate(2026, 12, 9, 4, 0, calendar: calendar),
                    value: 55.0,
                    isAppleWatchSource: true
                ),
                HealthMetricSample(
                    kind: .hrv,
                    measuredAt: makeDate(2026, 12, 9, 12, 0, calendar: calendar),
                    value: 20.0,
                    isAppleWatchSource: true
                )
            ],
            todayRHRSamples: [
                HealthMetricSample(
                    kind: .restingHeartRate,
                    measuredAt: makeDate(2026, 12, 9, 4, 0, calendar: calendar),
                    value: 56.0,
                    isAppleWatchSource: true
                ),
                HealthMetricSample(
                    kind: .restingHeartRate,
                    measuredAt: makeDate(2026, 12, 9, 12, 0, calendar: calendar),
                    value: 80.0,
                    isAppleWatchSource: true
                )
            ]
        )
        let matchedResult = ConditionScoringEngine.evaluate(
            snapshot: matchedSnapshot,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(abs((matchedResult.fatigue.subScores["hrv"] ?? -1) - 20.0) < 0.0001)
        #expect(abs((matchedResult.fatigue.subScores["rhr"] ?? -1) - 20.0) < 0.0001)
        #expect(matchedResult.fatigue.score != nil)
    }

    @Test func scoringImprovement8RollingActiveEnergyWindowsAlignCurrent24hAndBaseline() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 9, 1, 45, calendar: calendar)

        var rawHourlySamples: [(measuredAt: Date, kilocalories: Double)] = []
        let queryStart = evalDate.addingTimeInterval(-15.0 * 24.0 * 3600.0)
        for hourOffset in 0..<(14 * 24) {
            let t = queryStart.addingTimeInterval(Double(hourOffset) * 3600.0 + 1800.0)
            rawHourlySamples.append((measuredAt: t, kilocalories: 20.0))
        }
        let rolling24hStart = evalDate.addingTimeInterval(-24.0 * 3600.0)
        for hourOffset in 0..<24 {
            let t = rolling24hStart.addingTimeInterval(Double(hourOffset) * 3600.0 + 1800.0)
            rawHourlySamples.append((measuredAt: t, kilocalories: 30.0))
        }

        let buckets = HealthDataProcessor.aggregateHourlyActiveEnergy(
            rawHourlySamples,
            queryStart: queryStart,
            queryEnd: evalDate,
            calendar: calendar
        )
        let unrecordedSum = HealthDataProcessor.rollingActiveEnergySum(
            buckets: buckets,
            from: queryStart.addingTimeInterval(-48.0 * 3600.0),
            to: queryStart.addingTimeInterval(-24.0 * 3600.0)
        )
        #expect(unrecordedSum == nil)

        let baseSnap = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 12,
            todayRollingEnergyKcal: nil
        )
        let fullSnapshot = HealthDataSnapshot(
            isHealthDataAvailable: baseSnap.isHealthDataAvailable,
            fetchedAt: baseSnap.fetchedAt,
            windowDays: baseSnap.windowDays,
            baselineWindowDays: baseSnap.baselineWindowDays,
            hrvSamplesByDay: baseSnap.hrvSamplesByDay,
            restingHeartRateSamplesByDay: baseSnap.restingHeartRateSamplesByDay,
            sleepSummariesByDay: baseSnap.sleepSummariesByDay,
            allSleepSessions: baseSnap.allSleepSessions,
            recent72HoursSleepHours: baseSnap.recent72HoursSleepHours,
            recent72HoursSleepIntervals: baseSnap.recent72HoursSleepIntervals,
            activeEnergyByDay: [:],
            hourlyActiveEnergyBuckets: buckets,
            earliestAuthorizedDates: baseSnap.earliestAuthorizedDates,
            metricErrors: [:],
            metricSummaries: baseSnap.metricSummaries,
            overallErrorMessage: nil
        )

        let baseline = PersonalBaselineCalculator.calculate(
            from: fullSnapshot,
            evaluationDate: evalDate,
            calendar: calendar
        )
        let fatigue = FatigueEstimator.estimate(
            from: fullSnapshot,
            baseline: baseline,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(baseline.usesRollingActiveEnergyBaseline == true)
        #expect(abs((baseline.activeEnergy.median ?? 0) - 480.0) < 0.001)
        #expect((fatigue.subScores["activity"] ?? 0) > 15.0)
    }

    @Test func scoringImprovement9InsufficientWeightsBelow70ReturnNilScore() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 9, 14, 0, calendar: calendar)

        let fatigue45 = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            todayHRVSamples: [],
            todayRHRSamples: []
        )
        let fatigueRes = ConditionScoringEngine.evaluate(
            snapshot: fatigue45,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(fatigueRes.fatigue.sufficiencyPercent == 45)
        #expect(fatigueRes.fatigue.sufficiencyStatus == .insufficient)
        #expect(fatigueRes.fatigue.score == nil)
        #expect(fatigueRes.fatigue.scoreLevel == nil)

        let sleepiness50 = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            includeTodayCurrentSleep: false
        )
        let sleepinessRes = ConditionScoringEngine.evaluate(
            snapshot: sleepiness50,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(sleepinessRes.sleepiness.sufficiencyPercent == 50)
        #expect(sleepinessRes.sleepiness.sufficiencyStatus == .insufficient)
        #expect(sleepinessRes.sleepiness.score == nil)
        #expect(sleepinessRes.sleepiness.scoreLevel == nil)
    }

    @Test func scoringImprovement10PrimaryMetricGuardEnforcedEvenAtOrAbove70Percent() throws {
        let guardedEval = ScoreSufficiencyEvaluator.evaluate(
            components: [
                .init(id: "aux_a", weightPercent: 40, subScore: 70.0),
                .init(id: "aux_b", weightPercent: 35, subScore: 60.0)
            ],
            hasRequiredPrimaryMetric: false
        )
        #expect(guardedEval.sufficiencyPercent == 75)
        #expect(guardedEval.sufficiencyStatus == .partial)
        #expect(guardedEval.score == nil)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let evalDate = makeDate(2026, 12, 9, 14, 0, calendar: calendar)
        let insufficientBaselineSnap = makeRollingCycleSnapshot(
            evaluationDate: evalDate,
            calendar: calendar,
            baselineDaysCount: 5,
            todayRollingEnergyKcal: 900.0
        )
        let res = ConditionScoringEngine.evaluate(
            snapshot: insufficientBaselineSnap,
            sleepGoalHours: 7.5,
            evaluationDate: evalDate,
            calendar: calendar
        )
        #expect(res.fatigue.score == nil)
        #expect(res.fatigue.overallStatus == .buildingBaseline)
        #expect(res.sleepiness.score == nil)
        #expect(res.sleepiness.overallStatus == .buildingBaseline)
    }

    @MainActor
    @Test func scoringImprovement11RetainedReferenceTracksEvaluatedAndSourceDatesWithoutContradiction() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let t1 = t0.addingTimeInterval(4.0 * 3600.0)

        let validSnap = makeRollingCycleSnapshot(
            evaluationDate: t0,
            calendar: calendar
        )
        let insufficientSnap = makeRollingCycleSnapshot(
            evaluationDate: t1,
            calendar: calendar,
            todayHRVSamples: [],
            todayRHRSamples: []
        )

        let provider = SequencedStubHealthDataProvider(snapshots: [validSnap, insufficientSnap])
        let suiteName = "ConditionMonitorTests.section11Ref.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )

        await store.refreshConditionData(referenceDate: t0, calendar: calendar)
        let firstFatigueScore = try #require(store.fatigueSnapshot.score)
        let firstSourceDate = try #require(store.fatigueSnapshot.latestSourceDataDate)
        #expect(store.resolvedFreshnessState(for: .fatigue, at: t0) == .latest)
        #expect(store.resolvedDisplayStatus(for: .fatigue, at: t0) == .latest)

        await store.refreshConditionData(referenceDate: t1, calendar: calendar)
        #expect(store.fatigueSnapshot.score == nil)
        #expect(store.resolvedFreshnessState(for: .fatigue, at: t1) == .reference)
        #expect(store.resolvedDisplayStatus(for: .fatigue, at: t1) == .reference)
        #expect(store.resolvedDisplayStatus(for: .fatigue, at: t1).badgeLabel == "参考値")

        let retained = try #require(store.fatigueSnapshot.retainedReference)
        #expect(retained.score == firstFatigueScore)
        #expect(retained.evaluatedAt == t0)
        #expect(retained.latestSourceDataDate == firstSourceDate)
    }

    @MainActor
    @Test func scoringImprovement12ExpiredScoresAreNeverTreatedAsLatestOrReference() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let sleepWakeDate = makeDate(2026, 12, 9, 8, 0, calendar: calendar)

        let hrvAnchorSample = HealthMetricSample(kind: .hrv, measuredAt: t0.addingTimeInterval(-600), value: 50.0, isAppleWatchSource: true)
        let rhrAnchorSample = HealthMetricSample(kind: .restingHeartRate, measuredAt: t0.addingTimeInterval(-600), value: 60.0, isAppleWatchSource: true)
        let validSnap = makeRollingCycleSnapshot(
            evaluationDate: t0,
            calendar: calendar,
            wakeHour: 8,
            todayHRVSamples: [hrvAnchorSample],
            todayRHRSamples: [rhrAnchorSample]
        )
        let emptyAfterSnap = makeRollingCycleSnapshot(
            evaluationDate: t0.addingTimeInterval(4.0 * 3600.0),
            calendar: calendar,
            wakeHour: 8,
            includeTodayCurrentSleep: false,
            todayHRVSamples: [],
            todayRHRSamples: [],
            todayRollingEnergyKcal: nil
        )

        let provider = SequencedStubHealthDataProvider(snapshots: [validSnap, emptyAfterSnap])
        let suiteName = "ConditionMonitorTests.section11Expiry.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )

        await store.refreshConditionData(referenceDate: t0, calendar: calendar)
        #expect(store.fatigueSnapshot.score != nil)
        #expect(store.sleepinessSnapshot.score != nil)

        await store.refreshConditionData(referenceDate: t0.addingTimeInterval(4.0 * 3600.0), calendar: calendar)

        let plus10h = t0.addingTimeInterval(10.0 * 3600.0)
        #expect(store.resolvedFreshnessState(for: .sleepiness, at: plus10h) == .reference)
        #expect(store.resolvedFreshnessState(for: .fatigue, at: plus10h) == .reference)

        let plus13h = t0.addingTimeInterval(13.0 * 3600.0)
        #expect(store.resolvedFreshnessState(for: .sleepiness, at: plus13h) == .expired)
        let sleepinessStatus13h = store.resolvedDisplayStatus(for: .sleepiness, at: plus13h)
        #expect(sleepinessStatus13h != .latest && sleepinessStatus13h != .reference)
        #expect(store.resolvedFreshnessState(for: .fatigue, at: plus13h) == .reference)

        let plus37h = t0.addingTimeInterval(37.0 * 3600.0)
        #expect(store.resolvedFreshnessState(for: .fatigue, at: plus37h) == .expired)
        let fatigueStatus37h = store.resolvedDisplayStatus(for: .fatigue, at: plus37h)
        #expect(fatigueStatus37h != .latest && fatigueStatus37h != .reference)
    }

    @MainActor
    @Test func scoringImprovement13HealthKitObserverNotificationTriggersReevaluationAndUpdatesFreshness() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let t1 = t0.addingTimeInterval(1800.0)

        let initialSnap = makeRollingCycleSnapshot(
            evaluationDate: t0,
            calendar: calendar,
            todayHRVSamples: [],
            todayRHRSamples: []
        )
        let completeSnap = makeRollingCycleSnapshot(
            evaluationDate: t1,
            calendar: calendar
        )

        let client = MockObserverHealthKitStoreClient(isHealthDataAvailable: true)
        client.configureSamples(from: initialSnap)
        let service = HealthKitService(client: client)

        let suiteName = "ConditionMonitorTests.section11Observer.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: service,
            now: t0
        )
        store.completeOnboarding()
        store.hasRequestedHealthKitAuthorization = true

        await store.refreshConditionData(referenceDate: t0, calendar: calendar)
        #expect(store.fatigueSnapshot.score == nil)
        #expect(store.resolvedDisplayStatus(for: .fatigue, at: t0) == .insufficient)

        client.configureSamples(from: completeSnap)
        let counter = CompletionCounter()
        await store.handleHealthKitObserverNotification(for: .hrv, error: nil, receivedAt: t1, calendar: calendar) {
            counter.increment()
        }

        #expect(counter.count == 1)
        #expect(store.observerNotificationCount == 1)
        #expect(store.fatigueSnapshot.score != nil)
        #expect(store.sleepinessSnapshot.score != nil)
        #expect(store.resolvedFreshnessState(for: .fatigue, at: t1) == .latest)
        #expect(store.resolvedDisplayStatus(for: .fatigue, at: t1) == .latest)
    }

    @Test func scoringImprovement14TimezoneShiftPreservesAbsoluteInstantsAndUpdatesLocalCycle() throws {
        var tokyoCal = Calendar(identifier: .gregorian)
        tokyoCal.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        var laCal = Calendar(identifier: .gregorian)
        laCal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))

        let evalInstant = makeDate(2026, 12, 9, 1, 45, calendar: tokyoCal)
        let snapshot = makeRollingCycleSnapshot(
            evaluationDate: evalInstant,
            calendar: tokyoCal,
            baselineDaysCount: 12,
            wakeHour: 7
        )

        let tokyoEval = ConditionScoringEngine.evaluate(
            snapshot: snapshot,
            sleepGoalHours: 7.5,
            evaluationDate: evalInstant,
            calendar: tokyoCal
        )
        let laEval = ConditionScoringEngine.evaluate(
            snapshot: snapshot,
            sleepGoalHours: 7.5,
            evaluationDate: evalInstant,
            calendar: laCal
        )

        #expect(tokyoEval.fatigue.subScores["hrv"] == laEval.fatigue.subScores["hrv"])
        #expect(tokyoEval.fatigue.subScores["rhr"] == laEval.fatigue.subScores["rhr"])
        #expect(tokyoEval.fatigue.subScores["activity"] == laEval.fatigue.subScores["activity"])
        #expect(tokyoEval.sleepiness.subScores["time_since_wake"] == laEval.sleepiness.subScores["time_since_wake"])

        let tokyoBoundary = try #require(tokyoEval.sleepCycleBoundary)
        let laBoundary = try #require(laEval.sleepCycleBoundary)
        #expect(tokyoBoundary.formattedBoundaryTime == "07:00")
        #expect(laBoundary.formattedBoundaryTime == "14:00")
    }

    @MainActor
    @Test func scoringImprovement15CasualModeNeverOutputsHealthScoresOrNumbers() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let snap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)

        let provider = SequencedStubHealthDataProvider(snapshots: [snap])
        let suiteName = "ConditionMonitorTests.section11Casual.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )
        await store.refreshConditionData(referenceDate: t0, calendar: calendar)
        #expect(store.fatigueSnapshot.score != nil)
        #expect(store.sleepinessSnapshot.score != nil)

        store.nameTagDisplayMode = .casual
        let casualPayload = store.buildNameTagPayload()
        #expect(casualPayload.displayMode == .casual)
        #expect(casualPayload.fatigueScore == nil)
        #expect(casualPayload.fatigueLevelText == nil)
        #expect(casualPayload.sleepinessScore == nil)
        #expect(casualPayload.sleepinessLevelText == nil)

        let wire = store.buildNameTagWirePayload()
        let encoded = try JSONEncoder().encode(wire)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(jsonObject["mode"] as? String == "casual")
        #expect(jsonObject["fatigueScore"] == nil)
        #expect(jsonObject["fatigueLevel"] == nil)
        #expect(jsonObject["sleepinessScore"] == nil)
        #expect(jsonObject["sleepinessLevel"] == nil)
        #expect((jsonObject["message"] as? String)?.isEmpty == false)
    }

    @MainActor
    @Test func scoringImprovement16WirePayloadKeepsUnmeasuredScoresAsNullIncludingDuringRetainedReference() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let t1 = t0.addingTimeInterval(4.0 * 3600.0)

        let validSnap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let missingSnap = makeRollingCycleSnapshot(
            evaluationDate: t1,
            calendar: calendar,
            includeTodayCurrentSleep: false,
            todayHRVSamples: [],
            todayRHRSamples: [],
            todayRollingEnergyKcal: nil
        )

        let provider = SequencedStubHealthDataProvider(snapshots: [validSnap, missingSnap])
        let suiteName = "ConditionMonitorTests.section11WireNull.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let container = try ConditionModelContainerFactory.makeInMemory()

        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            now: t0
        )

        let initialWireData = try JSONEncoder().encode(store.buildNameTagWirePayload(displayMode: .business))
        let initialJSON = try #require(try JSONSerialization.jsonObject(with: initialWireData) as? [String: Any])
        #expect(initialJSON["fatigueScore"] is NSNull)
        #expect(initialJSON["sleepinessScore"] is NSNull)

        await store.refreshConditionData(referenceDate: t0, calendar: calendar)
        await store.refreshConditionData(referenceDate: t1, calendar: calendar)
        #expect(store.resolvedDisplayStatus(for: .fatigue, at: t1) == .reference)
        #expect(store.fatigueSnapshot.retainedReference != nil)
        #expect(store.fatigueSnapshot.score == nil)

        let payload = store.buildNameTagPayload(displayMode: .business)
        #expect(payload.fatigueScore == nil)
        #expect(payload.sleepinessScore == nil)

        let wireData = try JSONEncoder().encode(store.buildNameTagWirePayload(displayMode: .business))
        let json = try #require(try JSONSerialization.jsonObject(with: wireData) as? [String: Any])
        #expect(json["mode"] as? String == "business")
        #expect(json["fatigueScore"] is NSNull)
        #expect(json["fatigueLevel"] is NSNull)
        #expect(json["sleepinessScore"] is NSNull)
        #expect(json["sleepinessLevel"] is NSNull)
    }

    // MARK: - NameTag Auto-Sync Tests (Candidate 1: 2-A + 1-A)

    private func makeNameTagStatusJSON(
        hasPayload: Bool,
        isStale: Bool = false,
        localModeOverride: Bool = false,
        activeDisplayMode: String? = "business"
    ) -> [String: Any] {
        [
            "status": "ok",
            "hasPayload": hasPayload,
            "iphoneMode": hasPayload ? (activeDisplayMode ?? "business") : NSNull(),
            "activeDisplayMode": hasPayload ? (activeDisplayMode ?? "business") : NSNull(),
            "localModeOverride": localModeOverride,
            "updatedAt": hasPayload ? "2026-12-09T09:00:00+09:00" : NSNull(),
            "lastReceivedAt": hasPayload ? "2026-12-09T09:00:00+09:00" : NSNull(),
            "isStale": isStale,
            "displayBackend": "framebuffer:/dev/fb0",
            "rotation": 90,
            "touchAvailable": false,
            "touchStatus": "未利用",
            "touchEventCount": 0
        ]
    }

    private func makeNameTagSendOKJSON(mode: String = "business") -> [String: Any] {
        [
            "status": "ok",
            "mode": mode,
            "receivedAt": "2026-12-09T09:05:00+09:00",
            "rendered": true
        ]
    }

    @MainActor
    private func makeConfiguredAutoSyncStore(
        snapshots: [HealthDataSnapshot],
        session: StubWiFiHTTPSession,
        now: Date
    ) throws -> (store: MockConditionStore, defaults: UserDefaults, suiteName: String) {
        let provider = SequencedStubHealthDataProvider(snapshots: snapshots)
        let suiteName = "ConditionMonitorTests.nameTagAutoSync.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let container = try ConditionModelContainerFactory.makeInMemory()
        let store = MockConditionStore(
            userDefaults: defaults, tokenVault: TestTokenVault(defaults: defaults),
            modelContainer: container,
            healthDataProvider: provider,
            wifiSession: session,
            now: now
        )
        store.saveProfile(UserProfile(name: "佐藤 花子", company: "検証株式会社", department: "開発部", title: "担当"))
        store.completeOnboarding()
        store.hasRequestedHealthKitAuthorization = true
        store.nameTagServerHost = "192.168.50.9"
        store.nameTagServerPort = 5001
        store.nameTagAuthToken = "test-secret-token"
        return (store, defaults, suiteName)
    }

    @MainActor
    @Test func nameTagAutoSyncDefaultDisabledMakesNoNetworkRequests() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let snap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(snapshots: [snap], session: session, now: t0)
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        #expect(setup.store.isNameTagAutoSyncEnabled == false)
        #expect(setup.store.nameTagAutoSyncScope == .casualOnly)

        await setup.store.handleAppActivation(now: t0, calendar: calendar)
        await setup.store.refreshConditionData(
            referenceDate: t0.addingTimeInterval(3600.0),
            calendar: calendar,
            trigger: .healthKitObserver
        )

        #expect(session.recordedRequests.isEmpty)
    }

    @MainActor
    @Test func nameTagAutoSync2ARecoversWaitingAndStalePiAndSkipsFreshPi() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let snap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(snapshots: [snap], session: session, now: t0)
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        let store = setup.store
        store.isNameTagAutoSyncEnabled = true
        store.nameTagAutoSyncScope = .followNameTagMode
        store.nameTagDisplayMode = .business

        // 1. Pi 再起動直後（hasPayload == false）-> GET /api/status の後 POST /api/nametag で自動復旧
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagStatusJSON(hasPayload: false))
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "business"))
        let recovered = await store.performNameTagAutoRecoveryIfNeeded(now: t0)
        #expect(recovered == true)
        #expect(store.lastNameTagAutoSyncSucceeded == true)
        #expect(session.recordedRequests.count == 2)
        #expect(session.recordedRequests[0].httpMethod == "GET")
        #expect(session.recordedRequests[0].url?.path == "/api/status")
        #expect(session.recordedRequests[1].httpMethod == "POST")
        #expect(session.recordedRequests[1].url?.path == "/api/nametag")

        // 2. 既に表示済み＆鮮度正常（hasPayload == true, isStale == false）-> POST しない
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagStatusJSON(hasPayload: true, isStale: false))
        let skipped = await store.performNameTagAutoRecoveryIfNeeded(now: t0.addingTimeInterval(600.0))
        #expect(skipped == false)
        #expect(session.recordedRequests.count == 3)

        // 3. 鮮度超過（isStale == true）-> 自動再送する
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagStatusJSON(hasPayload: true, isStale: true))
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "business"))
        let refreshedStale = await store.performNameTagAutoRecoveryIfNeeded(now: t0.addingTimeInterval(3700.0))
        #expect(refreshedStale == true)
        #expect(session.recordedRequests.count == 5)
        #expect(session.recordedRequests[4].httpMethod == "POST")
    }

    @MainActor
    @Test func nameTagAutoSync2ARespectsLocalModeOverrideAndDoesNotOverwrite() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let snap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(snapshots: [snap], session: session, now: t0)
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        setup.store.isNameTagAutoSyncEnabled = true
        setup.store.nameTagAutoSyncScope = .followNameTagMode
        session.enqueueJSONResponse(
            statusCode: 200,
            object: makeNameTagStatusJSON(hasPayload: true, isStale: true, localModeOverride: true, activeDisplayMode: "casual")
        )

        let sent = await setup.store.performNameTagAutoRecoveryIfNeeded(now: t0)
        #expect(sent == false)
        #expect(session.recordedRequests.count == 1)
        #expect(session.recordedRequests[0].httpMethod == "GET")
        #expect(setup.store.lastNameTagAutoSyncSucceeded == nil)
    }

    @MainActor
    @Test func nameTagAutoSync1ASendsOnlyOnPayloadDiffRespectsCooldownAndActivationDedup() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let t1TooSoon = t0.addingTimeInterval(60.0)   // t0 から 1分後（5分クールダウン内）
        let t2Same = t0.addingTimeInterval(600.0)     // t0 から 10分後（クールダウン経過・内容同一）
        let t3AfterCooldown = t0.addingTimeInterval(660.0) // t0 から 11分後（クールダウン経過・内容変化）

        let snap1 = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let snap2TooSoon = makeRollingCycleSnapshot(
            evaluationDate: t1TooSoon,
            calendar: calendar,
            todayHRVSamples: [
                HealthMetricSample(
                    kind: .hrv,
                    measuredAt: t1TooSoon.addingTimeInterval(-1200.0),
                    value: 30.0,
                    isAppleWatchSource: true
                )
            ]
        )
        let snap1Same = makeRollingCycleSnapshot(evaluationDate: t2Same, calendar: calendar)
        let snap2Later = makeRollingCycleSnapshot(
            evaluationDate: t3AfterCooldown,
            calendar: calendar,
            todayHRVSamples: [
                HealthMetricSample(
                    kind: .hrv,
                    measuredAt: t3AfterCooldown.addingTimeInterval(-1200.0),
                    value: 30.0,
                    isAppleWatchSource: true
                )
            ]
        )

        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(
            snapshots: [snap1, snap2TooSoon, snap1Same, snap2Later],
            session: session,
            now: t0
        )
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        let store = setup.store
        store.isNameTagAutoSyncEnabled = true
        store.nameTagAutoSyncScope = .followNameTagMode
        store.nameTagDisplayMode = .business

        // 1. 起動アクティブ化時：HK 自動更新 -> 1-A が 1回だけ GET+POST し、2-A は重複しない
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagStatusJSON(hasPayload: true, isStale: false))
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "business"))
        await store.handleAppActivation(now: t0, calendar: calendar)
        #expect(session.recordedRequests.count == 2)
        #expect(session.recordedRequests[1].httpMethod == "POST")

        // 2. スコア変化しても t0 から 5分クールダウン中は送信しない
        await store.refreshConditionData(referenceDate: t1TooSoon, calendar: calendar, trigger: .healthKitObserver)
        #expect(session.recordedRequests.count == 2)

        // 3. クールダウン経過後でも、送信済み内容と同一なら通信しない（差分なしスキップ）
        await store.refreshConditionData(referenceDate: t2Same, calendar: calendar, trigger: .healthKitObserver)
        #expect(session.recordedRequests.count == 2)

        // 実スコアの変化は固定デモの差分にならず送信を発生させない。
        await store.refreshConditionData(referenceDate: t3AfterCooldown, calendar: calendar, trigger: .healthKitObserver)
        #expect(session.recordedRequests.count == 2)
    }

    @MainActor
    @Test func nameTagAutoSyncScopeCasualOnlyBlocksBusinessAndPermitsCasualWithoutHealthNumbers() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let snap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(snapshots: [snap], session: session, now: t0)
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        let store = setup.store
        store.isNameTagAutoSyncEnabled = true
        store.nameTagAutoSyncScope = .casualOnly
        store.nameTagDisplayMode = .business

        // BUSINESS モード中は HTTP 送信を一切行わない
        await store.handleAppActivation(now: t0, calendar: calendar)
        #expect(session.recordedRequests.isEmpty)
        #expect(store.lastNameTagAutoSyncSucceeded == nil)

        // CASUAL モードへ切り替えると自動復旧し、健康スコアを含まない JSON のみ送信される
        store.nameTagDisplayMode = .casual
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagStatusJSON(hasPayload: false))
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "casual"))
        let sentCasual = await store.performNameTagAutoRecoveryIfNeeded(now: t0.addingTimeInterval(60.0))
        #expect(sentCasual == true)
        #expect(session.recordedRequests.count == 2)
        let postBody = try #require(session.recordedRequests[1].httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: postBody) as? [String: Any])
        #expect(json["mode"] as? String == "casual")
        #expect(json["fatigueScore"] == nil)
        #expect(json["sleepinessScore"] == nil)
        #expect((json["message"] as? String)?.isEmpty == false)
    }

    @MainActor
    @Test func nameTagAutoSyncUnmeasuredScoresRemainNullNotZeroOrRetainedReference() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let t1 = t0.addingTimeInterval(1800.0)

        let validSnap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let insufficientSnap = makeRollingCycleSnapshot(
            evaluationDate: t1,
            calendar: calendar,
            includeTodayCurrentSleep: false,
            todayHRVSamples: [],
            todayRHRSamples: [],
            todayRollingEnergyKcal: nil
        )
        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(snapshots: [validSnap, insufficientSnap], session: session, now: t0)
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        let store = setup.store
        store.isNameTagAutoSyncEnabled = true
        store.nameTagAutoSyncScope = .followNameTagMode
        store.nameTagDisplayMode = .business

        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagStatusJSON(hasPayload: true, isStale: false))
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "business"))
        await store.refreshConditionData(referenceDate: t0, calendar: calendar)

        // 実データの欠損はデモの差分にならず、実データを送らない。
        await store.refreshConditionData(referenceDate: t1, calendar: calendar)

        #expect(store.fatigueSnapshot.retainedReference != nil)
        #expect(store.resolvedDisplayStatus(for: .fatigue, at: t1) == .reference)
        #expect(session.recordedRequests.count == 2)

        let postBody = try #require(session.recordedRequests[1].httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: postBody) as? [String: Any])
        #expect(json["mode"] as? String == "business")
        #expect(json["name"] as? String == "DEMO")
        #expect(json["fatigueScore"] as? Int == 35)
        #expect(json["sleepinessScore"] as? Int == 55)
    }

    @MainActor
    @Test func nameTagAutoSyncFailureIsolatedFromManualStateAndDeleteResetsAllAutoSyncData() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 9, 0, calendar: calendar)
        let snap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(snapshots: [snap], session: session, now: t0)
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        let store = setup.store
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "business"))
        let manualOK = await store.sendCurrentNameTagPayload(displayMode: .business, now: t0)
        #expect(manualOK == true)
        let savedManualMessage = store.lastNameTagSendResultMessage

        // LAN 外タイムアウトでも手動送信成功表示やアプリ状態を壊さず、自動同期ステータスのみに記録する
        store.isNameTagAutoSyncEnabled = true
        store.nameTagAutoSyncScope = .followNameTagMode
        session.enqueueError(URLError(.timedOut))
        let recoveryOK = await store.performNameTagAutoRecoveryIfNeeded(now: t0.addingTimeInterval(60.0))
        #expect(recoveryOK == false)
        #expect(store.lastNameTagAutoSyncSucceeded == false)
        #expect(store.lastNameTagSendSucceeded == true)
        #expect(store.lastNameTagSendResultMessage == savedManualMessage)

        // 全削除で設定・キャッシュ・履歴すべてが初期状態へ戻る
        store.deleteAllAppData()
        #expect(store.isNameTagAutoSyncEnabled == false)
        #expect(store.nameTagAutoSyncScope == .casualOnly)
        #expect(store.lastSentNameTagFingerprint == nil)
        #expect(store.lastSuccessfulNameTagPostDate == nil)
        #expect(store.lastNameTagAutoSyncDate == nil)
        #expect(store.lastNameTagAutoSyncSucceeded == nil)
        #expect(store.lastNameTagAutoSyncResultMessage == nil)
    }

    @Test func tetheringFallbackConfigRejectsNonLocalHostDeduplicatesAndDoesNotFallbackOnUnauthorized() async throws {
        // 予備ホストにパブリックホスト／IP を指定した場合はローカル限定チェックで拒否される
        for publicHost in ["example.com", "8.8.8.8"] {
            let badFallback = NameTagWiFiConfiguration(
                host: "192.168.50.9",
                fallbackHost: publicHost,
                port: 5001,
                authToken: "secret-token"
            )
            #expect(throws: WiFiNameTagTransportError.nonLocalHostRejected(publicHost)) {
                try badFallback.validatedCandidateURLs()
            }
        }

        // 同一ホストが重複指定された場合は 1 候補に重複排除される
        let dedupConfig = NameTagWiFiConfiguration(
            host: "badge.local",
            fallbackHost: "BADGE.local",
            port: 5001,
            authToken: "secret-token"
        )
        let dedupCandidates = try dedupConfig.validatedCandidateURLs()
        #expect(dedupCandidates.count == 1)
        #expect(dedupCandidates[0].host == "badge.local")

        // 401 認証エラー時は到達済みのため予備ホストへフォールバックしない
        let session = StubWiFiHTTPSession()
        let config = NameTagWiFiConfiguration(
            host: "192.168.50.9",
            fallbackHost: "badge.local",
            port: 5001,
            authToken: "wrong-token"
        )
        let transport = WiFiNameTagTransport(configuration: config, session: session)
        session.enqueueJSONResponse(statusCode: 401, object: ["error": "Unauthorized"])

        do {
            _ = try await transport.testConnection()
            Issue.record("Expected unauthorized error")
        } catch let error as WiFiNameTagTransportError {
            #expect(error == .unauthorized)
        }
        #expect(session.recordedRequests.count == 1)
        #expect(session.recordedRequests[0].url?.host == "192.168.50.9")
    }

    @MainActor
    @Test func tetheringFallbackSwitchesToBadgeLocalRemembersHostAndResetsOnDelete() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let t0 = makeDate(2026, 12, 9, 13, 45, calendar: calendar)
        let snap = makeRollingCycleSnapshot(evaluationDate: t0, calendar: calendar)
        let session = StubWiFiHTTPSession()
        let setup = try makeConfiguredAutoSyncStore(snapshots: [snap], session: session, now: t0)
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }

        let store = setup.store
        store.nameTagServerHost = "192.168.50.9"
        store.nameTagFallbackHost = "badge.local"
        store.nameTagServerPort = 5001
        store.nameTagAuthToken = "shared-secret"

        // 1. 外出先テザリングで自宅 IP (192.168.50.9) がタイムアウトし、予備 badge.local で接続成功
        session.enqueueError(URLError(.timedOut))
        session.enqueueJSONResponse(
            statusCode: 200,
            object: ["status": "ok", "displayBackend": "framebuffer:/dev/fb0", "touchAvailable": false]
        )
        let testOK = await store.testNameTagConnection(now: t0)
        #expect(testOK == true)
        #expect(store.lastReachableNameTagHost == "badge.local")
        #expect(store.lastNameTagConnectionTestMessage?.contains("badge.local") == true)
        #expect(session.recordedRequests.count == 2)
        #expect(session.recordedRequests[0].url?.host == "192.168.50.9")
        #expect(session.recordedRequests[1].url?.host == "badge.local")

        // 2. 直後の CASUAL 自動復旧では直近成功ホスト badge.local を先頭試行し、タイムアウト待ちを発生させない
        store.isNameTagAutoSyncEnabled = true
        store.nameTagAutoSyncScope = .casualOnly
        store.nameTagDisplayMode = .casual
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagStatusJSON(hasPayload: false))
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "casual"))

        let recoveryOK = await store.performNameTagAutoRecoveryIfNeeded(now: t0.addingTimeInterval(60.0))
        #expect(recoveryOK == true)
        #expect(session.recordedRequests.count == 4)
        #expect(session.recordedRequests[2].url?.host == "badge.local")
        #expect(session.recordedRequests[3].url?.host == "badge.local")

        // 3. 自宅 Wi-Fi へ戻り badge.local が不達になった場合でも主接続先 192.168.50.9 へ切り替わる
        session.enqueueError(URLError(.cannotConnectToHost))
        session.enqueueJSONResponse(statusCode: 200, object: makeNameTagSendOKJSON(mode: "casual"))
        let manualOK = await store.sendCurrentNameTagPayload(displayMode: .casual, now: t0.addingTimeInterval(120.0))
        #expect(manualOK == true)
        #expect(store.lastReachableNameTagHost == "192.168.50.9")
        #expect(session.recordedRequests.count == 6)
        #expect(session.recordedRequests[4].url?.host == "badge.local")
        #expect(session.recordedRequests[5].url?.host == "192.168.50.9")

        // 4. 全データ削除で予備ホスト・直近到達ホストキャッシュも初期化される
        store.deleteAllAppData()
        #expect(store.nameTagServerHost.isEmpty)
        #expect(store.nameTagFallbackHost.isEmpty)
        #expect(store.lastReachableNameTagHost == nil)
        #expect(store.nameTagFallbackHostValidationError == nil)
    }
}

private final class MockHealthKitStoreClient: HealthKitStoreClientProtocol, @unchecked Sendable {
    let isHealthDataAvailable: Bool
    var didRequestAuthorization = false
    var earliestDates: [HealthKitMetricKind: Date]
    var hrvSamples: [HealthMetricSample]
    var rhrSamples: [HealthMetricSample]
    var sleepSegments: [RawSleepSegment]
    var activeEnergyByDay: [Date: DailyActiveEnergySummary]

    init(
        isHealthDataAvailable: Bool,
        earliestDates: [HealthKitMetricKind: Date] = [:],
        hrvSamples: [HealthMetricSample] = [],
        rhrSamples: [HealthMetricSample] = [],
        sleepSegments: [RawSleepSegment] = [],
        activeEnergyByDay: [Date: DailyActiveEnergySummary] = [:]
    ) {
        self.isHealthDataAvailable = isHealthDataAvailable
        self.earliestDates = earliestDates
        self.hrvSamples = hrvSamples
        self.rhrSamples = rhrSamples
        self.sleepSegments = sleepSegments
        self.activeEnergyByDay = activeEnergyByDay
    }

    func requestReadAuthorization(for readTypes: Set<HKObjectType>) async throws {
        didRequestAuthorization = true
    }

    func earliestAuthorizedSampleDates(for readTypes: Set<HKObjectType>) async -> [HealthKitMetricKind: Date] {
        earliestDates
    }

    func fetchHRVSamples(start: Date, end: Date) async throws -> [HealthMetricSample] {
        hrvSamples
    }

    func fetchRestingHeartRateSamples(start: Date, end: Date) async throws -> [HealthMetricSample] {
        rhrSamples
    }

    func fetchSleepSegments(start: Date, end: Date) async throws -> [RawSleepSegment] {
        sleepSegments
    }

    func fetchDailyActiveEnergy(
        days: [Date],
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [Date: DailyActiveEnergySummary] {
        activeEnergyByDay
    }
}

private struct StubErrorHealthDataProvider: HealthDataProviderProtocol {
    let isHealthDataAvailable: Bool
    let errorToThrow: Error

    func requestReadAuthorization() async throws {
        throw errorToThrow
    }

    func fetchHealthData(referenceDate: Date, calendar: Calendar) async throws -> HealthDataSnapshot {
        throw errorToThrow
    }
}

private final class SequencedStubHealthDataProvider: HealthDataProviderProtocol, @unchecked Sendable {
    let isHealthDataAvailable = true
    private let snapshots: [HealthDataSnapshot]
    private let failAfterIndex: Int?
    private let error: Error?
    private var fetchCount = 0

    init(
        snapshots: [HealthDataSnapshot],
        failAfterIndex: Int? = nil,
        error: Error? = nil
    ) {
        self.snapshots = snapshots
        self.failAfterIndex = failAfterIndex
        self.error = error
    }

    func requestReadAuthorization() async throws {}

    func fetchHealthData(referenceDate: Date, calendar: Calendar) async throws -> HealthDataSnapshot {
        let index = fetchCount
        fetchCount += 1
        if let failAfterIndex, index >= failAfterIndex, let error {
            throw error
        }
        if index < snapshots.count {
            return snapshots[index]
        }
        return snapshots.last ?? HealthDataSnapshot.empty(
            isHealthDataAvailable: true,
            fetchedAt: referenceDate,
            calendar: calendar
        )
    }
}
private final class SlowStubHealthDataProvider: HealthDataProviderProtocol, @unchecked Sendable {
    let isHealthDataAvailable = true
    private let snapshot: HealthDataSnapshot
    private let delayNanoseconds: UInt64
    private(set) var fetchCount = 0

    init(snapshot: HealthDataSnapshot, delayNanoseconds: UInt64) {
        self.snapshot = snapshot
        self.delayNanoseconds = delayNanoseconds
    }

    func requestReadAuthorization() async throws {}

    func fetchHealthData(referenceDate: Date, calendar: Calendar) async throws -> HealthDataSnapshot {
        fetchCount += 1
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        return snapshot
    }
}

private final class GatedBackgroundDeliveryHealthKitClient: HealthKitStoreClientProtocol, @unchecked Sendable {
    let isHealthDataAvailable = true
    private let lock = NSLock()
    private var hasStartedFirstEnable = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilFirstEnableStarts() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if hasStartedFirstEnable {
                lock.unlock()
                continuation.resume()
            } else {
                startWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func releaseAllEnables() {
        lock.lock()
        isReleased = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        lock.unlock()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func requestReadAuthorization(for readTypes: Set<HKObjectType>) async throws {}
    func earliestAuthorizedSampleDates(for readTypes: Set<HKObjectType>) async -> [HealthKitMetricKind: Date] { [:] }
    func fetchHRVSamples(start: Date, end: Date) async throws -> [HealthMetricSample] { [] }
    func fetchRestingHeartRateSamples(start: Date, end: Date) async throws -> [HealthMetricSample] { [] }
    func fetchSleepSegments(start: Date, end: Date) async throws -> [RawSleepSegment] { [] }
    func fetchDailyActiveEnergy(
        days: [Date],
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [Date: DailyActiveEnergySummary] { [:] }

    func startObserverQuery(
        for kind: HealthKitMetricKind,
        onUpdate: @escaping @Sendable (_ error: Error?, _ completion: @escaping @Sendable () -> Void) -> Void
    ) -> UUID? {
        UUID()
    }

    func stopObserverQuery(token: UUID) {}

    func enableBackgroundDelivery(for kind: HealthKitMetricKind, frequency: HealthKitUpdateFrequency) async throws {
        lock.lock()
        hasStartedFirstEnable = true
        let waiters = startWaiters
        startWaiters.removeAll()
        lock.unlock()
        for waiter in waiters {
            waiter.resume()
        }

        await withCheckedContinuation { continuation in
            lock.lock()
            if isReleased {
                lock.unlock()
                continuation.resume()
            } else {
                releaseWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func disableBackgroundDelivery(for kind: HealthKitMetricKind) async throws {}
}

private final class StubWiFiHTTPSession: WiFiNameTagHTTPSessionProtocol, @unchecked Sendable {
    enum Outcome {
        case response(statusCode: Int, data: Data)
        case error(Error)
    }

    private let lock = NSLock()
    private var outcomes: [Outcome] = []
    private var _recordedRequests: [URLRequest] = []

    var recordedRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _recordedRequests
    }

    func enqueueJSONResponse(statusCode: Int, object: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        lock.lock()
        outcomes.append(.response(statusCode: statusCode, data: data))
        lock.unlock()
    }

    func enqueueError(_ error: Error) {
        lock.lock()
        outcomes.append(.error(error))
        lock.unlock()
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.lock()
        _recordedRequests.append(request)
        guard !outcomes.isEmpty else {
            lock.unlock()
            throw URLError(.cannotConnectToHost)
        }
        let next = outcomes.removeFirst()
        lock.unlock()

        switch next {
        case .error(let err):
            throw err
        case .response(let statusCode, let data):
            let url = request.url ?? URL(string: "http://127.0.0.1:5001")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (data, response)
        }
    }
}

private final class CompletionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    func increment() {
        lock.lock()
        _count += 1
        lock.unlock()
    }
}

private final class MockObserverHealthKitStoreClient: HealthKitStoreClientProtocol, @unchecked Sendable {
    let isHealthDataAvailable: Bool
    private let lock = NSLock()

    private var hrvSamples: [HealthMetricSample]
    private var rhrSamples: [HealthMetricSample]
    private var sleepSegments: [RawSleepSegment]
    private var activeEnergyByDay: [Date: DailyActiveEnergySummary]
    private var hourlyActiveEnergyBuckets: [HourlyActiveEnergyBucket]

    var enableBackgroundDeliveryErrorByKind: [HealthKitMetricKind: Error] = [:]

    private var _startedObserverKinds: [HealthKitMetricKind] = []
    private var _stopObserverCallCount = 0
    private var _enableBackgroundDeliveryCalls: [(kind: HealthKitMetricKind, frequency: HealthKitUpdateFrequency)] = []
    private var _disableBackgroundDeliveryKinds: [HealthKitMetricKind] = []
    private var _fetchHRVCallCount = 0
    private var observerCallbacks: [HealthKitMetricKind: @Sendable (_ error: Error?, _ completion: @escaping @Sendable () -> Void) -> Void] = [:]

    init(
        isHealthDataAvailable: Bool,
        hrvSamples: [HealthMetricSample] = [],
        rhrSamples: [HealthMetricSample] = [],
        sleepSegments: [RawSleepSegment] = [],
        activeEnergyByDay: [Date: DailyActiveEnergySummary] = [:],
        hourlyActiveEnergyBuckets: [HourlyActiveEnergyBucket] = []
    ) {
        self.isHealthDataAvailable = isHealthDataAvailable
        self.hrvSamples = hrvSamples
        self.rhrSamples = rhrSamples
        self.sleepSegments = sleepSegments
        self.activeEnergyByDay = activeEnergyByDay
        self.hourlyActiveEnergyBuckets = hourlyActiveEnergyBuckets
    }

    var startObserverCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _startedObserverKinds.count
    }

    var startedObserverKinds: [HealthKitMetricKind] {
        lock.lock()
        defer { lock.unlock() }
        return _startedObserverKinds
    }

    var stopObserverCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _stopObserverCallCount
    }

    var enableBackgroundDeliveryCalls: [(kind: HealthKitMetricKind, frequency: HealthKitUpdateFrequency)] {
        lock.lock()
        defer { lock.unlock() }
        return _enableBackgroundDeliveryCalls
    }

    var disableBackgroundDeliveryKinds: [HealthKitMetricKind] {
        lock.lock()
        defer { lock.unlock() }
        return _disableBackgroundDeliveryKinds
    }

    var fetchHRVCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _fetchHRVCallCount
    }

    func configureSamples(from snapshot: HealthDataSnapshot) {
        lock.lock()
        hrvSamples = snapshot.hrvSamplesByDay.values.flatMap { $0 }
        rhrSamples = snapshot.restingHeartRateSamplesByDay.values.flatMap { $0 }
        sleepSegments = snapshot.allSleepSessions.flatMap { session in
            session.asleepIntervals.map {
                RawSleepSegment(startDate: $0.startDate, endDate: $0.endDate, category: .asleepCore, isAppleWatchSource: true)
            } + session.awakeIntervals.map {
                RawSleepSegment(startDate: $0.startDate, endDate: $0.endDate, category: .awake, isAppleWatchSource: true)
            }
        }
        activeEnergyByDay = snapshot.activeEnergyByDay
        hourlyActiveEnergyBuckets = snapshot.hourlyActiveEnergyBuckets
        lock.unlock()
    }

    func simulateNotification(
        for kind: HealthKitMetricKind,
        error: Error? = nil,
        completion: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        let callback = observerCallbacks[kind]
        lock.unlock()
        if let callback {
            callback(error, completion)
        } else {
            completion()
        }
    }

    func requestReadAuthorization(for readTypes: Set<HKObjectType>) async throws {}

    func earliestAuthorizedSampleDates(for readTypes: Set<HKObjectType>) async -> [HealthKitMetricKind: Date] {
        [:]
    }

    func fetchHRVSamples(start: Date, end: Date) async throws -> [HealthMetricSample] {
        lock.lock()
        _fetchHRVCallCount += 1
        let samples = hrvSamples
        lock.unlock()
        return samples
    }

    func fetchRestingHeartRateSamples(start: Date, end: Date) async throws -> [HealthMetricSample] {
        lock.lock()
        defer { lock.unlock() }
        return rhrSamples
    }

    func fetchSleepSegments(start: Date, end: Date) async throws -> [RawSleepSegment] {
        lock.lock()
        defer { lock.unlock() }
        return sleepSegments
    }

    func fetchDailyActiveEnergy(
        days: [Date],
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [Date: DailyActiveEnergySummary] {
        lock.lock()
        defer { lock.unlock() }
        return activeEnergyByDay
    }

    func fetchHourlyActiveEnergy(
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) async throws -> [HourlyActiveEnergyBucket] {
        lock.withLock {
            hourlyActiveEnergyBuckets
        }
    }

    func startObserverQuery(
        for kind: HealthKitMetricKind,
        onUpdate: @escaping @Sendable (_ error: Error?, _ completion: @escaping @Sendable () -> Void) -> Void
    ) -> UUID? {
        guard isHealthDataAvailable else { return nil }
        let token = UUID()
        lock.lock()
        _startedObserverKinds.append(kind)
        observerCallbacks[kind] = onUpdate
        lock.unlock()
        return token
    }

    func stopObserverQuery(token: UUID) {
        lock.lock()
        _stopObserverCallCount += 1
        lock.unlock()
    }

    func enableBackgroundDelivery(for kind: HealthKitMetricKind, frequency: HealthKitUpdateFrequency) async throws {
        lock.lock()
        _enableBackgroundDeliveryCalls.append((kind: kind, frequency: frequency))
        let errorToThrow = enableBackgroundDeliveryErrorByKind[kind]
        lock.unlock()
        if let errorToThrow {
            throw errorToThrow
        }
    }

    func disableBackgroundDelivery(for kind: HealthKitMetricKind) async throws {
        lock.lock()
        _disableBackgroundDeliveryKinds.append(kind)
        lock.unlock()
    }
}

private final class CountingSequencedStubHealthDataProvider: HealthDataProviderProtocol, @unchecked Sendable {
    let isHealthDataAvailable = true
    private let lock = NSLock()
    private let snapshots: [HealthDataSnapshot]
    private let failAfterIndex: Int?
    private let error: Error?
    private var _fetchCount = 0

    var fetchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _fetchCount
    }

    init(
        snapshots: [HealthDataSnapshot],
        failAfterIndex: Int? = nil,
        error: Error? = nil
    ) {
        self.snapshots = snapshots
        self.failAfterIndex = failAfterIndex
        self.error = error
    }

    func requestReadAuthorization() async throws {}

    func fetchHealthData(referenceDate: Date, calendar: Calendar) async throws -> HealthDataSnapshot {
        lock.lock()
        let index = _fetchCount
        _fetchCount += 1
        lock.unlock()
        if let failAfterIndex, index >= failAfterIndex, let error {
            throw error
        }
        if index < snapshots.count {
            return snapshots[index]
        }
        return snapshots.last ?? HealthDataSnapshot.empty(
            isHealthDataAvailable: true,
            fetchedAt: referenceDate,
            calendar: calendar
        )
    }
}

private final class GatedObserverStubHealthDataProvider: HealthDataProviderProtocol, @unchecked Sendable {
    let isHealthDataAvailable = true
    private let snapshot: HealthDataSnapshot
    private let lock = NSLock()
    private var _fetchCount = 0
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []
    private var availableReleases = 0
    private var startedWaiters: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var fetchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _fetchCount
    }

    init(snapshot: HealthDataSnapshot) {
        self.snapshot = snapshot
    }

    func requestReadAuthorization() async throws {}

    func waitUntilFetchStarted(count targetCount: Int) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if _fetchCount >= targetCount {
                lock.unlock()
                continuation.resume()
            } else {
                startedWaiters.append((targetCount: targetCount, continuation: continuation))
                lock.unlock()
            }
        }
    }

    func releaseNextFetch() {
        lock.lock()
        if !releaseContinuations.isEmpty {
            let continuation = releaseContinuations.removeFirst()
            lock.unlock()
            continuation.resume()
        } else {
            availableReleases += 1
            lock.unlock()
        }
    }

    func fetchHealthData(referenceDate: Date, calendar: Calendar) async throws -> HealthDataSnapshot {
        lock.lock()
        _fetchCount += 1
        let currentCount = _fetchCount
        var readyWaiters: [CheckedContinuation<Void, Never>] = []
        startedWaiters.removeAll { waiter in
            if currentCount >= waiter.targetCount {
                readyWaiters.append(waiter.continuation)
                return true
            }
            return false
        }
        lock.unlock()

        for waiter in readyWaiters {
            waiter.resume()
        }

        await withCheckedContinuation { continuation in
            lock.lock()
            if availableReleases > 0 {
                availableReleases -= 1
                lock.unlock()
                continuation.resume()
            } else {
                releaseContinuations.append(continuation)
                lock.unlock()
            }
        }
        return snapshot
    }
}


// Test-only isolated substitute; production uses KeychainNameTagTokenVault.
private struct TestTokenVault: NameTagTokenVault {
    let defaults: UserDefaults
    private let key = "test.vault.value"
    func read() throws -> String? { defaults.string(forKey: key) }
    func write(_ token: String) throws { if token.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(token, forKey: key) } }
    func delete() throws { defaults.removeObject(forKey: key) }
}

private struct FailingTokenVault: NameTagTokenVault {
    func read() throws -> String? { nil }
    func write(_ token: String) throws { throw TokenVaultError.unavailable }
    func delete() throws { throw TokenVaultError.unavailable }
}
