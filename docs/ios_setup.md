# iOSセットアップ

Xcode 27.2でプロジェクトを開き、Signing & Capabilitiesで自身のTeamと一意なBundle IDを設定する。HealthKitのCapabilityと利用権限、実機の対応を確認する。提供プロジェクトの対象設定にはiOS 26.0と27.2が混在しており、実効値は構成別に確認する。署名・実機設定を各利用者が行う。

署名なしビルド: `xcodebuild -project ConditionMonitor.xcodeproj -scheme ConditionMonitor -configuration Debug -sdk iphoneos -derivedDataPath /tmp/conditionmonitor-build CODE_SIGNING_ALLOWED=NO build`。テストはXcodeで利用可能なSimulatorを選び Product > Test、または `xcodebuild -project ConditionMonitor.xcodeproj -scheme ConditionMonitor -destination 'platform=iOS Simulator,name=<利用可能な機種>' test`。Simulatorサービスとローカルキャッシュにアクセスできる通常環境が必要。HealthKitの実データやバックグラウンド配信は実機で別途検証する。設定 →「架空データのデモ」は固定値のみを表示し、HealthKitや保存済み履歴を使用しない。現時点では実機での再検証が必要。

## ローカル署名設定

`LocalSigning.example.xcconfig` を `LocalSigning.xcconfig` にコピーし、自分のTeamとBundle IDを設定する。このファイルは公開しない。コマンドラインの実機ビルドでは `xcodebuild -project ConditionMonitor.xcodeproj -scheme ConditionMonitor -configuration Debug -destination 'generic/platform=iOS' -xcconfig LocalSigning.xcconfig build` のように明示指定する。Xcode GUIからのビルド時はSigning & Capabilitiesで自身の設定を指定する。設定変更後はローカル値をコミットしない。Bundle IDの変更は別アプリ扱いになり、既存の実機データが引き継がれない場合がある。
