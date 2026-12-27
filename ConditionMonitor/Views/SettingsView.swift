import SwiftUI

struct SettingsView: View {
    @Bindable var store: MockConditionStore
    @State private var showingOnboardingRerun = false

    var body: some View {
        NavigationStack {
            List {
                Section("デモ") {
                    NavigationLink("架空データのデモ") { DemoOverviewView() }
                        .accessibilityIdentifier("settings_demo_link")
                }
                Section("電子ペーパー名札（メイン）") {
                    NavigationLink {
                        NameTagSettingsView(store: store)
                    } label: {
                        LabeledContent {
                            Text(store.nameTagDisplayMode.label)
                                .font(.headline)
                                .foregroundStyle(.tint)
                        } label: {
                            Label("電子ペーパー名札を開く", systemImage: "rectangle.badge.person.crop")
                                .font(.headline)
                        }
                    }
                    .accessibilityIdentifier("settings_nametag_link")
                }

                Section("プロフィール") {
                    NavigationLink {
                        ProfileSettingsView(store: store)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.profile.trimmedName.isEmpty ? "未登録（氏名を入力）" : store.profile.trimmedName)
                                .font(.body)
                                .foregroundStyle(store.profile.trimmedName.isEmpty ? .secondary : .primary)

                            let optionalFields = store.profile.visibleOptionalFields
                            if !optionalFields.isEmpty {
                                Text(optionalFields.joined(separator: " / "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("settings_profile_link")
                }

                Section("表示設定") {
                    NavigationLink {
                        DisplaySettingsView(store: store)
                    } label: {
                        LabeledContent("表示モード（保持中）", value: store.displayMode.label)
                    }
                    .accessibilityIdentifier("settings_display_link")
                }

                Section("ヘルスケア連携") {
                    NavigationLink {
                        HealthKitSettingsView(store: store)
                    } label: {
                        LabeledContent("連携状況", value: store.healthKitSettingsRowSummary)
                    }
                    .accessibilityIdentifier("settings_healthkit_link")
                }

                Section("推定基準") {
                    NavigationLink {
                        BaselineSettingsView(store: store)
                    } label: {
                        LabeledContent(
                            "睡眠目標（初期値8時間）",
                            value: String(format: "%.1f時間", store.sleepGoalHours)
                        )
                    }
                    .accessibilityIdentifier("settings_baseline_link")
                }

                Section("メッセージ設定（CASUAL）") {
                    NavigationLink {
                        CasualMessageSettingsView(store: store)
                    } label: {
                        LabeledContent(
                            "選択方式",
                            value: store.isManualCasualMessage ? "手動選択" : "自動選択"
                        )
                    }
                    .accessibilityIdentifier("settings_message_link")
                }

                Section("プライバシー・データ管理") {
                    NavigationLink {
                        PrivacySettingsView(store: store)
                    } label: {
                        Text("保存方式・データ削除")
                    }
                    .accessibilityIdentifier("settings_privacy_link")
                }

                Section("初期ガイド") {
                    Button {
                        showingOnboardingRerun = true
                    } label: {
                        LabeledContent("オンボーディングを再確認", value: "既存データ保持")
                    }
                    .accessibilityIdentifier("settings_rerun_onboarding_button")
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("設定")
            .sheet(isPresented: $showingOnboardingRerun) {
                OnboardingFlowView(store: store, isRerun: true) {
                    showingOnboardingRerun = false
                }
            }
        }
    }
}

// MARK: - 1. プロフィール設定

private struct ProfileSettingsView: View {
    @Bindable var store: MockConditionStore

    @State private var draftName = ""
    @State private var draftCompany = ""
    @State private var draftDepartment = ""
    @State private var draftTitle = ""
    @State private var validationMessage: String?
    @State private var savedBannerVisible = false

    private var previewProfile: UserProfile {
        UserProfile(
            name: draftName,
            company: draftCompany,
            department: draftDepartment,
            title: draftTitle
        )
    }

    var body: some View {
        Form {
            Section("基本情報") {
                TextField("氏名（必須）", text: $draftName)
                    .accessibilityIdentifier("profile_name_field")
                TextField("会社名（任意）", text: $draftCompany)
                    .accessibilityIdentifier("profile_company_field")
                TextField("部署名（任意）", text: $draftDepartment)
                    .accessibilityIdentifier("profile_department_field")
                TextField("役職・肩書き（任意）", text: $draftTitle)
                    .accessibilityIdentifier("profile_title_field")

                Text("氏名は必須です。会社名・部署名・役職は任意であり、未入力の項目は画面や名札に表示されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("表示プレビュー（未入力の任意項目は非表示）") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(previewProfile.isValid ? previewProfile.trimmedName : "氏名が未入力です")
                        .font(.headline)
                        .foregroundStyle(previewProfile.isValid ? .primary : .secondary)

                    ForEach(Array(previewProfile.visibleOptionalFields.enumerated()), id: \.offset) { _, field in
                        Text(field)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Button("端末内に保存") {
                    if store.saveProfile(previewProfile) {
                        validationMessage = nil
                        savedBannerVisible = true
                    } else {
                        savedBannerVisible = false
                        validationMessage = "氏名は必須です。空白以外の文字を入力してください。"
                    }
                }
                .accessibilityIdentifier("save_profile_button")

                if let validationMessage {
                    Text(validationMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("profile_validation_error")
                }

                if savedBannerVisible {
                    Text("プロフィールを端末内（SwiftData）に保存しました。")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("profile_saved_banner")
                }
            }
        }
        .navigationTitle("プロフィール")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadDraftFromStore()
        }
        .onChange(of: draftName) { _, _ in
            validationMessage = nil
            savedBannerVisible = false
        }
        .onChange(of: draftCompany) { _, _ in
            savedBannerVisible = false
        }
        .onChange(of: draftDepartment) { _, _ in
            savedBannerVisible = false
        }
        .onChange(of: draftTitle) { _, _ in
            savedBannerVisible = false
        }
    }

    private func loadDraftFromStore() {
        draftName = store.profile.name
        draftCompany = store.profile.company
        draftDepartment = store.profile.department
        draftTitle = store.profile.title
    }
}

// MARK: - 2. 表示設定

private struct DisplaySettingsView: View {
    @Bindable var store: MockConditionStore

    var body: some View {
        Form {
            Section("現在の表示モード（再起動後も維持）") {
                Picker("現在のモード", selection: $store.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("display_settings_current_picker")

                Text("コンディション画面で切り替えたモードは自動的に保存され、次回起動時にも維持されます。モード変更によって推定スコアは変わりません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("初期表示モード（初回・リセット時の規定値）") {
                Picker("初期モード", selection: $store.initialDisplayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("display_settings_initial_picker")

                Button("初期表示モードを現在の表示へ適用") {
                    store.applyInitialDisplayModeAsCurrent()
                }
                .accessibilityIdentifier("apply_initial_mode_button")
            }

            Section("名札連携時の表示モード（Phase 2 設定）") {
                Picker("名札用モード", selection: $store.nameTagDisplayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("display_settings_nametag_picker")
            }
        }
        .navigationTitle("表示設定")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 3. HealthKit設定（Stage 3 実データ取得連携）

private struct HealthKitSettingsView: View {
    @Bindable var store: MockConditionStore

    private var metricSummaries: [HealthKitMetricSummary] {
        if let snapshot = store.healthDataSnapshot {
            return snapshot.metricSummaries
        }
        return HealthKitMetricKind.allCases.map { kind in
            HealthKitMetricSummary(
                kind: kind,
                status: store.isHealthKitAvailableOnDevice ? .notRequested : .unavailableOnDevice,
                availableDaysCount: 0,
                totalWindowDays: 14,
                latestSampleDate: nil,
                earliestAuthorizedDate: nil,
                latestValueDisplayText: nil
            )
        }
    }

    private var hasAnyEarliestLimitation: Bool {
        guard let snapshot = store.healthDataSnapshot else { return false }
        return !snapshot.earliestAuthorizedDates.isEmpty
    }

    var body: some View {
        List {
            Section("利用状況・概要") {
                LabeledContent(
                    "HealthKit の利用可否",
                    value: store.isHealthKitAvailableOnDevice ? "利用可能" : "この端末では利用できません"
                )
                .accessibilityIdentifier("healthkit_availability_row")

                LabeledContent("アクセス種別", value: "読み取り専用（書き込みなし）")

                LabeledContent(
                    "最終取得日時",
                    value: store.lastHealthKitFetchDate?.formatted(date: .numeric, time: .shortened) ?? "未取得"
                )
                .accessibilityIdentifier("healthkit_last_fetch_row")

                LabeledContent("対象期間", value: "直近14日間（睡眠は72時間集計にも対応）")

                if !store.isHealthKitAvailableOnDevice {
                    Text("この端末では HealthKit を利用できないため、実データの取得は行えません。アプリは引き続き他の設定や画面表示を安全に利用できます。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("healthkit_unavailable_banner")
                }
            }

            Section("権限要求とデータ取得") {
                Button {
                    Task {
                        await store.requestHealthKitAuthorizationAndFetch()
                    }
                } label: {
                    HStack {
                        Label("HealthKit の読み取り許可を要求・取得", systemImage: "heart.text.square")
                        Spacer()
                        if store.isLoadingHealthKit {
                            ProgressView()
                        }
                    }
                }
                .disabled(!store.isHealthKitAvailableOnDevice || store.isLoadingHealthKit)
                .accessibilityIdentifier("healthkit_request_auth_button")

                Button {
                    Task {
                        await store.refreshHealthData()
                    }
                } label: {
                    Label("データを再取得（直近14日間）", systemImage: "arrow.clockwise")
                }
                .disabled(!store.isHealthKitAvailableOnDevice || store.isLoadingHealthKit)
                .accessibilityIdentifier("healthkit_refresh_button")

                if let errorMessage = store.healthKitErrorMessage {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("データを取得できませんでした")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("healthkit_error_message")
                } else if let snapshot = store.healthDataSnapshot, !snapshot.metricErrors.isEmpty {
                    Text("一部の指標でデータを取得できませんでした。下記の指標別状況をご確認ください。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("healthkit_partial_error_message")
                }
            }

            Section("指標別の取得状況（直近14日間）") {
                ForEach(metricSummaries) { summary in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(summary.kind.displayTitle)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Text(summary.status.statusText)
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundStyle(statusColor(for: summary.status))
                        }

                        Text(summary.kind.purposeSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack {
                            Text("取得できた日数：\(summary.availableDaysCount) / \(summary.totalWindowDays) 日")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let latestValue = summary.latestValueDisplayText {
                                Text("最新値：\(latestValue)")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                        }

                        if let latestDate = summary.latestSampleDate {
                            Text("最新データ日時：\(latestDate.formatted(date: .numeric, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if let earliestDate = summary.earliestAuthorizedDate {
                            Text("アクセス許可されている最古の日時：\(earliestDate.formatted(date: .numeric, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if case .failed(let message) = summary.status {
                            Text("詳細：\(message)")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("healthkit_metric_row_\(summary.kind.rawValue)")
                }
            }

            if let snapshot = store.healthDataSnapshot {
                Section("直近72時間の睡眠集計（昼寝を含む）") {
                    if let totalHours = snapshot.recent72HoursSleepHours {
                        LabeledContent(
                            "72時間合計の実睡眠時間",
                            value: HealthDataProcessor.formatDurationHours(totalHours)
                        )
                        Text("重複区間を除外し、inBed を含めず、昼寝を含めた実際の睡眠時間を集計しています。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        LabeledContent("72時間合計の実睡眠時間", value: "該当データなし")
                        Text("直近72時間の睡眠サンプルが見つからないか、アクセス許可期間が72時間未満のため集計できません（0時間とは判定しません）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if hasAnyEarliestLimitation {
                Section("取得期間に関する案内") {
                    Text("「ヘルスケア」の共有設定で取得できる期間が限定されている場合、許可開始日時より前のデータは取得されません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("読み取り許可の仕様とプライバシー") {
                Text("・ConditionMonitor は HealthKit データの読み取りのみを行い、データの書き込みや外部サーバー・iCloud への送信は行いません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("・iOS のプライバシー仕様上、アプリ側では「読み取り許可がオフ」の状態と「そもそもデータが記録されていない」状態を完全には区別できません。そのため取得結果に応じて「データを取得できました」「該当するデータが見つかりません」「データを取得できませんでした」と表示します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("・取得した HealthKit 実データをもとに、端末内の推定エンジンで個人基準値・潜在的疲労度・眠気リスクを算出します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("・共有設定を変更・確認したい場合は、iPhone の「ヘルスケア」アプリ内のプライバシー／共有設定から本アプリを選択してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("自動更新の動作（ライフサイクル連動）") {
                LabeledContent(
                    "現在の更新状態",
                    value: store.isAutoRefreshing ? "自動更新中..." : (store.isLoadingHealthKit ? "取得処理中..." : "待機中")
                )
                LabeledContent("更新間隔の目安", value: "前回取得から30分以上経過時")
                LabeledContent(
                    "最終の自動更新試行",
                    value: store.lastAutoRefreshAttemptDate?.formatted(date: .numeric, time: .shortened) ?? "未実施"
                )
                Text("・初回起動後（許可済みの場合）およびバックグラウンドからの復帰時に、前回取得から30分以上経過していれば自動更新します。取得中に重複実行せず、失敗しても過去の評価は上書きしません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("バックグラウンド検知（Observer / Background Delivery）") {
                let obs = store.observationSnapshot
                LabeledContent(
                    "Background Delivery の利用可否",
                    value: obs.isBackgroundDeliveryEntitlementAvailable ? "利用可能（設定可）" : "利用不可"
                )
                .accessibilityIdentifier("healthkit_background_delivery_availability_row")

                LabeledContent(
                    "Background Delivery 登録状態",
                    value: obs.overallBackgroundDeliveryStatusText
                )
                .accessibilityIdentifier("healthkit_background_delivery_status_row")

                LabeledContent(
                    "Observer Query 登録状態",
                    value: "\(obs.observerState.rawValue)（\(obs.registeredObserverCount)/\(HealthKitMetricKind.allCases.count)指標）"
                )
                .accessibilityIdentifier("healthkit_observer_state_row")

                LabeledContent(
                    "Observer 通知回数",
                    value: "\(store.observerNotificationCount) 回"
                )
                .accessibilityIdentifier("healthkit_observer_notification_count_row")

                LabeledContent(
                    "最終 Observer 通知日時",
                    value: store.lastObserverNotificationDate?.formatted(date: .numeric, time: .shortened) ?? "未受信"
                )
                .accessibilityIdentifier("healthkit_last_observer_notification_row")

                LabeledContent(
                    "最終 Observer 起点の更新日時",
                    value: store.lastObserverRefreshDate?.formatted(date: .numeric, time: .shortened) ?? "未実施"
                )
                .accessibilityIdentifier("healthkit_last_observer_refresh_row")

                LabeledContent(
                    "最終 Observer 更新結果",
                    value: observerRefreshOutcomeText
                )
                .accessibilityIdentifier("healthkit_last_observer_outcome_row")

                if let errorDetail = store.lastObserverRefreshErrorMessage {
                    Text("詳細：\(errorDetail)")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

                Text(obs.backgroundDeliveryCapabilityDescription)
                    .font(.caption)
                    .foregroundStyle(obs.isBackgroundDeliveryEntitlementAvailable ? Color.secondary : Color.orange)
                    .accessibilityIdentifier("healthkit_background_delivery_capability_note")

                Text("・HealthKit のデータ変更検知（HKObserverQuery）とバックグラウンド配信は OS の制御に従って動作するため、配信タイミングが遅れたりまとめられたりする場合があります。通知を受け取った際は既存クエリで直近14日間・睡眠72時間を再取得します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("監視対象データタイプ別の登録状態") {
                ForEach(store.observationSnapshot.orderedMetricStates) { state in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(state.kind.displayTitle)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Text(state.isObserverRegistered ? "Observer 登録済み" : "Observer 未登録")
                                .font(.caption)
                                .foregroundStyle(state.isObserverRegistered ? Color.green : Color.secondary)
                        }

                        Text("対象タイプ：\(state.kind.healthKitIdentifierName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Text("Background Delivery：\(state.backgroundDeliveryStatus.statusText)")
                            .font(.caption)
                            .foregroundStyle(backgroundStatusColor(for: state.backgroundDeliveryStatus))

                        if let reason = state.backgroundDeliveryStatus.detailReason {
                            Text("理由：\(reason)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }

                        if let obsError = state.observerErrorMessage {
                            Text("Observer エラー：\(obsError)")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }

                        if let notifiedAt = state.lastNotifiedAt {
                            Text("最終通知：\(notifiedAt.formatted(date: .numeric, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("healthkit_observer_metric_\(state.kind.rawValue)")
                }
            }
        }
        .navigationTitle("ヘルスケア連携")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var observerRefreshOutcomeText: String {
        switch store.lastObserverRefreshSucceeded {
        case .none:
            return "未実施"
        case .some(true):
            return "成功"
        case .some(false):
            return "失敗（前回評価を保持）"
        }
    }

    private func backgroundStatusColor(for status: BackgroundDeliveryStatus) -> Color {
        switch status {
        case .notAttempted, .disabled:
            return .secondary
        case .enabled:
            return .green
        case .unavailable:
            return .orange
        case .failed:
            return .red
        }
    }

    private func statusColor(for status: MetricFetchStatus) -> Color {
        switch status {
        case .notRequested:
            return .secondary
        case .available:
            return .green
        case .noDataFound:
            return .orange
        case .unavailableOnDevice:
            return .orange
        case .failed:
            return .red
        }
    }
}

// MARK: - 4. 推定基準設定

private struct BaselineSettingsView: View {
    @Bindable var store: MockConditionStore
    @State private var showRecalculatedBanner = false

    var body: some View {
        Form {
            Section("睡眠目標（初期値 8.0 時間）") {
                Stepper(value: $store.sleepGoalHours, in: 5.0...11.0, step: 0.5) {
                    LabeledContent("現在の睡眠目標", value: String(format: "%.1f 時間", store.sleepGoalHours))
                }
                .accessibilityIdentifier("sleep_goal_stepper")

                Button("初期値（8.0時間）に戻す") {
                    store.sleepGoalHours = 8.0
                }
                .accessibilityIdentifier("reset_sleep_goal_button")

                Text("本人が設定画面で変更できるアプリ独自の参考目標です。変更すると疲労度・眠気リスクの計算にも反映されます。医学的な個人別睡眠必要量とは区別されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("基準期間と全体評価ステータス") {
                LabeledContent("基準期間", value: "過去14日間（ローリング24h＋睡眠サイクル）")
                LabeledContent(
                    "評価日境界",
                    value: store.currentSleepCycleBoundary?.summaryDescription ?? "算出待機中（既定 05:00）"
                )
                LabeledContent("疲労度 状態", value: store.resolvedDisplayStatus(for: .fatigue).badgeLabel)
                LabeledContent("眠気リスク 状態", value: store.resolvedDisplayStatus(for: .sleepiness).badgeLabel)

                if let evaluatedAt = store.lastEvaluatedAt {
                    LabeledContent(
                        "最終算出日時",
                        value: evaluatedAt.formatted(date: .numeric, time: .shortened)
                    )
                }

                Button {
                    Task {
                        await store.recalculateBaselineAndScores()
                        showRecalculatedBanner = store.evaluationErrorMessage == nil
                    }
                } label: {
                    HStack {
                        Label("基準値を再計算", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if store.isLoadingHealthKit {
                            ProgressView()
                        }
                    }
                }
                .disabled(store.isLoadingHealthKit)
                .accessibilityIdentifier("recalculate_baseline_button")

                if showRecalculatedBanner {
                    Text("最新のデータをもとに個人基準値とスコアを再計算しました。")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("baseline_recalculated_banner")
                } else if let errorMessage = store.evaluationErrorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Text("評価対象日D自身のデータは基準値に含めず、直前14日間の有効データのみで中央値とMADを算出します。有効日数が7日未満の指標は未確立として評価に使用せず、7〜9日は暫定評価、主要指標が10〜14日揃うと通常評価になります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("指標別の個人基準値（有効日数・中央値・MAD）") {
                if store.healthDataSnapshot == nil && store.lastEvaluatedAt != nil {
                    Text("前回の評価サマリーを復元しています。指標別の有効日数・中央値・MADの最新明細を表示するには、コンディション画面の「更新」または上の「基準値を再計算」からデータを再取得してください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ForEach(store.personalBaseline.allMetrics) { metric in
                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text(metric.kind.displayTitle)
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Spacer()
                                Text("\(metric.effectiveDaysCount)/14日（\(metric.status.rawValue)）")
                                    .font(.caption)
                                    .foregroundStyle(metric.isUsable ? Color.secondary : Color.orange)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(metric.kind.displayTitle)
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Text("有効日数：\(metric.effectiveDaysCount)/14日（\(metric.status.rawValue)）")
                                    .font(.caption)
                                    .foregroundStyle(metric.isUsable ? Color.secondary : Color.orange)
                            }
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text("中央値：\(metric.formattedMedianText)")
                                    .font(.caption)
                                Spacer()
                                Text("MAD：\(metric.formattedMADText)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("中央値：\(metric.formattedMedianText)")
                                    .font(.caption)
                                Text("MAD：\(metric.formattedMADText)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("最小スケール下限：\(metric.kind.minimumScaleFloorDescription)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("baseline_metric_row_\(metric.kind.rawValue)")
                }
            }
        }
        .navigationTitle("推定基準")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.sleepGoalHours) { _, _ in
            showRecalculatedBanner = false
        }
    }
}

// MARK: - 5. CASUAL メッセージ設定

private struct CasualMessageSettingsView: View {
    @Bindable var store: MockConditionStore
    @State private var filter: CasualMessageFilter = .all

    private var filteredMessages: [CasualMessageItem] {
        switch filter {
        case .all:
            return store.casualMessages
        case .favorites:
            return store.casualMessages.filter(\.isFavorite)
        }
    }

    var body: some View {
        List {
            Section("現在の選択状態") {
                LabeledContent("選択方式", value: store.isManualCasualMessage ? "手動選択中" : "自動選択中")
                LabeledContent("現在の状態キー", value: store.currentStateKey)
                LabeledContent("表示中メッセージ", value: store.activeCasualMessage.text)

                if let lastSelectedAt = store.lastAutoSelectedAt {
                    LabeledContent(
                        "自動選択の固定時刻",
                        value: lastSelectedAt.formatted(date: .numeric, time: .shortened)
                    )
                }

                if store.isManualCasualMessage {
                    Button("自動選択へ戻す") {
                        store.resetToAutoMessage()
                    }
                    .accessibilityIdentifier("reset_auto_message_button")
                }

                Text("同じコンディション状態の間は自動メッセージを頻繁に変更せず、状態が変わるまで安定保持します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("メッセージ候補一覧（タップで手動選択 / ★でお気に入り）") {
                Picker("表示絞り込み", selection: $filter) {
                    ForEach(CasualMessageFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("casual_message_filter_picker")

                if filteredMessages.isEmpty {
                    Text("お気に入り登録されたメッセージはありません。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredMessages) { item in
                        HStack {
                            Button {
                                store.selectManualMessage(item.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.text)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Text("対象状態：\(item.stateDescription)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(store.activeCasualMessage.id == item.id ? [.isSelected] : [])
                            .accessibilityIdentifier("casual_candidate_\(item.id)")

                            if store.activeCasualMessage.id == item.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }

                            Button {
                                store.toggleFavorite(messageId: item.id)
                            } label: {
                                Image(systemName: item.isFavorite ? "star.fill" : "star")
                                    .foregroundStyle(item.isFavorite ? .yellow : .secondary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.isFavorite ? "お気に入り解除" : "お気に入り登録")
                            .accessibilityIdentifier("casual_favorite_\(item.id)")
                        }
                    }
                }
            }
        }
        .navigationTitle("メッセージ設定")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 6. 名札設定・Wi-Fi 送信（Raspberry Pi 試作機対応）

private struct NameTagSettingsView: View {
    @Bindable var store: MockConditionStore
    @State private var showingPreSendReview = false
    @State private var portDraftText = ""

    private var payload: NameTagPayload {
        NameTagDemo.payload(mode: store.nameTagDisplayMode)
    }

    private var comparisonMode: DisplayMode {
        store.nameTagDisplayMode == .business ? .casual : .business
    }

    private var comparisonPayload: NameTagPayload {
        NameTagDemo.payload(mode: comparisonMode)
    }

    private var hasEvaluatedData: Bool {
        true
    }

    var body: some View {
        List {
            Section("送信対象プレビュー（\(store.nameTagDisplayMode.label)・480 × 320 横型イメージ）") {
                NameTagPreviewCard(
                    payload: payload,
                    hasEvaluatedData: hasEvaluatedData,
                    isPrimaryPreview: true
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
            }

            Section("名札の表示モード・送信") {
                Picker("名札モード", selection: $store.nameTagDisplayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("nametag_mode_picker")

                Button {
                    showingPreSendReview = true
                } label: {
                    Label("送信予定の内容を確認する", systemImage: "paperplane.circle.fill")
                        .font(.headline)
                        .padding(.vertical, 2)
                }
                .accessibilityIdentifier("nametag_review_send_button")

                Text("電子名札には架空のデモデータのみ送信します。実プロフィールやHealthKitの値は送信されません。HTTPではトークンも暗号化されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("別モードの表示プレビュー（\(comparisonMode.label)）") {
                NameTagPreviewCard(
                    payload: comparisonPayload,
                    hasEvaluatedData: hasEvaluatedData,
                    isPrimaryPreview: false
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
            }

            Section("名札への送信状態") {
                LabeledContent("接続状態", value: store.nameTagTransport.deviceStatusDescription)
                    .accessibilityIdentifier("nametag_connection_status")
                LabeledContent("通信方式", value: "ローカル Wi-Fi（HTTP / LAN限定）")
                LabeledContent(
                    "最終送信日時",
                    value: store.lastNameTagSendDate?.formatted(date: .numeric, time: .shortened) ?? "未送信"
                )
                .accessibilityIdentifier("nametag_last_send_date")

                if let sendResult = store.lastNameTagSendResultMessage {
                    LabeledContent {
                        Text(sendResult)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(store.lastNameTagSendSucceeded == true ? Color.primary : Color.red)
                    } label: {
                        Text("最終送信結果")
                    }
                    .accessibilityIdentifier("nametag_last_send_result")
                } else {
                    LabeledContent("最終送信結果", value: "—")
                        .accessibilityIdentifier("nametag_last_send_result")
                }

                Text("手動送信は送信前確認シートから実行できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("主接続先") {
                    TextField("例: 192.168.50.9 / badge.local", text: $store.nameTagServerHost)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("nametag_wifi_host_field")
                }

                LabeledContent("予備（テザリング）") {
                    HStack(spacing: 6) {
                        TextField("例: badge.local", text: $store.nameTagFallbackHost)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("nametag_wifi_fallback_host_field")

                        if store.nameTagFallbackHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(".local") {
                                store.nameTagFallbackHost = "badge.local"
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .accessibilityLabel("テザリング用に badge.local を入力")
                            .accessibilityIdentifier("nametag_wifi_fill_tethering_button")
                        }
                    }
                }

                if let fallbackError = store.nameTagFallbackHostValidationError {
                    Text(fallbackError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("nametag_wifi_fallback_host_error")
                }

                LabeledContent("ポート番号") {
                    TextField("5001", text: $portDraftText)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("nametag_wifi_port_field")
                        .onChange(of: portDraftText) { _, newValue in
                            let sanitized = store.updateNameTagPortInput(newValue)
                            if sanitized != newValue {
                                portDraftText = sanitized
                            }
                        }
                }

                if let portError = store.nameTagPortValidationError {
                    Text(portError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("nametag_wifi_port_error")
                }

                LabeledContent("認証トークン") {
                    SecureField("共有トークンを入力", text: $store.nameTagAuthToken)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("nametag_wifi_token_field")
                }

                if let storageError = store.nameTagTokenStorageError {
                    Text(storageError).font(.caption).foregroundStyle(.red)
                }

                Button {
                    Task {
                        await store.testNameTagConnection()
                    }
                } label: {
                    HStack {
                        Label("接続テスト", systemImage: "wifi.circle")
                        Spacer()
                        if store.isTestingNameTagConnection {
                            ProgressView()
                        }
                    }
                }
                .disabled(store.isTestingNameTagConnection || store.isSendingNameTag || store.isAutoSyncingNameTag)
                .accessibilityIdentifier("nametag_wifi_test_button")

                if let testMessage = store.lastNameTagConnectionTestMessage {
                    Text(testMessage)
                        .font(.caption)
                        .foregroundStyle(store.lastNameTagConnectionTestSucceeded == true ? .green : .red)
                        .accessibilityIdentifier("nametag_wifi_test_result")
                }
            } header: {
                Text("Raspberry Pi 接続設定（ローカル Wi-Fi / テザリング）")
            } footer: {
                Text("主接続先に繋がらない場合は予備（テザリング）接続先へ自動フォールバックします。iPhone のインターネット共有使用時は「互換性を優先」をオンにしてください。")
            }

            Section("自動更新（ローカル Wi-Fi）") {
                Toggle("評価更新・再起動時に自動更新", isOn: $store.isNameTagAutoSyncEnabled)
                    .accessibilityIdentifier("nametag_autosync_toggle")

                if store.isNameTagAutoSyncEnabled {
                    Picker("自動更新の対象モード", selection: $store.nameTagAutoSyncScope) {
                        ForEach(NameTagAutoSyncScope.allCases) { scope in
                            Text(scope.label).tag(scope)
                        }
                    }
                    .accessibilityIdentifier("nametag_autosync_scope_picker")

                    Text(store.nameTagAutoSyncScope.descriptionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LabeledContent(
                    "最終自動同期",
                    value: store.lastNameTagAutoSyncResultMessage
                        ?? (store.isNameTagAutoSyncEnabled ? "待機中（次回復帰・評価更新時に確認）" : "未実行（自動更新 OFF）")
                )
                .accessibilityIdentifier("nametag_autosync_status")

                Text("自動更新は初期OFFです。有効時は架空のデモデータのみ送信します。HTTPは暗号化されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("周囲への表示に関する注意") {
                Text("名札ディスプレイは周囲から見えます。名札に表示される名前・所属・数値はすべて架空のデモです。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("電子ペーパー名札")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if store.nameTagPortValidationError != nil {
                _ = store.updateNameTagPortInput(String(store.nameTagServerPort))
            }
            portDraftText = String(store.nameTagServerPort)
        }
        .onChange(of: store.nameTagServerPort) { _, newValue in
            if store.nameTagPortValidationError == nil, portDraftText != String(newValue) {
                portDraftText = String(newValue)
            }
        }
        .sheet(isPresented: $showingPreSendReview) {
            NameTagPreSendConfirmationSheet(
                store: store,
                payload: payload,
                hasEvaluatedData: hasEvaluatedData
            )
        }
    }
}

private struct NameTagPreviewCard: View {
    let payload: NameTagPayload
    let hasEvaluatedData: Bool
    let isPrimaryPreview: Bool

    private var stalenessBadge: String? {
        payload.stalenessBadgeText(
            relativeTo: .now,
            hasEvaluatedData: hasEvaluatedData
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isPrimaryPreview ? 14 : 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: isPrimaryPreview ? 5 : 3) {
                    Text(payload.name.isEmpty ? "氏名未登録" : payload.name)
                        .font(isPrimaryPreview ? .system(size: 28, weight: .bold) : .title3.weight(.bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier(isPrimaryPreview ? "nametag_preview_name" : "nametag_comparison_preview_name")

                    ForEach(Array(payload.optionalAffiliationLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(isPrimaryPreview ? .callout.weight(.medium) : .subheadline)
                            .foregroundStyle(.primary.opacity(isPrimaryPreview ? 0.85 : 0.72))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Text(payload.displayMode.label)
                    .font(.caption.weight(.semibold))
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.secondary.opacity(0.65), lineWidth: 1)
                    )
            }

            Divider()

            if payload.displayMode == .business {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: isPrimaryPreview ? 14 : 12) {
                        businessFatigueBlock
                            .frame(maxWidth: .infinity, alignment: .leading)
                        businessSleepinessBlock
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        businessFatigueBlock
                        businessSleepinessBlock
                    }
                }
                .accessibilityIdentifier(isPrimaryPreview ? "nametag_preview_business" : "nametag_comparison_preview_business")
            } else {
                Text(payload.casualMessageText)
                    .font(isPrimaryPreview ? .title2.weight(.bold) : .headline.weight(.semibold))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(isPrimaryPreview ? 12 : 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(.systemBackground).opacity(0.65))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.teal.opacity(0.45), lineWidth: 1.5)
                    )
                    .accessibilityIdentifier(isPrimaryPreview ? "nametag_preview_casual" : "nametag_comparison_preview_casual")
            }

            if let stalenessBadge {
                HStack(spacing: 4) {
                    Image(systemName: "clock.badge.exclamationmark")
                    Text(stalenessBadge)
                }
                .font(.caption2)
                .fontWeight(.medium)
                .foregroundStyle(.orange)
                .accessibilityIdentifier(isPrimaryPreview ? "nametag_preview_staleness" : "nametag_comparison_preview_staleness")
            }

            HStack {
                Spacer()
                Text("更新: \(payload.updatedAt.formatted(date: .numeric, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(isPrimaryPreview ? "nametag_preview_updated_at" : "nametag_comparison_preview_updated_at")
            }
        }
        .padding(isPrimaryPreview ? 16 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(isPrimaryPreview ? 0.28 : 0.16), lineWidth: isPrimaryPreview ? 1.5 : 1)
        )
    }

    private var businessFatigueBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("潜在的疲労度")
                .font(isPrimaryPreview ? .caption.weight(.semibold) : .caption2)
                .foregroundStyle(.secondary)
            Text(payload.businessFatigueDisplayText)
                .font(isPrimaryPreview ? .title2.weight(.bold) : .headline.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(isPrimaryPreview ? 10 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemBackground).opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }

    private var businessSleepinessBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("眠気リスク")
                .font(isPrimaryPreview ? .caption.weight(.semibold) : .caption2)
                .foregroundStyle(.secondary)
            Text(payload.businessSleepinessDisplayText)
                .font(isPrimaryPreview ? .title2.weight(.bold) : .headline.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(isPrimaryPreview ? 10 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemBackground).opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }
}

private struct NameTagPreSendConfirmationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var store: MockConditionStore
    let payload: NameTagPayload
    let hasEvaluatedData: Bool

    @State private var sheetSendAttempted = false

    private var stalenessBadge: String? {
        payload.stalenessBadgeText(relativeTo: .now, hasEvaluatedData: hasEvaluatedData)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("デモデータの送信内容を確認") {
                    LabeledContent("表示モード", value: payload.displayMode.label)
                    LabeledContent("氏名", value: payload.name.isEmpty ? "氏名未登録" : payload.name)
                    LabeledContent(
                        "所属・役職",
                        value: payload.optionalAffiliationLines.isEmpty ? "表示なし（未登録）" : payload.optionalAffiliationLines.joined(separator: " / ")
                    )

                    if payload.displayMode == .business {
                        LabeledContent("潜在的疲労度", value: payload.businessFatigueDisplayText)
                        LabeledContent("眠気リスク", value: payload.businessSleepinessDisplayText)
                    } else {
                        LabeledContent("CASUAL メッセージ", value: payload.casualMessageText)
                        LabeledContent("健康数値の送信", value: "送信しない（CASUAL 仕様）")
                    }

                    LabeledContent("更新日時", value: payload.updatedAt.formatted(date: .numeric, time: .shortened))
                    if let stalenessBadge {
                        LabeledContent("鮮度状態", value: stalenessBadge)
                    } else {
                        LabeledContent("鮮度状態", value: "最新（1時間以内）")
                    }
                }

                Section("送信先 Raspberry Pi（ローカル Wi-Fi）") {
                    LabeledContent("接続状況", value: store.nameTagTransport.deviceStatusDescription)
                    if let portError = store.nameTagPortValidationError {
                        Text(portError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if !store.nameTagWiFiConfiguration.isConfigured {
                        Text("IP アドレスが未設定です。名札設定画面で Raspberry Pi のローカル IP と認証トークンを設定してください。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("HTTPは暗号化されず、トークンも盗聴され得ます。隔離した試験ネットワークでのみ使用してください。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button {
                        sheetSendAttempted = true
                        Task {
                            await store.sendCurrentNameTagPayload(displayMode: payload.displayMode)
                        }
                    } label: {
                        HStack {
                            Label("この内容で Raspberry Pi へ送信する", systemImage: "paperplane.fill")
                            Spacer()
                            if store.isSendingNameTag {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(store.isSendingNameTag || store.isTestingNameTagConnection)
                    .accessibilityIdentifier("nametag_presend_send_button")

                    if sheetSendAttempted, let resultMessage = store.lastNameTagSendResultMessage {
                        Text(resultMessage)
                            .font(.caption)
                            .foregroundStyle(store.lastNameTagSendSucceeded == true ? .green : .red)
                            .accessibilityIdentifier("nametag_presend_result_banner")
                    }
                }
            }
            .navigationTitle("名札送信内容の確認")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                    .accessibilityIdentifier("nametag_presend_close_button")
                }
            }
        }
    }
}

// MARK: - 7. プライバシー・データ管理

private struct PrivacySettingsView: View {
    @Bindable var store: MockConditionStore
    @State private var showingDeleteConfirmation = false
    @State private var deleteCompletedBanner = false

    var body: some View {
        List {
            Section("データ保存・送信方針") {
                Text("・健康データ等は端末内に保存します。名札へは架空のデモデータのみ送信します。HTTPでは認証トークンを含め暗号化されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("・会社・管理者・第三者への自動送信や一括監視機能は実装していません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("・コンディション共有は本人が明示的に操作した場合のみ行い、送信前に内容を確認できます。CASUAL 共有時は健康数値を既定で含めません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("端末内の保存状況") {
                LabeledContent(
                    "プロフィール",
                    value: store.profile.trimmedName.isEmpty ? "未登録" : store.profile.trimmedName
                )
                LabeledContent("お気に入りメッセージ", value: "\(store.favoriteCasualMessagesCount)件")
                LabeledContent("推定履歴レコード", value: "\(store.estimateHistory.count)件")
                LabeledContent("本人補正履歴", value: "\(store.correctionHistory.count)件")
                LabeledContent("睡眠目標設定", value: String(format: "%.1f時間", store.sleepGoalHours))
            }

            Section("アプリ内データの削除") {
                Button(role: .destructive) {
                    showingDeleteConfirmation = true
                } label: {
                    Text("アプリ内データを削除")
                }
                .accessibilityIdentifier("delete_app_data_button")

                if deleteCompletedBanner {
                    Text("アプリ内データを削除しました（HealthKit 内の元データは保持されています）。")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("data_deleted_banner")
                }

                Text("プロフィール・お気に入り・推定履歴・本人補正履歴・表示設定を端末内から削除し初期化します。Apple「ヘルスケア（HealthKit）」内の元データは削除されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("プライバシー・データ管理")
        .navigationBarTitleDisplayMode(.inline)
        .alert("アプリ内データを削除しますか？", isPresented: $showingDeleteConfirmation) {
            Button("キャンセル", role: .cancel) {}
            Button("削除する", role: .destructive) {
                store.deleteAllAppData()
                deleteCompletedBanner = true
            }
        } message: {
            Text("端末内のプロフィール・お気に入り・推定履歴・本人補正履歴・設定が削除され初期状態に戻ります。Apple ヘルスケア（HealthKit）内の元データは削除されません。")
        }
    }
}

private extension HealthKitMetricKind {
    var healthKitIdentifierName: String {
        switch self {
        case .hrv:
            return "heartRateVariabilitySDNN"
        case .restingHeartRate:
            return "restingHeartRate"
        case .sleep:
            return "sleepAnalysis"
        case .activeEnergy:
            return "activeEnergyBurned"
        }
    }
}

#Preview {
    SettingsView(store: MockConditionStore())
}
