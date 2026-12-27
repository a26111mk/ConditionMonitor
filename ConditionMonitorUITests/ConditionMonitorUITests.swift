import XCTest

final class ConditionMonitorUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testTabsModeSwitchingAndScreenTransitions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingSkipOnboarding"]
        app.launch()

        // 1. 画面下部の3タブ存在確認
        let conditionTab = app.tabBars.buttons["コンディション"]
        let historyTab = app.tabBars.buttons["履歴"]
        let settingsTab = app.tabBars.buttons["設定"]

        XCTAssertTrue(conditionTab.waitForExistence(timeout: 5))
        XCTAssertTrue(historyTab.exists)
        XCTAssertTrue(settingsTab.exists)

        // 2. BUSINESS モード表示と詳細画面への遷移確認
        let businessButton = app.buttons["BUSINESS"]
        let casualButton = app.buttons["CASUAL"]
        XCTAssertTrue(businessButton.exists)
        XCTAssertTrue(casualButton.exists)

        businessButton.tap()

        let fatigueCard = app.buttons["business_card_fatigue"]
        let sleepinessCard = app.buttons["business_card_sleepiness"]
        XCTAssertTrue(fatigueCard.waitForExistence(timeout: 3))
        XCTAssertTrue(sleepinessCard.exists)

        fatigueCard.tap()
        XCTAssertTrue(app.navigationBars["潜在的疲労度"].waitForExistence(timeout: 3))

        // 詳細画面から戻る
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(fatigueCard.waitForExistence(timeout: 3))

        // 眠気リスク詳細画面へ遷移確認
        sleepinessCard.tap()
        XCTAssertTrue(app.navigationBars["眠気リスク"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(sleepinessCard.waitForExistence(timeout: 3))

        // 3. CASUAL モード切り替え確認（数値カードを前面に出さずメッセージを表示）
        casualButton.tap()
        XCTAssertTrue(app.staticTexts["casual_message_text"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["business_card_fatigue"].exists)

        // BUSINESS へ戻す
        businessButton.tap()
        XCTAssertTrue(fatigueCard.waitForExistence(timeout: 3))

        // 4. 履歴タブと期間切り替え・詳細遷移確認
        historyTab.tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 3))

        app.buttons["日別"].tap()
        app.buttons["月別"].tap()
        app.buttons["週別"].tap()

        let historyRowPredicate = NSPredicate(format: "identifier BEGINSWITH 'history_row_'")
        let firstHistoryRow = app.buttons.matching(historyRowPredicate).firstMatch
        XCTAssertTrue(firstHistoryRow.waitForExistence(timeout: 3))
        firstHistoryRow.tap()
        XCTAssertTrue(app.staticTexts["日付"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 5. 設定タブと各設定サブ画面遷移確認
        settingsTab.tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 3))

        let baselineLink = app.buttons["settings_baseline_link"]
        XCTAssertTrue(baselineLink.waitForExistence(timeout: 3))
        baselineLink.tap()
        XCTAssertTrue(app.navigationBars["推定基準"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let healthKitLink = app.buttons["settings_healthkit_link"]
        XCTAssertTrue(healthKitLink.waitForExistence(timeout: 3))
        healthKitLink.tap()
        XCTAssertTrue(app.navigationBars["ヘルスケア連携"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let messageLink = app.buttons["settings_message_link"]
        XCTAssertTrue(messageLink.waitForExistence(timeout: 3))
        messageLink.tap()
        XCTAssertTrue(app.navigationBars["メッセージ設定"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // コンディションタブへ戻る
        conditionTab.tap()
        XCTAssertTrue(fatigueCard.waitForExistence(timeout: 3))
    }

    @MainActor
    func testStage2SettingsFlowsAndDataDeletion() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingSkipOnboarding"]
        app.launch()

        let settingsTab = app.tabBars.buttons["設定"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 5))
        settingsTab.tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 3))

        // 1. プロフィール登録・保存
        let profileLink = app.buttons["settings_profile_link"]
        XCTAssertTrue(profileLink.waitForExistence(timeout: 3))
        profileLink.tap()
        XCTAssertTrue(app.navigationBars["プロフィール"].waitForExistence(timeout: 3))

        let nameField = app.textFields["profile_name_field"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        if let currentValue = nameField.value as? String, !currentValue.isEmpty, currentValue != "氏名（必須）" {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: currentValue.count)
            nameField.typeText(deleteString)
        }
        nameField.typeText("テスト 花子")

        let saveButton = app.buttons["save_profile_button"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3))
        saveButton.tap()
        XCTAssertTrue(app.staticTexts["profile_saved_banner"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 2. 表示設定画面遷移確認
        let displayLink = app.buttons["settings_display_link"]
        XCTAssertTrue(displayLink.waitForExistence(timeout: 3))
        displayLink.tap()
        XCTAssertTrue(app.navigationBars["表示設定"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 3. メッセージ設定（手動選択 → 自動選択へ戻す）
        let messageLink = app.buttons["settings_message_link"]
        XCTAssertTrue(messageLink.waitForExistence(timeout: 3))
        messageLink.tap()
        XCTAssertTrue(app.navigationBars["メッセージ設定"].waitForExistence(timeout: 3))

        let manualCandidate = app.buttons["casual_candidate_msg_full_power"]
        XCTAssertTrue(manualCandidate.waitForExistence(timeout: 3))
        manualCandidate.tap()

        let resetAutoButton = app.buttons["reset_auto_message_button"]
        XCTAssertTrue(resetAutoButton.waitForExistence(timeout: 3))
        resetAutoButton.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 4. メッセージ設定から戻った後は名札リンクが画面上端に隠れるため、先に表示領域へ戻す。
        let nameTagLink = app.buttons["settings_nametag_link"]
        app.swipeDown()
        XCTAssertTrue(nameTagLink.waitForExistence(timeout: 3))
        XCTAssertTrue(nameTagLink.isHittable)
        nameTagLink.tap()
        XCTAssertTrue(app.navigationBars["電子ペーパー名札"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["nametag_preview_name"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 5. プライバシー・データ管理（確認ダイアログ → 削除実行）
        let privacyLink = app.buttons["settings_privacy_link"]
        scrollToElement(privacyLink, in: app, maxSwipes: 5)
        XCTAssertTrue(privacyLink.waitForExistence(timeout: 3))
        app.swipeUp()
        XCTAssertTrue(privacyLink.isHittable)
        privacyLink.tap()
        XCTAssertTrue(app.navigationBars["プライバシー・データ管理"].waitForExistence(timeout: 3))

        let deleteButton = app.buttons["delete_app_data_button"]
        scrollToElement(deleteButton, in: app, maxSwipes: 5)
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 3))
        app.swipeUp()
        XCTAssertTrue(deleteButton.isHittable)
        deleteButton.tap()

        let alert = app.alerts["アプリ内データを削除しますか？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["削除する"].tap()

        XCTAssertTrue(app.staticTexts["data_deleted_banner"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    @MainActor
    func testStage5OnboardingFlowProfileModeAndConditionTransition() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingResetOnboarding"]
        app.launch()

        // 1. ウェルカム画面
        XCTAssertTrue(app.staticTexts["onboarding_step_title"].waitForExistence(timeout: 5))
        let nextButton = app.buttons["onboarding_next_button"]
        XCTAssertTrue(nextButton.exists)
        nextButton.tap()

        // 2. 目的と利用上の注意
        XCTAssertTrue(app.staticTexts["医療診断ではありません"].waitForExistence(timeout: 3))
        nextButton.tap()

        // 3. プロフィール登録（未入力時はエラー、入力後に次へ）
        let nameField = app.textFields["onboarding_profile_name_field"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nextButton.tap()
        XCTAssertTrue(app.staticTexts["onboarding_profile_error"].waitForExistence(timeout: 3))

        nameField.tap()
        nameField.typeText("佐藤 一郎")
        nextButton.tap()

        // 4. HealthKit 連携説明
        XCTAssertTrue(app.staticTexts["HealthKit 連携のご案内"].waitForExistence(timeout: 3))
        nextButton.tap()

        // 5. HealthKit 読み取り許可画面（UIテストではシステム許可ダイアログを避けてスキップ導線も確認）
        let skipHealthKitButton = app.buttons["onboarding_skip_healthkit_button"]
        XCTAssertTrue(skipHealthKitButton.waitForExistence(timeout: 3))
        skipHealthKitButton.tap()

        // 6. 過去データ取得・基準値作成状況
        XCTAssertTrue(app.staticTexts["過去データ取得と基準値状況"].waitForExistence(timeout: 3))
        nextButton.tap()

        // 7. BUSINESS / CASUAL モード選択（CASUAL を選択）
        let casualOption = app.buttons["onboarding_mode_casual_button"]
        XCTAssertTrue(casualOption.waitForExistence(timeout: 3))
        casualOption.tap()
        nextButton.tap()

        // 8. 完了画面からコンディション画面へ遷移
        let finishButton = app.buttons["onboarding_finish_button"]
        XCTAssertTrue(finishButton.waitForExistence(timeout: 3))
        finishButton.tap()

        XCTAssertTrue(app.staticTexts["casual_message_text"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testStage5CasualSharePreviewCancelSettingsRerunAndNameTagDualPreview() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingSkipOnboarding"]
        app.launch()

        let conditionTab = app.tabBars.buttons["コンディション"]
        XCTAssertTrue(conditionTab.waitForExistence(timeout: 5))

        // 1. CASUAL 共有プレビュー表示 → キャンセルで内容維持
        app.buttons["CASUAL"].tap()
        let casualMessage = app.staticTexts["casual_message_text"]
        XCTAssertTrue(casualMessage.waitForExistence(timeout: 3))
        let originalMessageLabel = casualMessage.label

        let shareButton = app.buttons["casual_share_button"]
        XCTAssertTrue(shareButton.waitForExistence(timeout: 3))
        shareButton.tap()

        XCTAssertTrue(app.otherElements["casual_share_preview_card"].exists || app.images["casual_share_preview_card"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["casual_share_text_link"].waitForExistence(timeout: 3))

        let closeShareButton = app.buttons["casual_share_close_button"]
        XCTAssertTrue(closeShareButton.exists)
        closeShareButton.tap()

        XCTAssertTrue(casualMessage.waitForExistence(timeout: 3))
        XCTAssertEqual(casualMessage.label, originalMessageLabel)

        // BUSINESS へ切替
        app.buttons["BUSINESS"].tap()
        XCTAssertTrue(app.buttons["business_card_fatigue"].waitForExistence(timeout: 3))

        // 2. 設定 → 電子ペーパー名札（2モードプレビュー＆送信前確認）
        app.tabBars.buttons["設定"].tap()
        let nameTagLink = app.buttons["settings_nametag_link"]
        XCTAssertTrue(nameTagLink.waitForExistence(timeout: 3))
        nameTagLink.tap()

        XCTAssertTrue(app.staticTexts["nametag_preview_name"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["nametag_comparison_preview_name"].waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.otherElements["nametag_comparison_preview_casual"].exists ||
            app.staticTexts["nametag_comparison_preview_casual"].exists ||
            app.otherElements["nametag_comparison_preview_business"].exists ||
            app.staticTexts["nametag_comparison_preview_business"].exists
        )

        let reviewButton = app.buttons["nametag_review_send_button"]
        scrollToElement(reviewButton, in: app)
        XCTAssertTrue(reviewButton.waitForExistence(timeout: 3))
        reviewButton.tap()
        XCTAssertTrue(app.navigationBars["名札送信内容の確認"].waitForExistence(timeout: 3))
        app.buttons["nametag_presend_close_button"].tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 3. 設定画面からのオンボーディング再確認
        let rerunButton = app.buttons["settings_rerun_onboarding_button"]
        scrollToElement(rerunButton, in: app)
        XCTAssertTrue(rerunButton.waitForExistence(timeout: 3))
        rerunButton.tap()
        XCTAssertTrue(app.staticTexts["onboarding_step_title"].waitForExistence(timeout: 3))
        app.buttons["onboarding_close_rerun_button"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testStage8WiFiPortValidationAndThreeTabNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingSkipOnboarding"]
        app.launch()

        // 1. 3タブの独立した NavigationStack 確認（コンディション詳細へ遷移後に別タブへ移動しても状態保持）
        let conditionTab = app.tabBars.buttons["コンディション"]
        let historyTab = app.tabBars.buttons["履歴"]
        let settingsTab = app.tabBars.buttons["設定"]

        XCTAssertTrue(conditionTab.waitForExistence(timeout: 5))
        app.buttons["BUSINESS"].tap()
        let fatigueCard = app.buttons["business_card_fatigue"]
        XCTAssertTrue(fatigueCard.waitForExistence(timeout: 3))
        fatigueCard.tap()
        XCTAssertTrue(app.navigationBars["潜在的疲労度"].waitForExistence(timeout: 3))

        historyTab.tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 3))

        settingsTab.tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 3))

        // 2. 電子ペーパー名札設定でポート番号の入力検証が即時表示され、不正値のまま通信しないこと
        let nameTagLink = app.buttons["settings_nametag_link"]
        XCTAssertTrue(nameTagLink.waitForExistence(timeout: 3))
        nameTagLink.tap()
        XCTAssertTrue(app.navigationBars["電子ペーパー名札"].waitForExistence(timeout: 3))

        let portField = app.textFields["nametag_wifi_port_field"]
        scrollToElement(portField, in: app, maxSwipes: 5)
        XCTAssertTrue(portField.waitForExistence(timeout: 3))
        // 下端のタブバーと入力欄が重ならない位置まで移動してからフォーカスする。
        app.swipeUp()
        XCTAssertTrue(portField.isHittable)
        portField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        if let currentValue = portField.value as? String, !currentValue.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: currentValue.count)
            portField.typeText(deleteString)
        }
        portField.typeText("99999")

        let portError = app.staticTexts["nametag_wifi_port_error"]
        XCTAssertTrue(portError.waitForExistence(timeout: 3))

        let testButton = app.buttons["nametag_wifi_test_button"]
        scrollToElement(testButton, in: app, maxSwipes: 5)
        XCTAssertTrue(testButton.waitForExistence(timeout: 3))
        testButton.tap()

        let testResult = app.staticTexts["nametag_wifi_test_result"]
        XCTAssertTrue(testResult.waitForExistence(timeout: 3))
        XCTAssertTrue(testResult.label.contains("1〜65535"))

        // キーボードを閉じて設定画面へ戻る
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 3))

        // 3. コンディションタブに戻った際、独立した NavigationStack により詳細画面が維持されていること
        XCTAssertTrue(conditionTab.waitForExistence(timeout: 3))
        conditionTab.tap()
        XCTAssertTrue(app.navigationBars["潜在的疲労度"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testStage11RecentTrendBusinessCasualAndHistoryDisplay() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingSkipOnboarding"]
        app.launch()

        let conditionTab = app.tabBars.buttons["コンディション"]
        let historyTab = app.tabBars.buttons["履歴"]
        XCTAssertTrue(conditionTab.waitForExistence(timeout: 5))

        // 1. BUSINESS画面：最近の傾向と判定不能時表示の確認
        let businessButton = app.buttons["BUSINESS"]
        let casualButton = app.buttons["CASUAL"]
        XCTAssertTrue(businessButton.waitForExistence(timeout: 3))
        businessButton.tap()

        let businessTrendCard = app.otherElements["recent_trend_business_card"]
        scrollToElement(businessTrendCard, in: app, maxSwipes: 4)
        XCTAssertTrue(businessTrendCard.waitForExistence(timeout: 3))

        let businessIcon = app.staticTexts["recent_trend_business_icon"]
        let businessLabel = app.staticTexts["recent_trend_business_label"]
        let businessSupplement = app.staticTexts["recent_trend_business_supplement"]
        XCTAssertTrue(businessIcon.waitForExistence(timeout: 3))
        XCTAssertTrue(businessLabel.exists)
        XCTAssertTrue(businessSupplement.exists)
        XCTAssertEqual(businessIcon.label, "—")
        XCTAssertEqual(businessLabel.label, "判定できません")
        XCTAssertEqual(businessSupplement.label, "データ不足のため判定できません")

        // 疲労度詳細画面でも最近の傾向セクションが表示されること
        let fatigueCard = app.buttons["business_card_fatigue"]
        if !fatigueCard.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(fatigueCard.waitForExistence(timeout: 3))
        fatigueCard.tap()
        XCTAssertTrue(app.navigationBars["潜在的疲労度"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["metric_detail_recent_trend_section"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 2. CASUAL画面：対応する文章が表示され、健康数値が表示されないこと
        XCTAssertTrue(casualButton.waitForExistence(timeout: 3))
        casualButton.tap()

        let casualMessage = app.staticTexts["casual_message_text"]
        XCTAssertTrue(casualMessage.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["business_card_fatigue"].exists)
        XCTAssertFalse(app.otherElements["recent_trend_business_card"].exists)

        let casualTrendCard = app.otherElements["recent_trend_casual_card"]
        scrollToElement(casualTrendCard, in: app, maxSwipes: 4)
        XCTAssertTrue(casualTrendCard.waitForExistence(timeout: 3))
        let casualTrendLabel = app.staticTexts["recent_trend_casual_label"]
        XCTAssertTrue(casualTrendLabel.waitForExistence(timeout: 3))
        XCTAssertEqual(casualTrendLabel.label, "データ不足のため判定できません")
        XCTAssertNil(casualMessage.label.rangeOfCharacter(from: .decimalDigits))
        XCTAssertNil(casualTrendLabel.label.rangeOfCharacter(from: .decimalDigits))

        // 3. 履歴画面：最近の傾向が表示されること
        historyTab.tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 3))
        let historyTrendCard = app.otherElements["history_recent_trend_card"]
        XCTAssertTrue(historyTrendCard.waitForExistence(timeout: 3))
        let historyTrendLabel = app.staticTexts["history_recent_trend_label"]
        XCTAssertTrue(historyTrendLabel.waitForExistence(timeout: 3))
        XCTAssertTrue(historyTrendLabel.label.contains("判定できません"))

        // 4. コンディションタブへ戻り BUSINESS / CASUAL 切替後も表示内容が整合すること
        conditionTab.tap()
        XCTAssertTrue(casualButton.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["recent_trend_casual_label"].waitForExistence(timeout: 3))
        businessButton.tap()
        XCTAssertTrue(app.staticTexts["recent_trend_business_label"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["recent_trend_business_label"].label, "判定できません")
    }

    @MainActor
    private func scrollToElement(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 3) {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable {
                return
            }
            app.swipeUp()
        }
    }
}
