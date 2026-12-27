import SwiftUI

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome = 0
    case purposeAndCaution = 1
    case profile = 2
    case healthKitExplanation = 3
    case healthKitAuthorization = 4
    case fetchAndBaselineStatus = 5
    case modeSelection = 6
    case completion = 7

    var id: Int { rawValue }

    var stepNumber: Int { rawValue + 1 }

    var title: String {
        switch self {
        case .welcome:
            return "ConditionMonitor へようこそ"
        case .purposeAndCaution:
            return "目的とご利用上の注意"
        case .profile:
            return "プロフィールの登録"
        case .healthKitExplanation:
            return "HealthKit 連携のご案内"
        case .healthKitAuthorization:
            return "読み取り許可のリクエスト"
        case .fetchAndBaselineStatus:
            return "過去データ取得と基準値状況"
        case .modeSelection:
            return "表示モードの選択"
        case .completion:
            return "準備が完了しました"
        }
    }
}

struct OnboardingFlowView: View {
    @Bindable var store: MockConditionStore
    let isRerun: Bool
    let onComplete: () -> Void

    @State private var currentStep: OnboardingStep = .welcome
    @State private var draftName: String = ""
    @State private var draftCompany: String = ""
    @State private var draftDepartment: String = ""
    @State private var draftTitle: String = ""
    @State private var profileValidationError: String?
    @State private var selectedMode: DisplayMode = .business
    @State private var didAttemptFetchInOnboarding: Bool = false

    private var draftProfile: UserProfile {
        UserProfile(
            name: draftName,
            company: draftCompany,
            department: draftDepartment,
            title: draftTitle
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stepProgressHeader

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        stepContent
                    }
                    .padding()
                }

                Divider()

                navigationFooter
            }
            .navigationTitle(isRerun ? "初期ガイド（再確認）" : "初期セットアップ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isRerun {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("閉じる") {
                            onComplete()
                        }
                        .accessibilityIdentifier("onboarding_close_rerun_button")
                    }
                }
            }
            .onAppear {
                loadInitialDraft()
            }
        }
    }

    private func loadInitialDraft() {
        draftName = store.profile.name
        draftCompany = store.profile.company
        draftDepartment = store.profile.department
        draftTitle = store.profile.title
        selectedMode = store.displayMode
    }

    // MARK: - Header & Footer

    private var stepProgressHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ステップ \(currentStep.stepNumber) / \(OnboardingStep.allCases.count)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("onboarding_step_indicator")
                Spacer()
                if isRerun {
                    Text("既存データは保持されます")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(
                value: Double(currentStep.stepNumber),
                total: Double(OnboardingStep.allCases.count)
            )
            .tint(.accentColor)

            Text(currentStep.title)
                .font(.title2)
                .fontWeight(.bold)
                .padding(.top, 4)
                .accessibilityIdentifier("onboarding_step_title")
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemBackground))
    }

    @ViewBuilder
    private var navigationFooter: some View {
        HStack(spacing: 12) {
            if currentStep != .welcome {
                Button("戻る") {
                    goBack()
                }
                .buttonStyle(.bordered)
                .disabled(store.isLoadingHealthKit)
                .accessibilityIdentifier("onboarding_back_button")
            }

            Spacer()

            switch currentStep {
            case .welcome, .purposeAndCaution, .healthKitExplanation:
                Button("次へ") {
                    goForward()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("onboarding_next_button")

            case .profile:
                Button("保存して次へ") {
                    saveProfileAndAdvance()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("onboarding_next_button")

            case .healthKitAuthorization:
                Button("今は取得せず次へ") {
                    currentStep = .fetchAndBaselineStatus
                }
                .buttonStyle(.bordered)
                .disabled(store.isLoadingHealthKit)
                .accessibilityIdentifier("onboarding_skip_healthkit_button")

            case .fetchAndBaselineStatus:
                Button("次へ") {
                    currentStep = .modeSelection
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isLoadingHealthKit)
                .accessibilityIdentifier("onboarding_next_button")

            case .modeSelection:
                Button("次へ") {
                    applySelectedMode()
                    currentStep = .completion
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("onboarding_next_button")

            case .completion:
                Button("コンディション画面へ") {
                    finishOnboarding()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("onboarding_finish_button")
            }
        }
        .padding()
        .background(Color(.systemBackground))
    }

    // MARK: - Step Views

    @ViewBuilder
    private var stepContent: some View {
        switch currentStep {
        case .welcome:
            welcomeStep
        case .purposeAndCaution:
            purposeAndCautionStep
        case .profile:
            profileStep
        case .healthKitExplanation:
            healthKitExplanationStep
        case .healthKitAuthorization:
            healthKitAuthorizationStep
        case .fetchAndBaselineStatus:
            fetchAndBaselineStatusStep
        case .modeSelection:
            modeSelectionStep
        case .completion:
            completionStep
        }
    }

    // 1. ウェルカム画面
    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            infoCard(
                icon: "heart.text.square.fill",
                iconColor: .accentColor,
                title: "あなた自身の基準でコンディションを見える化",
                body: "ConditionMonitor は Apple Watch 等からヘルスケア（HealthKit）に保存された記録を読み取り、あなた自身の直近14日間の通常状態と比較して「潜在的疲労度」と「眠気リスク」を推定します。"
            )

            infoCard(
                icon: "rectangle.grid.2x2.fill",
                iconColor: .blue,
                title: "2つの表示モード",
                body: "職場の安全管理補助に向く数値表示「BUSINESS」と、会話のきっかけに使えるユーモア表現「CASUAL」を切り替えて使えます。どちらのモードでも同じ推定結果を参照します。"
            )

            infoCard(
                icon: "lock.shield.fill",
                iconColor: .green,
                title: "端末内のみで完結",
                body: "健康データやプロフィールは端末内に保存されます。名札には架空のデモデータだけを送信します。HTTP通信は暗号化されず、認証トークンも盗聴され得ます。"
            )
        }
    }

    // 2. アプリの目的と利用上の注意
    private var purposeAndCautionStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            infoCard(
                icon: "exclamationmark.triangle.fill",
                iconColor: .orange,
                title: "医療診断ではありません",
                body: "表示されるスコアや状態レベルは、個人の過去データに基づくアプリ独自の初期仮説による推定値です。医療上の診断、疾病予測、治療や服薬の指示を行うものではありません。"
            )

            infoCard(
                icon: "car.fill",
                iconColor: .red,
                title: "作業可否・運転可否を判定しません",
                body: "スコアだけで運転・重機操作・高所作業などの可否を自動判定するものではありません。スコアが低くても疲労や眠気の自覚がある場合は、ご自身の感覚、現場の安全手順、法令・社内規程を最優先してください。"
            )

            infoCard(
                icon: "questionmark.circle.fill",
                iconColor: .secondary,
                title: "データ不足時は「—」を表示します",
                body: "Apple Watch の未装着や睡眠未記録などによりデータが不足している場合、0点や架空の数値で補完せず、評価材料不足としてスコアを非表示（—）にします。"
            )
        }
    }

    // 3. プロフィール登録
    private var profileStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("表示や電子ペーパー名札プレビュー・任意の共有時に利用するプロフィールを登録します。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("氏名（必須）")
                        .font(.caption)
                        .fontWeight(.semibold)
                    TextField("例：山田 太郎", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("onboarding_profile_name_field")
                        .onChange(of: draftName) { _, _ in
                            profileValidationError = nil
                        }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("会社名（任意）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("未入力でも登録できます", text: $draftCompany)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("onboarding_profile_company_field")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("部署名（任意）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("例：安全管理部", text: $draftDepartment)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("onboarding_profile_department_field")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("役職・肩書き（任意）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("例：主任", text: $draftTitle)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("onboarding_profile_title_field")
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))

            if let profileValidationError {
                Text(profileValidationError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("onboarding_profile_error")
            }

            Text("※ 未入力の任意項目は画面や名札に表示されません。CASUAL 共有時も本人が明示的に選択しない限り含めません。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // 4. HealthKit連携の説明
    private var healthKitExplanationStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("ConditionMonitor は「ヘルスケア（HealthKit）」から以下の4種類のデータを読み取り専用で利用します。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ForEach(HealthKitMetricKind.allCases) { kind in
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.displayTitle)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    Text(kind.purposeSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            }

            Text("※ ヘルスケアへのデータ書き込みは行いません。あとから設定画面の「ヘルスケア連携」や iPhone の「ヘルスケア」アプリでいつでも確認できます。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // 5. HealthKit読み取り許可の要求
    private var healthKitAuthorizationStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            infoCard(
                icon: "hand.tap.fill",
                iconColor: .accentColor,
                title: "下のボタンから読み取り許可をリクエスト",
                body: "iOS の「ヘルスケア」アクセス許可画面が開きます。過去14日分のデータ取得を試み、個人基準値の作成状況を確認します。"
            )

            if !store.isHealthKitAvailableOnDevice {
                Text("※ この端末（またはシミュレータ構成）では HealthKit を利用できません。「取得をリクエスト」を押してもエラーとなり「データを取得できない」状態として扱われます。そのままスキップしてアプリを利用開始できます。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(12)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }

            Button {
                didAttemptFetchInOnboarding = true
                currentStep = .fetchAndBaselineStatus
                Task {
                    await store.refreshConditionData(trigger: .onboarding)
                }
            } label: {
                HStack {
                    Label("HealthKit の読み取り許可をリクエストして取得", systemImage: "heart.text.square")
                        .fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding()
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isLoadingHealthKit)
            .accessibilityIdentifier("onboarding_request_healthkit_button")

            Text("※ iOS の仕様上、アプリ側では「許可がオフ」か「該当データが未記録」かを区別できないため、取得できない場合は「データを取得できませんでした」または「該当するデータが見つかりません」と案内します。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // 6. 過去データ取得と基準値作成状況の表示
    private var fetchAndBaselineStatusStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.isLoadingHealthKit {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("過去14日分の HealthKit データを取得中...")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text("取得したデータから指標別の有効日数と個人基準値を確認しています。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("onboarding_fetch_progress")
            } else if let errorMessage = store.healthKitErrorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text("データを取得できませんでした")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("※ 取得に失敗した場合やデータがない場合でも、そのままオンボーディングを完了してアプリを利用開始できます。後からコンディション画面や設定画面で再取得できます。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("onboarding_fetch_notice")
            } else if let snapshot = store.healthDataSnapshot {
                VStack(alignment: .leading, spacing: 10) {
                    Text("過去14日分の取得結果")
                        .font(.subheadline)
                        .fontWeight(.semibold)

                    ForEach(snapshot.metricSummaries) { summary in
                        HStack {
                            Text(summary.kind.displayTitle)
                                .font(.caption)
                                .fontWeight(.medium)
                            Spacer()
                            Text("\(summary.availableDaysCount) / \(summary.totalWindowDays)日・\(summary.status.statusText)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    HStack {
                        Text("疲労度の判定状態")
                            .font(.caption)
                        Spacer()
                        Text(store.fatigueSnapshot.overallStatus.displayLabel)
                            .font(.caption)
                            .fontWeight(.semibold)
                    }
                    HStack {
                        Text("眠気リスクの判定状態")
                            .font(.caption)
                        Spacer()
                        Text(store.sleepinessSnapshot.overallStatus.displayLabel)
                            .font(.caption)
                            .fontWeight(.semibold)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("onboarding_fetch_summary")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(didAttemptFetchInOnboarding ? "取得待機中" : "過去データの取得をスキップしました")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    Text("後からコンディション画面の「更新」ボタンや「設定 > ヘルスケア連携」からいつでも過去14日分のデータを取得できます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            }

            if !store.isLoadingHealthKit && store.isHealthKitAvailableOnDevice {
                Button {
                    didAttemptFetchInOnboarding = true
                    Task {
                        await store.refreshConditionData(trigger: .onboarding)
                    }
                } label: {
                    Label("過去14日分のデータを再取得", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("onboarding_retry_fetch_button")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("評価段階（個人基準値の作成状況）の違い")
                    .font(.subheadline)
                    .fontWeight(.semibold)

                baselineLegendRow(
                    badge: "基準値作成中",
                    color: .blue,
                    detail: "主要指標の有効日数が7日未満で十分な材料がない段階です。根拠のない数値を防ぐためスコアは非表示（—）となります。"
                )
                baselineLegendRow(
                    badge: "暫定評価",
                    color: .orange,
                    detail: "充足度70%以上かつ主要指標7〜9日分のデータがある段階です。暫定的な参考スコアを表示します。"
                )
                baselineLegendRow(
                    badge: "通常評価",
                    color: .green,
                    detail: "評価に用いる主要指標がすべて10〜14日分揃った状態です。通常の個人基準比較によるスコアを表示します。"
                )
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    // 7. BUSINESS / CASUAL モード選択
    private var modeSelectionStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("コンディション画面で最初に表示するモードを選択してください。後から画面上部や設定画面でいつでも切り替えられます。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            modeOptionCard(
                mode: .business,
                title: "BUSINESS モード",
                subtitle: "数値と状態レベル・データ充足度を確認する安全管理補助向け表示"
            )
            .accessibilityIdentifier("onboarding_mode_business_button")

            modeOptionCard(
                mode: .casual,
                title: "CASUAL モード",
                subtitle: "健康数値を前面に出さず、ユーモアのある一言表現で状態を伝える表示"
            )
            .accessibilityIdentifier("onboarding_mode_casual_button")

            Text("※ どちらのモードを選んでも内部の推定結果（潜在的疲労度・眠気リスク）は共通のまま維持されます。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // 8. 完了・コンディション画面へ遷移
    private var completionStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            infoCard(
                icon: "checkmark.seal.fill",
                iconColor: .green,
                title: isRerun ? "初期ガイドの確認が完了しました" : "初期設定が完了しました",
                body: "「コンディション画面へ」をタップして利用を開始します。以降は起動時やバックグラウンド復帰時（前回取得から30分以上経過かつ許可済みの場合）に自動更新も機能します。"
            )

            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("登録氏名", value: store.profile.trimmedName.isEmpty ? "未登録" : store.profile.trimmedName)
                if !store.profile.visibleOptionalFields.isEmpty {
                    LabeledContent("所属・役職", value: store.profile.visibleOptionalFields.joined(separator: " / "))
                }
                LabeledContent("初期表示モード", value: selectedMode.label)
                LabeledContent("HealthKit 連携", value: store.healthKitSettingsRowSummary)
            }
            .font(.subheadline)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    // MARK: - Helper Components & Actions

    private func infoCard(icon: String, iconColor: Color, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func baselineLegendRow(badge: String, color: Color, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(badge)
                .font(.caption)
                .fontWeight(.semibold)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(color.opacity(0.15), in: Capsule())
                .foregroundStyle(color)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func modeOptionCard(mode: DisplayMode, title: String, subtitle: String) -> some View {
        let isSelected = selectedMode == mode
        return Button {
            selectedMode = mode
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.12) : Color(.secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func goBack() {
        if let previous = OnboardingStep(rawValue: currentStep.rawValue - 1) {
            currentStep = previous
        }
    }

    private func goForward() {
        if let next = OnboardingStep(rawValue: currentStep.rawValue + 1) {
            currentStep = next
        }
    }

    private func saveProfileAndAdvance() {
        if store.saveProfile(draftProfile) {
            profileValidationError = nil
            currentStep = .healthKitExplanation
        } else {
            profileValidationError = "氏名は必須です。空白以外の文字を入力してください。"
        }
    }

    private func applySelectedMode() {
        store.initialDisplayMode = selectedMode
        store.displayMode = selectedMode
    }

    private func finishOnboarding() {
        applySelectedMode()
        store.completeOnboarding()
        onComplete()
    }
}

#Preview {
    OnboardingFlowView(store: MockConditionStore(), isRerun: false, onComplete: {})
}
