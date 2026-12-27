import SwiftUI
import Charts

struct HistoryView: View {
    @Bindable var store: MockConditionStore
    @State private var selectedPeriod: HistoryPeriod = .weekly
    @State private var selectedDayIndex: Int = 29

    private var displayedPoints: [DailyScorePoint] {
        switch selectedPeriod {
        case .daily:
            let safeIndex = min(max(selectedDayIndex, 0), max(store.dailyHistory.count - 1, 0))
            return store.dailyHistory.isEmpty ? [] : [store.dailyHistory[safeIndex]]
        case .weekly:
            return Array(store.dailyHistory.suffix(7))
        case .monthly:
            return store.dailyHistory
        }
    }

    private var hasAnyChartPoint: Bool {
        displayedPoints.contains { $0.fatigueScore != nil || $0.sleepinessScore != nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("表示期間", selection: $selectedPeriod) {
                        ForEach(HistoryPeriod.allCases) { period in
                            Text(period.rawValue).tag(period)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("history_period_picker")

                    if selectedPeriod == .daily, !store.dailyHistory.isEmpty {
                        Picker("対象日", selection: $selectedDayIndex) {
                            ForEach(Array(store.dailyHistory.enumerated()), id: \.offset) { index, point in
                                Text(point.shortLabel).tag(index)
                            }
                        }
                    }
                }

                Section("最近の傾向（直近7日間）") {
                    let trend = store.recentFatigueTrend
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: trend.status.businessSymbolName)
                                .foregroundStyle(trendAccentColor(for: trend.status))
                                .accessibilityHidden(true)
                            Text("\(trend.status.businessIcon) \(trend.status.businessLabel)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .accessibilityIdentifier("history_recent_trend_label")
                        }
                        Text(trend.status.businessSupplement)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("history_recent_trend_supplement")
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("history_recent_trend_card")
                }

                if selectedPeriod != .daily {
                    Section("推移グラフ（欠測日は非描画）") {
                        if hasAnyChartPoint {
                            trendChartView
                                .frame(height: 180)
                                .padding(.vertical, 4)
                        } else {
                            Text("この期間に算出された推定スコアはまだありません（欠測日・評価材料不足日は0として描画しません）。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        }
                    }
                }

                Section(selectedPeriod == .daily ? "指定日の記録" : "日別一覧（タップで詳細・更新履歴へ）") {
                    ForEach(displayedPoints.reversed()) { point in
                        NavigationLink(value: point) {
                            HistoryDayRow(
                                point: point,
                                correctionsCount: store.correctionHistory(for: point.date).count
                            )
                        }
                        .accessibilityIdentifier("history_row_\(point.shortLabel)")
                    }
                }

                if selectedPeriod == .daily, let selectedPoint = displayedPoints.first {
                    let dayRecords = store.estimateHistory(for: selectedPoint.date)
                    if !dayRecords.isEmpty {
                        Section("指定日の更新履歴（\(dayRecords.count)件）") {
                            ForEach(dayRecords) { record in
                                EstimateHistoryRecordRow(record: record)
                            }
                        }
                    }
                }

                Section("本人による補正履歴（推定値とは別保存）") {
                    if store.correctionHistory.isEmpty {
                        Text("まだ補正履歴はありません。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.correctionHistory) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.metricKind.title)
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                    Spacer()
                                    Text(item.respondedAt.formatted(date: .numeric, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text("感覚：\(item.choice.label(for: item.metricKind))（対象日：\(item.date.formatted(date: .abbreviated, time: .omitted))）")
                                    .font(.caption)
                                if let score = item.estimatedScoreAtResponse {
                                    Text("回答時点の推定スコア（別保存・上書きなし）：\(score)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("回答時点の推定スコア：算出なし（評価材料不足）")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("履歴")
            .navigationDestination(for: DailyScorePoint.self) { point in
                HistoryDayDetailView(store: store, point: point)
            }
        }
    }

    private var trendChartView: some View {
        let calendar = Calendar.current
        let startDay = displayedPoints.first.map { calendar.startOfDay(for: $0.date) }
        let lastDayStart = displayedPoints.last.map { calendar.startOfDay(for: $0.date) }
        let endBoundary = lastDayStart.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } ?? lastDayStart
        let strideCount = selectedPeriod == .monthly ? 7 : 1

        return Chart {
            ForEach(displayedPoints) { point in
                if let fatigue = point.fatigueScore {
                    LineMark(
                        x: .value("日付", point.date, unit: .day),
                        y: .value("スコア", fatigue),
                        series: .value("指標", "潜在的疲労度")
                    )
                    .foregroundStyle(.blue)

                    PointMark(
                        x: .value("日付", point.date, unit: .day),
                        y: .value("スコア", fatigue)
                    )
                    .foregroundStyle(.blue)
                }

                if let sleepiness = point.sleepinessScore {
                    LineMark(
                        x: .value("日付", point.date, unit: .day),
                        y: .value("スコア", sleepiness),
                        series: .value("指標", "眠気リスク")
                    )
                    .foregroundStyle(.orange)

                    PointMark(
                        x: .value("日付", point.date, unit: .day),
                        y: .value("スコア", sleepiness)
                    )
                    .foregroundStyle(.orange)
                }
            }
        }
        .chartYScale(domain: 0...100)
        .chartXScale(domain: (startDay ?? .now)...(endBoundary ?? .now))
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: strideCount)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(
                    format: .dateTime.month(.defaultDigits).day(.defaultDigits),
                    centered: selectedPeriod == .weekly
                )
            }
        }
        .chartForegroundStyleScale([
            "潜在的疲労度": Color.blue,
            "眠気リスク": Color.orange
        ])
    }

    private func trendAccentColor(for status: RecentFatigueTrendStatus) -> Color {
        switch status {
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

private struct HistoryDayRow: View {
    let point: DailyScorePoint
    let correctionsCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(point.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Spacer()
                if point.evaluationCount > 1 {
                    Text("更新\(point.evaluationCount)回")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                if point.fatigueScore == nil && point.sleepinessScore == nil {
                    Text(point.evaluationCount == 0 ? "未評価" : "材料不足")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }
            }

            HStack(spacing: 16) {
                Text("疲労：\(point.fatigueScore.map(String.init) ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("眠気：\(point.sleepinessScore.map(String.init) ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if correctionsCount > 0 {
                    Text("補正：\(correctionsCount)件")
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
            }

            Text(point.dataSummary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }
}

private struct EstimateHistoryRecordRow: View {
    let record: ConditionEstimateHistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("評価時刻：\(record.evaluatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Spacer()
                if let fetchedAt = record.healthKitFetchedAt {
                    Text("HK取得 \(fetchedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("潜在的疲労度：\(record.fatigueScore.map { "\($0)（\(record.fatigueLevel?.rawValue ?? "")）" } ?? "非表示") ／ \(record.fatigueOverallStatus.displayLabel) ／ 充足度 \(record.fatigueSufficiencyPercent)%")
                    .font(.caption)
                if !record.fatigueMissingItems.isEmpty {
                    Text("疲労不足：\(record.fatigueMissingItems.joined(separator: "、"))")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("眠気リスク：\(record.sleepinessScore.map { "\($0)（\(record.sleepinessLevel?.rawValue ?? "")）" } ?? "非表示") ／ \(record.sleepinessOverallStatus.displayLabel) ／ 充足度 \(record.sleepinessSufficiencyPercent)%")
                    .font(.caption)
                if !record.sleepinessMissingItems.isEmpty {
                    Text("眠気不足：\(record.sleepinessMissingItems.joined(separator: "、"))")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Text("基準状態：\(record.baselineSummaryText)")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Text("疲労理由：\(record.fatigueReasonText)")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Text("最近の傾向：\(record.recentTrendStatus.businessIcon) \(record.recentTrendStatus.businessLabel)")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Text("眠気理由：\(record.sleepinessReasonText)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct HistoryDayDetailView: View {
    let store: MockConditionStore
    let point: DailyScorePoint

    private var dayEstimateRecords: [ConditionEstimateHistoryItem] {
        store.estimateHistory(for: point.date)
    }

    private var dayCorrections: [CorrectionHistoryItem] {
        store.correctionHistory(for: point.date)
    }

    var body: some View {
        List {
            Section("保存された日次サマリー") {
                LabeledContent("日付", value: point.date.formatted(date: .long, time: .omitted))
                LabeledContent(
                    "潜在的疲労度（最新）",
                    value: point.fatigueScore.map { "\($0)（\(ScoreLevel(score: $0).rawValue)）" } ?? "欠測／非表示"
                )
                LabeledContent(
                    "眠気リスク（最新）",
                    value: point.sleepinessScore.map { "\($0)（\(ScoreLevel(score: $0).rawValue)）" } ?? "欠測／非表示"
                )
                if let latestAt = point.latestEvaluatedAt {
                    LabeledContent("最終評価時刻", value: latestAt.formatted(date: .omitted, time: .shortened))
                }
            }

            Section("取得状況・要約") {
                Text(point.dataSummary)
                    .font(.subheadline)
                if let note = point.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("当日の更新履歴（\(dayEstimateRecords.count)件・過去結果の上書きなし）") {
                if dayEstimateRecords.isEmpty {
                    Text("この日の保存済み評価履歴はありません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(dayEstimateRecords) { record in
                        EstimateHistoryRecordRow(record: record)
                    }
                }
            }

            Section("当日の本人補正履歴（推定値と分離して記録）") {
                if dayCorrections.isEmpty {
                    Text("この日の本人補正記録はありません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(dayCorrections) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.metricKind.title)
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Spacer()
                                Text(item.respondedAt.formatted(date: .omitted, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text("感覚：\(item.choice.label(for: item.metricKind))")
                                .font(.caption)
                            Text("回答時点の推定スコア：\(item.estimatedScoreAtResponse.map(String.init) ?? "算出なし")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("現在のコンディション詳細へ") {
                NavigationLink("潜在的疲労度の詳細へ") {
                    MetricDetailView(store: store, metricKind: .fatigue)
                }
                NavigationLink("眠気リスクの詳細へ") {
                    MetricDetailView(store: store, metricKind: .sleepiness)
                }
            }
        }
        .navigationTitle(point.shortLabel)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    HistoryView(store: MockConditionStore())
}
