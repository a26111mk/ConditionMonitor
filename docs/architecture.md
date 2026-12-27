# アーキテクチャ

```mermaid
flowchart TD
 H[HealthKit: 睡眠 HRV 安静時心拍 活動] --> P[取得・統合]
 P --> B[14日個人基準]
 P --> F[疲労推定]
 B --> F
 P --> S[眠気推定]
 B --> S
 F --> V[iPhone: 理由・履歴・補正]
 S --> V
 V -->|モードのみ指定| X[固定の架空データ生成]
 X -->|HTTP 平文| R[Pi: 認証・検証]
 R --> D[Pillow描画 → framebuffer または mock]
```

BUSINESSとCASUALの名札送信は固定の架空データを使用し、実プロフィール・推定値を含めない。送信時刻とトークンは含まれ、HTTPは暗号化されない。HealthKit observerはOSにより遅延・集約され、リアルタイム性を保証しない。通信・保存の詳細は privacy.md。
