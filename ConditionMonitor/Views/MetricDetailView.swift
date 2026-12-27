import SwiftUI
import Charts

struct MetricDetailView: View {
    @Bindable var store: MockConditionStore
    let metricKind: MetricKind

    @State private var selectedChoice: CorrectionChoice?
    @State private var showCorrectionSavedBanner = false

    private var snapshot: MetricSnapshot {
        store.snapshot(for: metricKind)
    }

    private var displayStatus: ConditionDisplayStatus {
        store.resolvedDisplayStatus(for: metricKind)
    }

    private var freshnessState: ScoreFreshnessState {
        store.resolvedFreshnessState(for: metricKind)
    }

    private var availableElements: [MetricElementSample] {
        snapshot.elements.filter { !$0.isMissing }
    }

    private var missingElements: [MetricElementSample] {
        snapshot.elements.filter(\.isMissing)
    }

    private var hasAnyWeeklyChartData: Bool {
        snapshot.weeklySeries.contains { point in
            (metricKind == .fatigue ? point.fatigueScore : point.sleepinessScore) != nil
        }
    }

    private var isShowingPersistedSummaryWithoutLiveSnapshot: Bool {
        store.healthDataSnapshot == nil && store.lastEvaluatedAt != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                scoreSummarySection
                if metricKind == .fatigue {
                    recentTrendSection
                }
                baselineComparisonSection
                weeklyChartSection
                influencingElementsSection
                reasonSection
                sufficiencySection
                correctionSection
            }
            .padding()
        }
        .navigationTitle(metricKind.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    // 1. 推定スコアと状態レベル・最終更新日時
    private var scoreSummarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("推定スコアと状態レベル")
                .font(.caption)
                .foregroundStyle(.secondary)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    scoreValueView
                    Spacer()
                    statusBadge
                }

                VStack(alignment: .leading, spacing: 8) {
                    scoreValueView
                    statusBadge
                }
            }

            if let evaluatedAt = store.lastEvaluatedAt {
                let triggerText = store.lastSuccessfulRefreshTrigger.map { "・\($0.rawValue)" } ?? ""
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text("最終算出：\(evaluatedAt.formatted(date: .numeric, time: .shortened))\(triggerText)")
                        if let targetDate = store.currentEvaluationTargetDate {
                            Text("（サイクル対象日：\(targetDate.formatted(date: .abbreviated, time: .omitted))）")
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("最終算出：\(evaluatedAt.formatted(date: .numeric, time: .shortened))\(triggerText)")
                        if let targetDate = store.currentEvaluationTargetDate {
                            Text("サイクル対象日：\(targetDate.formatted(date: .abbreviated, time: .omitted))")
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text("最終算出：未評価（HealthKit データ取得待ち）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let latestDataDate = snapshot.latestSourceDataDate ?? snapshot.retainedReference?.latestSourceDataDate {
                Text("使用データの最新日時：\(latestDataDate.formatted(date: .numeric, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if displayStatus == .reference, let ref = snapshot.retainedReference {
                Text("※ 現在の有効評価材料が不足または同期待ちのため、保持期限内（\(ref.expiresAt.formatted(date: .numeric, time: .shortened))まで）の前回スコア（\(ref.evaluatedAt.formatted(date: .numeric, time: .shortened))算出）を参考値として区別表示しています。")
                    .font(.caption2)
                    .foregroundStyle(.indigo)
            } else if freshnessState == .expired {
                Text("※ 前回のスコアは保持期限を超過したため期限切れとし、現在値や参考値として表示していません。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage = store.healthKitErrorMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Text("HealthKit データの取得に失敗しています")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("※ これは通信・取得処理のエラーであり、体データの不足（未装着・未記録）とは区別されます。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if displayStatus != .latest {
                let isBuilding = displayStatus == .buildingBaseline || displayStatus == .waitingForUpdate
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(displayStatus.badgeLabel)時の内訳")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(isBuilding ? .blue : .orange)
                    if isShowingPersistedSummaryWithoutLiveSnapshot {
                        Text("前回の保存済み評価サマリーを表示しています（「更新」で最新データの内訳を取得できます）。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        let availableNames = availableElements.map(\.name)
                        Text("利用可能：\(availableNames.isEmpty ? "なし" : availableNames.joined(separator: "、"))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !snapshot.missingItems.isEmpty {
                        Text("不足情報：\(snapshot.missingItems.joined(separator: "、"))")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((isBuilding ? Color.blue : Color.orange).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }

            Text("※ スコアは個人基準に基づくアプリ独自の初期仮説による推定値であり、医療上の診断・脳機能の直接測定・作業や運転の可否を判定する基準ではありません。ご自身で疲労や眠気を感じる場合は、スコアに関わらず自覚を優先してください。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var scoreValueView: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if (displayStatus == .latest || displayStatus == .provisional),
               let score = snapshot.score,
               let level = snapshot.scoreLevel {
                Text("\(score)")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text(level.rawValue)
                    .font(.title2)
                    .fontWeight(.semibold)
            } else if displayStatus == .reference, let ref = snapshot.retainedReference {
                Text("\(ref.score)")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(.secondary)
                Text("参考値（\(ref.scoreLevel.rawValue)）")
                    .font(.headline)
                    .foregroundStyle(.indigo)
            } else {
                Text("—")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(.secondary)
                let suffix = freshnessState == .expired ? "期限切れのため未算出" : "のため未算出"
                Text("\(displayStatus.badgeLabel)\(suffix)")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var statusBadge: some View {
        Text(displayStatus.badgeLabel)
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.15), in: Capsule())
    }

    private var recentTrendSection: some View {
        let trend = store.recentFatigueTrend
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    Text("最近の傾向（直近7日間）")
                        .font(.headline)
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: trend.status.businessSymbolName)
                            .accessibilityHidden(true)
                        Text(trend.status.businessLabel)
                    }
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("最近の傾向（直近7日間）")
                        .font(.headline)
                    Text("\(trend.status.businessIcon) \(trend.status.businessLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(trend.status.businessIcon)
                    .font(.title3)
                    .fontWeight(.bold)
                Text(trend.status.businessLabel)
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }

            Text(trend.status.businessSupplement)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(trend.reasonText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("※ 直近7日間の推移に基づく参考情報であり、当日の潜在的疲労度スコアには加算していません。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("metric_detail_recent_trend_section")
    }

    // 2. 個人の通常状態（個人基準値）との比較（指標別有効日数管理）
    private var baselineComparisonSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("個人基準値との比較（過去14日間）")
                .font(.headline)

            if isShowingPersistedSummaryWithoutLiveSnapshot {
                Text("前回の保存済み評価サマリーを表示しています。指標別の今回値・14日間基準値（中央値・MAD）の詳細は、コンディション画面の「更新」で最新データを取得すると表示されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.elements) { element in
                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text(element.name)
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Spacer()
                                Text("\(element.effectiveDays)日 / 14日（\(element.baselineStatus.rawValue)）")
                                    .font(.caption2)
                                    .foregroundStyle(element.baselineStatus == .unestablished ? Color.orange : Color.secondary)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(element.name)
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Text("有効日数：\(element.effectiveDays)日 / 14日（\(element.baselineStatus.rawValue)）")
                                    .font(.caption2)
                                    .foregroundStyle(element.baselineStatus == .unestablished ? Color.orange : Color.secondary)
                            }
                        }

                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text("今回：\(element.currentValueText)")
                                    .font(.caption)
                                Spacer()
                                Text(element.baselineText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text("今回：\(element.currentValueText)")
                                    .font(.caption)
                                Text(element.baselineText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    if element.id != snapshot.elements.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // 3. 直近7日間の推移グラフ（欠測日は0として描かない）
    private var weeklyChartSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("直近7日間の推移")
                .font(.headline)

            if hasAnyWeeklyChartData {
                Chart(snapshot.weeklySeries) { point in
                    let value = metricKind == .fatigue ? point.fatigueScore : point.sleepinessScore
                    if let value {
                        LineMark(
                            x: .value("日付", point.date, unit: .day),
                            y: .value("スコア", value)
                        )
                        .interpolationMethod(.catmullRom)

                        PointMark(
                            x: .value("日付", point.date, unit: .day),
                            y: .value("スコア", value)
                        )
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 1)) { value in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day(.defaultDigits), centered: true)
                    }
                }
                .frame(height: 160)
            } else {
                Text("直近7日間に保存された推定スコアがありません（HealthKit 更新後に記録が蓄積されます）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 24)
            }

            Text("※ データがない日や評価材料不足の日は0として描画せず欠測として扱います。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // 4. 推定に影響したデータ項目
    private var influencingElementsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("推定に影響したデータ項目")
                .font(.headline)

            if isShowingPersistedSummaryWithoutLiveSnapshot {
                Text("最新データの取得後に、各指標の影響方向と説明が表示されます。下の「推定理由」から前回評価の概要を確認できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.elements) { element in
                    HStack(alignment: .top) {
                        Image(systemName: iconName(for: element))
                            .foregroundStyle(iconColor(for: element))
                            .font(.subheadline)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(element.name)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text(element.directionNote)
                                .font(.caption)
                                .foregroundStyle(element.isMissing ? Color.orange : Color.secondary)
                            Text(plainLanguageGuide(for: element.id))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func plainLanguageGuide(for elementId: String) -> String {
        switch elementId {
        case "hrv":
            return "見方の目安：心拍のゆらぎです。普段より下がっているときは体がお疲れ・回復途中のサインになりやすい項目です。"
        case "rhr":
            return "見方の目安：安静時の脈拍です。普段より高めが続くと体に負荷がかかっている傾向があります。"
        case "sleep":
            return "見方の目安：直近の主な睡眠の長さです。ご自身の普段の長さや目標より短いと回復不足につながりやすくなります。"
        case "activity":
            return "見方の目安：前日の活動量です。多く動いた日は負荷の参考として加味しますが、これだけで疲れているとは断定しません。"
        case "recent_sleep":
            return "見方の目安：直近の主睡眠の長さです。目標や普段より短いと眠気が出やすくなります。"
        case "sleep_debt_72h":
            return "見方の目安：昼寝も含めた直近3日間の合計睡眠時間です。寝不足が重なっていないかを確認します。"
        case "time_since_wake":
            return "見方の目安：目が覚めてからの経過時間です。12時間・16時間を超えると眠気が出やすい時間帯に入ります。"
        case "sleep_awake":
            return "見方の目安：睡眠途中で目が覚めた時間です。未計測の場合は0分とみなさず評価対象から外します。"
        default:
            return "見方の目安：ご自身の過去の通常状態と比較して変化を確認します。"
        }
    }

    private func iconName(for element: MetricElementSample) -> String {
        if element.isMissing {
            return "exclamationmark.circle"
        }
        if element.isAuxiliary {
            return "circle.dashed"
        }
        return "checkmark.circle.fill"
    }

    private func iconColor(for element: MetricElementSample) -> Color {
        if element.isMissing {
            return .orange
        }
        if element.isAuxiliary {
            return .orange
        }
        return .accentColor
    }

    // 5. 推定理由の文章
    private var reasonSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("推定理由")
                .font(.headline)
            Text(snapshot.reasonText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if snapshot.score == nil {
                Text("※ スコアが「—」となっているのは「評価材料不足」または「個人基準値の作成中」のためであり、0点という意味ではありません。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // 6. 評価材料の充足度と不足データ
    private var sufficiencySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("評価材料の充足度")
                .font(.headline)
            Text("充足度：\(snapshot.sufficiencyPercent)%（\(snapshot.sufficiencyStatus.rawValue)）")
                .font(.subheadline)

            if snapshot.missingItems.isEmpty {
                Text("不足している評価材料はありません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("不足データ：\(snapshot.missingItems.joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Text("※ 睡眠データや測定データがない場合は0時間・0点と断定せず、未装着・未記録等の可能性を考慮して評価材料不足として扱います。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // 7. 本人による3段階補正
    private var correctionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本人による補正（感覚の記録）")
                .font(.headline)
            Text("回答内容は実測データや現在の推定値を即座に書き換えず、履歴として別保存されます。")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(CorrectionChoice.allCases) { choice in
                Button {
                    selectedChoice = choice
                    store.recordCorrection(for: metricKind, choice: choice)
                    showCorrectionSavedBanner = true
                } label: {
                    HStack {
                        Text(choice.label(for: metricKind))
                            .font(.subheadline)
                        Spacer()
                        if selectedChoice == choice {
                            Image(systemName: "checkmark.circle.fill")
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .background(
                        selectedChoice == choice
                            ? Color.accentColor.opacity(0.15)
                            : Color(.tertiarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("correction_button_\(choice.rawValue)")
            }

            if showCorrectionSavedBanner {
                Text("補正フィードバックを記録しました（履歴タブで確認できます）。")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("correction_saved_banner")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

#Preview {
    NavigationStack {
        MetricDetailView(store: MockConditionStore(), metricKind: .fatigue)
    }
}
