import SwiftUI

/// A self-contained illustration. It never reads or writes the app store or HealthKit.
struct DemoOverviewView: View {
    @State private var mode: DisplayMode = .business

    var body: some View {
        List {
            Section {
                Text("架空のデモデータです。実測値・実際の履歴ではありません。")
                    .font(.headline)
                Picker("デモモード", selection: $mode) {
                    Text("BUSINESS").tag(DisplayMode.business)
                    Text("CASUAL").tag(DisplayMode.casual)
                }.pickerStyle(.segmented)
            }
            Section("コンディション（デモ）") {
                if mode == .business {
                    LabeledContent("潜在的疲労度", value: "35 / 100（架空）")
                    LabeledContent("眠気リスク", value: "55 / 100（架空）")
                } else {
                    Text("デモ表示です")
                }
                NavigationLink("コンディション詳細（デモ）") {
                    List {
                        Text("架空の表示例。実際の推定結果ではありません。")
                        LabeledContent("主睡眠", value: "7時間（架空）")
                        LabeledContent("推定理由", value: "個人基準との比較例")
                    }.navigationTitle("詳細・デモ")
                }
                NavigationLink("履歴（デモ）") {
                    List {
                        Text("架空の表示例。実際の履歴に保存されません。")
                        LabeledContent("サンプル 1", value: "疲労 35 / 眠気 55")
                        LabeledContent("サンプル 2", value: "疲労 25 / 眠気 40")
                    }.navigationTitle("履歴・デモ")
                }
            }
            Section {
                Text("電子名札への送信も固定の架空データのみです。設定から名札のプレビューを開いてください。")
            }
        }
        .navigationTitle("架空データのデモ")
    }
}
