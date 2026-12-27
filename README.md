# ConditionMonitor

**v0.1.0-beta** — HealthKitで取得したデータを個人基準と比較し、iPhoneでコンディションを可視化、Raspberry Piの電子名札へ表示する研究・開発用試作です。

> 医療機器ではなく、診断・治療を目的としません。潜在的疲労度・眠気リスクは独自の推定で、臨床的妥当性は未検証です。測定誤差、欠損、更新遅延の影響を受けます。運転や危険作業の可否を本システムだけで判断しないでください。

## 特徴

- 睡眠、HRV、安静時心拍、活動エネルギーと14日間の個人基準を用いた推定。欠損をゼロ扱いせず、充足度と理由を表示。
- BUSINESS／CASUAL表示、本人補正、履歴、HealthKitの更新検知。
- Wi-Fi経由でPiと表示を連携。**通信はHTTP平文の試作で、名札には架空データのみ送信します。** 自動同期は初期OFF。トークンは平文で送られるため隔離環境で使用してください。

## 構成

```mermaid
flowchart LR
  HK[HealthKit] --> P[睡眠・生体データ処理]
  P --> B[個人基準と推定]
  B --> I[iPhone表示・履歴]
  I -->|選択したモード| M[固定の架空データ生成]
  M -->|任意のHTTP送信・試作| S[Pi受信]
  S --> D[Pillow・ディスプレイ]
```

SwiftUI、SwiftData、HealthKit、Python、Pillowを使用。対象試作機はiPhone、必要に応じApple Watch、Raspberry Pi Zero 2 WとWaveshare 3.5inch RPi LCD (G)。今回の公開版はiPhone・Raspberry Pi実機で再検証しておらず、配線・縦表示・OSの組み合わせの動作は保証できません。

## セットアップとデモ

- [iOS](docs/ios_setup.md)：Xcodeで開き、自分のBundle IDとTeamを設定。実機でHealthKitの権限が必要です。
- [Raspberry Pi](docs/raspberry_pi_setup.md)：依存の導入、設定例、起動とモック描画の確認。
- 架空データを用いる描画テストは `cd raspberry_pi && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -p 'test_renderer.py' -v`。iOSの固定デモ表示は設定から開けます。実機での検証は未了です。

[構成](docs/architecture.md) · [推定](docs/scoring.md) · [ハードウェア](docs/hardware.md) · [プライバシー](docs/privacy.md) · [既知の問題](docs/known_issues.md)

## 検証状況

iOS署名なしビルド成功、iOSユニットテスト91件・UIテスト6件成功。Raspberry Pi側はMac上で19件成功（ユーザー確認）、合計116件。今回の公開版はiPhoneとRaspberry Piの実機再検証を省略しており、実機動作を保証しません。Swift 6への移行時に対応が必要なMainActor等の警告が残っています。

今後は暗号化された実データ通信、実機検証、依存環境の固定、推定の検証を進めます。

## English

ConditionMonitor is a beta research prototype combining HealthKit, personal baselines, iPhone visualization and a Raspberry Pi name tag. Scores are not clinically validated and this is not a medical device. Name tag transmission uses fictional data over unencrypted HTTP. This release has not been retested on physical devices.

開発ブランチの扱いと旧履歴の公開禁止については [ブランチ運用](docs/branching.md) を参照してください。

### 架空データのデモ

設定 →「架空データのデモ」でBUSINESS／CASUAL、架空の詳細・履歴を表示します。この画面の数値は固定の表示例で、推定の実行結果ではなく、HealthKitや履歴に保存されません。電子名札設定では、手動・自動・再送の全HTTP送信で固定の架空データを使います。通信テストにはPiの隔離環境とデモ専用トークンが必要です。トークンもHTTP上は平文です。実機での確認は未完了です。
