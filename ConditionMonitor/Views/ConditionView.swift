import SwiftUI

struct ConditionView: View {
    @Bindable var store: MockConditionStore
    @State private var showingCasualShareSheet = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    modeSwitcherHeader

                    if store.isAutoRefreshing {
                        autoRefreshingBanner
                    }

                    if let errorMessage = store.evaluationErrorMessage ?? store.healthKitErrorMessage {
                        errorNoticeBanner(message: errorMessage)
                    }

                    if store.displayMode == .business {
                        businessContent
                    } else {
                        casualContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .navigationTitle("コンディション")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await store.refreshConditionData(trigger: .manual)
                        }
                    } label: {
                        if store.isLoadingHealthKit {
                            ProgressView()
                        } else {
                            Label("更新", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(store.isLoadingHealthKit)
                    .accessibilityIdentifier("refresh_condition_button")
                }
            }
            .navigationDestination(for: MetricKind.self) { kind in
                MetricDetailView(store: store, metricKind: kind)
            }
            .sheet(isPresented: $showingCasualShareSheet) {
                CasualShareSheet(store: store)
            }
        }
    }

    private var modeSwitcherHeader: some View {
        VStack(spacing: 8) {
            Picker("表示モード", selection: $store.displayMode) {
                ForEach(DisplayMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("display_mode_picker")

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    Text(store.dataStatusSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("condition_sample_status_text")
                    Spacer(minLength: 8)
                    Text(lastUpdatedCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("last_updated_text")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(store.dataStatusSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("condition_sample_status_text")
                    Text(lastUpdatedCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("last_updated_text")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var lastUpdatedCaption: String {
        if let evaluatedAt = store.lastEvaluatedAt {
            let triggerSuffix = store.lastSuccessfulRefreshTrigger.map { "（\($0.rawValue)）" } ?? ""
            return "最終更新: \(evaluatedAt.formatted(date: .numeric, time: .shortened))\(triggerSuffix)"
        }
        let triggerSuffix = store.lastRefreshTrigger.map { "（\($0.rawValue)）" } ?? ""
        return "更新: \(store.lastUpdatedAt.formatted(date: .omitted, time: .shortened))\(triggerSuffix)"
    }

    private var autoRefreshingBanner: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("最新データを自動更新中...")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityIdentifier("auto_refreshing_banner")
    }

    private func errorNoticeBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 4) {
                Text("HealthKit データの取得で問題が発生しました")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                if let lastEvaluatedAt = store.lastEvaluatedAt, !store.hasFreshEvaluationResult {
                    Text("前回の評価日時（\(lastEvaluatedAt.formatted(date: .numeric, time: .shortened))）の記録を表示しています。今回の結果として保存は行いません。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("condition_error_banner")
    }

    private var shouldShowBaselineGuideBanner: Bool {
        let fatigueDisplay = store.resolvedDisplayStatus(for: .fatigue)
        let sleepinessDisplay = store.resolvedDisplayStatus(for: .sleepiness)
        return store.healthKitErrorMessage == nil && (
            store.fatigueSnapshot.overallStatus != .normal ||
            store.sleepinessSnapshot.overallStatus != .normal ||
            fatigueDisplay == .healthKitUnavailableOrDenied ||
            sleepinessDisplay == .healthKitUnavailableOrDenied ||
            fatigueDisplay == .waitingForUpdate ||
            sleepinessDisplay == .waitingForUpdate ||
            fatigueDisplay == .insufficient ||
            sleepinessDisplay == .insufficient ||
            fatigueDisplay == .reference ||
            sleepinessDisplay == .reference
        )
    }

    private var baselineStatusGuideBanner: some View {
        let fStatus = store.fatigueSnapshot.overallStatus
        let sStatus = store.sleepinessSnapshot.overallStatus
        let fDisplay = store.resolvedDisplayStatus(for: .fatigue)
        let sDisplay = store.resolvedDisplayStatus(for: .sleepiness)
        let hasUnavailableOrDenied = fDisplay == .healthKitUnavailableOrDenied || sDisplay == .healthKitUnavailableOrDenied
        let allBuilding = fStatus == .buildingBaseline && sStatus == .buildingBaseline
        let hasBuilding = fStatus == .buildingBaseline || sStatus == .buildingBaseline
        let hasReference = fDisplay == .reference || sDisplay == .reference
        let hasInsufficientOrWaiting = fDisplay == .insufficient || sDisplay == .insufficient || fDisplay == .waitingForUpdate || sDisplay == .waitingForUpdate

        let accentColor: Color = {
            if hasUnavailableOrDenied || hasInsufficientOrWaiting {
                return .orange
            } else if hasBuilding {
                return .blue
            } else if hasReference {
                return .indigo
            } else {
                return .orange
            }
        }()

        let iconName: String = {
            if hasUnavailableOrDenied {
                return "heart.slash.fill"
            } else if hasBuilding {
                return "chart.bar.doc.horizontal"
            } else if hasReference {
                return "clock.arrow.circlepath"
            } else {
                return "info.circle.fill"
            }
        }()

        let titleText: String = {
            if hasUnavailableOrDenied {
                return "HealthKit 未接続・読み取り権限の確認"
            } else if allBuilding {
                return "個人基準値を作成しています"
            } else if hasBuilding {
                return "一部の指標で個人基準値を作成しています"
            } else if hasReference {
                return "前回の有効スコアを参考値として表示中"
            } else if hasInsufficientOrWaiting {
                return "一部データの反映・更新待ち"
            } else {
                return "暫定評価での表示中です"
            }
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .foregroundStyle(accentColor)
                    .accessibilityHidden(true)
                Text(titleText)
                    .font(.caption)
                    .fontWeight(.semibold)
            }

            if hasUnavailableOrDenied {
                Text("HealthKit へのアクセス許可が未実施、または読み取り対象データが 0 件です。「設定 > ヘルスケア連携」および iPhone の「ヘルスケア」アプリで読み取り許可をご確認ください。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if allBuilding {
                Text("比較の土台となる通常状態（個人基準値）を過去14日間から作成しています。有効日数が7日未満の指標がある場合は「—（未算出）」となり、0点として扱うことはありません。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if hasBuilding {
                Text("有効日数が7日未満の指標は未確立のため、該当スコアは「—（未算出）」として表示しています（0点として扱いません）。過去データが揃うと自動で評価に切り替わります。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if hasReference {
                Text("最新データの到着待ちまたは評価材料不足のため、保持期限内の前回有効スコアを「参考値」として区別表示しています（最新評価とは混同しません）。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if hasInsufficientOrWaiting {
                Text("直近の主睡眠や Watch データ（HRV・安静時心拍数等）の反映待ちまたは不足により、一部スコアを未算出（—）としています。0点補完は行いません。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("有効日数が7〜9日分の指標があるため暫定評価として表示しています。過去データが10日分以上揃うと通常評価へ自動で切り替わります。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let snapshot = store.healthDataSnapshot,
               snapshot.overallErrorMessage == nil,
               !store.personalBaseline.allMetrics.isEmpty {
                let daySummary = store.personalBaseline.allMetrics
                    .map { "\($0.kind.shortLabel) \($0.effectiveDaysCount)/14日" }
                    .joined(separator: "・")
                Text("指標別の有効日数：\(daySummary)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("baseline_guide_banner")
    }

    private var businessContent: some View {
        VStack(spacing: 10) {
            if shouldShowBaselineGuideBanner {
                baselineStatusGuideBanner
            }

            BusinessMetricCard(
                snapshot: store.fatigueSnapshot,
                displayStatus: store.resolvedDisplayStatus(for: .fatigue),
                freshnessState: store.resolvedFreshnessState(for: .fatigue)
            )
            BusinessMetricCard(
                snapshot: store.sleepinessSnapshot,
                displayStatus: store.resolvedDisplayStatus(for: .sleepiness),
                freshnessState: store.resolvedFreshnessState(for: .sleepiness)
            )
            BusinessRecentTrendCard(trend: store.recentFatigueTrend)

            Text("※ スコアは個人基準に基づくアプリ独自の初期仮説による推定値であり、医療診断・脳機能の直接測定・作業や運転の可否判定を行うものではありません。スコアが低くても、疲労や眠気の自覚がある場合はご自身の感覚と安全確保を優先してください。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
        }
    }

    private var casualContent: some View {
        VStack(spacing: 14) {
            VStack(spacing: 14) {
                Text(store.isManualCasualMessage ? "手動選択メッセージ" : "現在のコンディション表現（自動選択）")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !store.profile.trimmedName.isEmpty {
                    Text(store.profile.trimmedName)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                }

                Text(store.activeCasualMessage.text)
                    .font(.system(size: 32, weight: .bold))
                    .lineSpacing(4)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                    .accessibilityIdentifier("casual_message_text")

                Button {
                    showingCasualShareSheet = true
                } label: {
                    Label("この表現を共有", systemImage: "square.and.arrow.up")
                        .fontWeight(.semibold)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 2)
                .accessibilityIdentifier("casual_share_button")

                Text("※ 共有前にプレビューを確認でき、健康数値やスコアは含まれません。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))

            CasualRecentTrendCard(trend: store.recentFatigueTrend)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    NavigationLink(value: MetricKind.fatigue) {
                        Label("疲労度の詳細", systemImage: "chevron.right")
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("casual_detail_fatigue_link")

                    NavigationLink(value: MetricKind.sleepiness) {
                        Label("眠気の詳細", systemImage: "chevron.right")
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("casual_detail_sleepiness_link")
                }

                VStack(spacing: 10) {
                    NavigationLink(value: MetricKind.fatigue) {
                        Label("疲労度の詳細", systemImage: "chevron.right")
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("casual_detail_fatigue_link")

                    NavigationLink(value: MetricKind.sleepiness) {
                        Label("眠気の詳細", systemImage: "chevron.right")
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("casual_detail_sleepiness_link")
                }
            }

            Text("※ ご自身の体調や眠気の自覚がある場合は、表示に関わらず無理をせず休憩・安全確保を優先してください。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

private struct BusinessMetricCard: View {
    let snapshot: MetricSnapshot
    let displayStatus: ConditionDisplayStatus
    let freshnessState: ScoreFreshnessState

    var body: some View {
        NavigationLink(value: snapshot.kind) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(snapshot.kind.title)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 8)
                        statusBadge
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(snapshot.kind.title)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        statusBadge
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if (displayStatus == .latest || displayStatus == .provisional),
                       let score = snapshot.score,
                       let level = snapshot.scoreLevel {
                        Text("\(score)")
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .foregroundStyle(color(for: score))
                            .accessibilityIdentifier("\(snapshot.kind.rawValue)_score_value")

                        Text(level.rawValue)
                            .font(.title2)
                            .fontWeight(.bold)
                            .foregroundStyle(color(for: score))
                            .accessibilityIdentifier("\(snapshot.kind.rawValue)_level_label")
                    } else if displayStatus == .reference, let ref = snapshot.retainedReference {
                        Text("\(ref.score)")
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("\(snapshot.kind.rawValue)_score_value")

                        Text("参考値（\(ref.scoreLevel.rawValue)）")
                            .font(.title2)
                            .fontWeight(.bold)
                            .foregroundStyle(.indigo)
                            .accessibilityIdentifier("\(snapshot.kind.rawValue)_level_label")
                    } else {
                        Text("—")
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("\(snapshot.kind.rawValue)_score_value")
                        let uncomputedSuffix = freshnessState == .expired ? "期限切れ・未算出" : "未算出"
                        Text("\(displayStatus.badgeLabel)（\(uncomputedSuffix)）")
                            .font(.title3)
                            .fontWeight(.bold)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("\(snapshot.kind.rawValue)_level_label")
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }

                Text(snapshot.shortDescription)
                    .font(.callout)
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)

                if displayStatus == .reference, let ref = snapshot.retainedReference {
                    let dataDateText = (ref.latestSourceDataDate ?? ref.evaluatedAt).formatted(date: .numeric, time: .shortened)
                    Text("※ 最新評価未取得のため前回の有効スコアを参考表示（算出：\(ref.evaluatedAt.formatted(date: .numeric, time: .shortened))／使用データ最新：\(dataDateText)）")
                        .font(.caption2)
                        .foregroundStyle(.indigo)
                } else if freshnessState == .expired {
                    Text("※ 前回の有効スコアは保持期限（疲労36時間／眠気12時間）を過ぎたため参考値としても非表示としています（0点ではありません）。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if snapshot.score == nil {
                    Text("※ 「—」は未算出を意味し、0点（異常なし）ではありません。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let latestData = snapshot.latestSourceDataDate,
                   (displayStatus == .latest || displayStatus == .provisional) {
                    Text("使用データの最新日時：\(latestData.formatted(date: .numeric, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if !snapshot.missingItems.isEmpty {
                    Text("不足項目：\(snapshot.missingItems.joined(separator: "、"))")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.leading)
                }

                Divider()

                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text("評価材料の充足度：\(snapshot.sufficiencyPercent)%（\(snapshot.sufficiencyStatus.rawValue)）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("詳細を見る")
                            .font(.caption)
                            .foregroundStyle(.tint)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("評価材料の充足度：\(snapshot.sufficiencyPercent)%（\(snapshot.sufficiencyStatus.rawValue)）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("詳細を見る")
                            .font(.caption)
                            .foregroundStyle(.tint)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("business_card_\(snapshot.kind.rawValue)")
    }

    private var statusBadge: some View {
        Text(displayStatus.badgeLabel)
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(statusBadgeColor.opacity(0.15), in: Capsule())
            .foregroundStyle(statusBadgeColor)
    }

    private var statusBadgeColor: Color {
        switch displayStatus {
        case .latest:
            return .secondary
        case .provisional:
            return .orange
        case .reference:
            return .indigo
        case .buildingBaseline:
            return .blue
        case .waitingForUpdate:
            return .blue
        case .insufficient, .healthKitUnavailableOrDenied:
            return .orange
        }
    }

    private func color(for score: Int) -> Color {
        switch score {
        case ..<40:
            return .green
        case 40..<60:
            return .orange
        default:
            return .red
        }
    }
}

private struct BusinessRecentTrendCard: View {
    let trend: RecentFatigueTrendSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    Text("最近の傾向（直近7日間）")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    trendBadge
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("最近の傾向（直近7日間）")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    trendBadge
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(trend.status.businessIcon)
                    .font(.title)
                    .fontWeight(.bold)
                    .foregroundStyle(accentColor)
                    .accessibilityIdentifier("recent_trend_business_icon")

                Text(trend.status.businessLabel)
                    .font(.title2)
                    .fontWeight(.bold)
                    .foregroundStyle(trend.status == .indeterminate ? Color.secondary : Color.primary)
                    .accessibilityIdentifier("recent_trend_business_label")
            }

            Text(trend.status.businessSupplement)
                .font(.callout)
                .lineSpacing(2)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("recent_trend_business_supplement")

            Text("※ 直近7日間の推移に基づく参考情報であり、当日の潜在的疲労度スコアには加算していません。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recent_trend_business_card")
    }

    private var trendBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: trend.status.businessSymbolName)
                .accessibilityHidden(true)
            Text(trend.status.businessLabel)
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(accentColor.opacity(0.15), in: Capsule())
        .foregroundStyle(accentColor)
    }

    private var accentColor: Color {
        switch trend.status {
        case .accumulating:
            return .orange
        case .stable:
            return .blue
        case .recovering:
            return .green
        case .indeterminate:
            return .secondary
        }
    }
}

private struct CasualRecentTrendCard: View {
    let trend: RecentFatigueTrendSnapshot

    var body: some View {
        VStack(spacing: 8) {
            Text("最近の傾向")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(trend.status.casualTitle)
                .font(.title3)
                .fontWeight(.bold)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("recent_trend_casual_label")

            if let supplement = trend.status.casualSupplement {
                Text(supplement)
                    .font(.callout)
                    .lineSpacing(2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("recent_trend_casual_supplement")
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recent_trend_casual_card")
    }
}

private extension BaselineMetricKind {
    var shortLabel: String {
        switch self {
        case .hrv:
            return "HRV"
        case .restingHeartRate:
            return "心拍"
        case .mainSleep:
            return "主睡眠"
        case .activeEnergy:
            return "活動"
        case .awakeMinutes:
            return "中断"
        }
    }
}

#Preview {
    ConditionView(store: MockConditionStore())
}
