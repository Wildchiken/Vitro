import UIKit
import XCTest

final class DeepSeekChatUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchApp(extraArgs: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-previewMode", "-previewLocale", "zh-CN"] + extraArgs
        app.launch()
        return app
    }

    func testChatLaunchTogglesAndNewChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer smoke test")
        let app = launchApp(extraArgs: ["-previewTheme", "light"])

        let newChatButton = app.buttons["chat.newChatButton"]
        XCTAssertTrue(newChatButton.waitForExistence(timeout: 6))

        let modelMenu = app.buttons["chat.modelMenu"]
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 3))

        let composer = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(composer.waitForExistence(timeout: 3))

        let thinkingTag = app.buttons["composer.tag.thinking"]
        XCTAssertFalse(thinkingTag.exists)

        let plusMenu = app.buttons["composer.plusMenu"]
        XCTAssertTrue(plusMenu.exists)
        plusMenu.tap()

        let deepThinkOption = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "深度思考")).firstMatch
        XCTAssertTrue(deepThinkOption.waitForExistence(timeout: 3))
        deepThinkOption.tap()
        XCTAssertTrue(thinkingTag.waitForExistence(timeout: 3))

        thinkingTag.tap()
        let tagGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: thinkingTag
        )
        XCTAssertEqual(XCTWaiter.wait(for: [tagGone], timeout: 3), .completed)

        plusMenu.tap()
        let searchOption = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "智能搜索")).firstMatch
        XCTAssertTrue(searchOption.waitForExistence(timeout: 3))
        searchOption.tap()
        XCTAssertTrue(app.buttons["composer.tag.search"].waitForExistence(timeout: 3))

        newChatButton.tap()
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 4))
        let exampleCard = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "用通俗的语言解释量子纠缠")).firstMatch
        XCTAssertTrue(exampleCard.waitForExistence(timeout: 4))
    }

    func testDrawerFullTextSearchAndSelect() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone push drawer search test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewOpenDrawer", "-previewSearchQuery", "质能"])

        let header = app.staticTexts["搜索结果 (1)"]
        XCTAssertTrue(header.waitForExistence(timeout: 6))

        let matchedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "质能等价")).firstMatch
        XCTAssertTrue(matchedRow.waitForExistence(timeout: 4))
        matchedRow.tap()

        let newChatButton = app.buttons["chat.newChatButton"]
        XCTAssertTrue(newChatButton.waitForExistence(timeout: 4))
    }

    func testSettingsNavigationAndSystemPrompt() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone Settings test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewOpenSettings"])

        let settingsNav = app.navigationBars["设置"]
        XCTAssertTrue(settingsNav.waitForExistence(timeout: 6))

        // First level shows all 5 iOS Settings categories cleanly.
        XCTAssertTrue(app.buttons["settings.category.general"].waitForExistence(timeout: 3))
        let modelCategory = app.buttons["settings.category.modelAndChat"]
        XCTAssertTrue(modelCategory.exists)
        XCTAssertTrue(app.buttons["settings.category.accountAndAPI"].exists)
        XCTAssertTrue(app.buttons["settings.category.dataAndPrivacy"].exists)
        XCTAssertTrue(app.buttons["settings.category.about"].exists)

        // Second level -> Model & Chat -> System Prompt
        modelCategory.tap()
        let modelChatNav = app.navigationBars["模型与对话"]
        XCTAssertTrue(modelChatNav.waitForExistence(timeout: 4))

        let systemPromptRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "系统提示词")).firstMatch
        XCTAssertTrue(systemPromptRow.waitForExistence(timeout: 4))
        systemPromptRow.tap()

        XCTAssertTrue(app.navigationBars["系统提示词"].waitForExistence(timeout: 4))
        let concisePreset = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "简洁直达")).firstMatch
        XCTAssertTrue(concisePreset.waitForExistence(timeout: 3))
        concisePreset.tap()

        app.navigationBars["系统提示词"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(modelChatNav.waitForExistence(timeout: 4))
        modelChatNav.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(settingsNav.waitForExistence(timeout: 4))

        let doneButton = settingsNav.buttons["完成"]
        XCTAssertTrue(doneButton.exists)
        doneButton.tap()

        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: settingsNav
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 4), .completed)
    }

    func testOnboardingDismissFlow() {
        let app = launchApp(extraArgs: ["-previewOnboarding", "-previewWelcome"])

        let welcomeTitle = app.staticTexts["欢迎使用 Vitro"]
        XCTAssertTrue(welcomeTitle.waitForExistence(timeout: 6))

        let laterButton = app.buttons["onboarding.laterButton"]
        XCTAssertTrue(laterButton.exists)
        laterButton.tap()

        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: welcomeTitle
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 4), .completed)

        let missingKeyPrompt = app.staticTexts["添加 API Key 开始对话"]
        XCTAssertTrue(missingKeyPrompt.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["composer.configureKeyButton"].exists)
        XCTAssertFalse(app.buttons["composer.plusMenu"].exists)
    }

    func testLegacyThinkingSessionAndReplyMoreMenus() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone reply action menu test")
        let legacyApp = launchApp(extraArgs: ["-previewTheme", "light", "-previewSessionIndex", "3"])

        let thinkingTag = legacyApp.buttons["composer.tag.thinking"]
        let searchTag = legacyApp.buttons["composer.tag.search"]
        XCTAssertTrue(thinkingTag.waitForExistence(timeout: 6))
        XCTAssertTrue(searchTag.waitForExistence(timeout: 4))

        let legacyMore = legacyApp.buttons["assistant.moreMenu.legacy-a1"]
        XCTAssertTrue(legacyMore.waitForExistence(timeout: 4))
        legacyMore.tap()
        XCTAssertTrue(legacyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "复制整条回复")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(legacyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "重新生成")).firstMatch.exists)
        legacyApp.terminate()

        let historyApp = launchApp(extraArgs: ["-previewTheme", "light", "-previewSessionIndex", "1"])
        let historicalMore = historyApp.buttons["assistant.moreMenu.p2-a1"]
        XCTAssertTrue(historicalMore.waitForExistence(timeout: 6))
        historicalMore.tap()
        XCTAssertTrue(historyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "复制整条回复")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(historyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "重新生成")).firstMatch.exists)
    }

    func testIPhoneFullCanvasSwipeDrawerAndCodeBlockPriority() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone full-canvas drawer swipe test")
        let app = launchApp(extraArgs: ["-previewTheme", "light"])
        let codeScroll = app.scrollViews["codeBlock.horizontalScroll"].firstMatch
        XCTAssertTrue(codeScroll.waitForExistence(timeout: 6))

        let window = app.windows.firstMatch
        let windowFrame = window.frame
        let codeFrame = codeScroll.frame
        let codeY = min(0.82, max(0.15, (codeFrame.midY - windowFrame.minY) / max(1, windowFrame.height)))

        let scrollLeftStart = window.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: codeY))
        let scrollLeftEnd = window.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: codeY))
        scrollLeftStart.press(forDuration: 0.05, thenDragTo: scrollLeftEnd)

        let codeStart = window.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: codeY))
        let codeEnd = window.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: codeY))
        codeStart.press(forDuration: 0.05, thenDragTo: codeEnd)

        let settingsBtn = app.buttons["sidebar.settingsButton"]
        XCTAssertFalse(settingsBtn.isHittable)

        let canvasStart = window.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.24))
        let canvasEnd = window.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.24))
        canvasStart.press(forDuration: 0.05, thenDragTo: canvasEnd)

        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(settingsBtn.isHittable)
        XCTAssertTrue(app.buttons["sidebar.newChatButton"].isHittable)
    }

    func testAX3WelcomeLayoutNoTruncation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone AX3 welcome layout test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewWelcome", "-previewContentSize", "AX3"])

        let modelMenu = app.buttons["chat.modelMenu"]
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Flash"].exists, "AX3 welcome nav title should display short model name 'Flash'")

        let cardKeys = ["examplePrompt1", "examplePrompt2", "examplePrompt3", "examplePrompt4"]
        var previousKey: String?
        for key in cardKeys {
            let card = app.buttons["welcome.exampleCard.\(key)"]
            for _ in 0..<2 where !card.exists || !card.isHittable {
                app.scrollViews.firstMatch.swipeUp()
            }
            XCTAssertTrue(card.waitForExistence(timeout: 3))
            if let previousKey {
                let prev = app.buttons["welcome.exampleCard.\(previousKey)"]
                XCTAssertGreaterThan(card.frame.minY, prev.frame.minY, "AX3 example cards must stack in a single vertical column")
            }
            previousKey = key
        }

        let caveat = app.staticTexts["内容由 AI 生成，请仔细甄别"]
        for _ in 0..<2 where !caveat.exists || !caveat.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(caveat.waitForExistence(timeout: 3))
    }

    func testIPadMultiWindowIsolation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad multi-window test")
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp(extraArgs: ["-previewTheme", "light"])

        // 1. Open Session 1 ("Liquid Glass 层级规范与限流测试") in a brand-new iPad window via context menu.
        let targetRow = app.staticTexts["Liquid Glass 层级规范与限流测试"].firstMatch
        XCTAssertTrue(targetRow.waitForExistence(timeout: 8))
        targetRow.press(forDuration: 1.0)

        let openNewWinItem = app.buttons["在新窗口中打开"]
        XCTAssertTrue(openNewWinItem.waitForExistence(timeout: 4))
        openNewWinItem.tap()

        // Wait until both windows exist side-by-side or stacked in app.windows
        let twoWindows = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "windows.count >= 2"),
            object: app
        )
        XCTAssertEqual(XCTWaiter.wait(for: [twoWindows], timeout: 6), .completed)

        let win1 = app.windows.element(boundBy: 0)
        let win2 = app.windows.element(boundBy: 1)

        // Identify front window ("Liquid Glass 层级规范与限流测试") vs background window ("质能等价与 Swift Actor 缓存设计") via navigation bar modelMenu.
        let win1Menu = win1.buttons["chat.modelMenu"].firstMatch
        let win2Menu = win2.buttons["chat.modelMenu"].firstMatch
        XCTAssertTrue(win1Menu.waitForExistence(timeout: 5))
        XCTAssertTrue(win2Menu.waitForExistence(timeout: 5))

        let frontIsWin1 = win1Menu.label.contains("Liquid Glass")
        let frontWindow = frontIsWin1 ? win1 : win2
        let otherWindow = frontIsWin1 ? win2 : win1
        let frontMenu = frontWindow.buttons["chat.modelMenu"].firstMatch
        let otherMenu = otherWindow.buttons["chat.modelMenu"].firstMatch

        XCTAssertTrue(frontMenu.label.contains("Liquid Glass"))
        XCTAssertTrue(otherMenu.label.contains("质能等价"))

        // 2. Switch conversation inside front window -> background window must stay on "质能等价..."
        let tokyoRow = frontWindow.staticTexts["东京与京都五日行程规划"].firstMatch
        XCTAssertTrue(tokyoRow.waitForExistence(timeout: 4))
        tokyoRow.tap()
        let switchedToTokyo = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "东京与京都"),
            object: frontMenu
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switchedToTokyo], timeout: 5), .completed)
        XCTAssertTrue(otherMenu.label.contains("质能等价"))

        // 3. Open Settings in front window -> only ONE Settings sheet appears, other window unaffected
        let settingsBtn = frontWindow.buttons["sidebar.settingsButton"].firstMatch
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 4))
        settingsBtn.tap()
        let settingsNav = app.navigationBars["设置"]
        XCTAssertTrue(settingsNav.waitForExistence(timeout: 4))
        XCTAssertEqual(app.navigationBars.matching(identifier: "设置").count, 1)
        XCTAssertFalse(otherWindow.navigationBars["设置"].exists)
        XCTAssertTrue(otherMenu.label.contains("质能等价"))
        settingsNav.buttons["完成"].tap()

        let settingsDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: settingsNav
        )
        XCTAssertEqual(XCTWaiter.wait(for: [settingsDismissed], timeout: 4), .completed)

        // 4. Trigger Copy Toast inside front window -> appears only ONCE (inside front window, not other window)
        let moreBtn = frontWindow.buttons["assistant.moreMenu.p3-a1"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 4))
        moreBtn.tap()
        let copyItem = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "复制整条回复")).firstMatch
        XCTAssertTrue(copyItem.waitForExistence(timeout: 3))
        copyItem.tap()
        let copiedToastQuery = app.staticTexts.matching(NSPredicate(format: "label == %@", "已复制"))
        XCTAssertTrue(copiedToastQuery.firstMatch.exists || copiedToastQuery.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(copiedToastQuery.count, 1)
        XCTAssertEqual(otherWindow.staticTexts.matching(NSPredicate(format: "label == %@", "已复制")).count, 0)

        // 5. Delete confirmation + undo toast inside front window via toolbar menu -> only ONE dialog & toast, other window untouched
        let chatMoreBtn = frontWindow.buttons["chat.moreMenu"].firstMatch
        XCTAssertTrue(chatMoreBtn.waitForExistence(timeout: 4))
        chatMoreBtn.tap()
        let deleteMenuBtn = app.buttons["删除"].firstMatch
        XCTAssertTrue(deleteMenuBtn.waitForExistence(timeout: 4))
        deleteMenuBtn.tap()

        let dialogTitleQuery = app.staticTexts.matching(NSPredicate(format: "label == %@", "永久删除对话"))
        XCTAssertTrue(dialogTitleQuery.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(dialogTitleQuery.count, 1)

        let confirmDeleteBtn = app.buttons["删除"].firstMatch
        XCTAssertTrue(confirmDeleteBtn.waitForExistence(timeout: 4))
        confirmDeleteBtn.tap()

        let deletedToastQuery = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已删除对话"))
        XCTAssertTrue(deletedToastQuery.firstMatch.exists || deletedToastQuery.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(deletedToastQuery.count, 1)
        XCTAssertEqual(otherWindow.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已删除对话")).count, 0)
        XCTAssertTrue(otherMenu.label.contains("质能等价"))
    }
}
