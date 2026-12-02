import Darwin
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

        let newChatButton = chatNewChat(app)
        if !newChatButton.waitForExistence(timeout: 6) {
            XCTFail("Chat new-chat button not found. App tree:\n\(app.debugDescription)")
        }

        // The top bar is the system title (with a title menu for the model), not a custom model button.
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 3))

        let composer = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(composer.waitForExistence(timeout: 3))

        // DeepThink / Search are always-visible chips; tapping toggles their selected state.
        let thinkingChip = chip(app, "composer.chip.thinking")
        let searchChip = chip(app, "composer.chip.search")
        XCTAssertTrue(thinkingChip.waitForExistence(timeout: 3))
        XCTAssertTrue(searchChip.exists)
        XCTAssertTrue(waitForSelected(thinkingChip, false))
        XCTAssertTrue(waitForSelected(searchChip, false))
        XCTAssertTrue(app.buttons["composer.plusMenu"].exists)

        thinkingChip.tap()
        XCTAssertTrue(waitForSelected(thinkingChip, true))
        thinkingChip.tap()
        XCTAssertTrue(waitForSelected(thinkingChip, false))
        searchChip.tap()
        XCTAssertTrue(waitForSelected(searchChip, true))

        // Long-press DeepThink offers the thinking-effort picker.
        thinkingChip.press(forDuration: 1.0)
        let maxEffort = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "最高")).firstMatch
        XCTAssertTrue(maxEffort.waitForExistence(timeout: 3))
        maxEffort.tap()

        newChatButton.tap()
        XCTAssertTrue(app.navigationBars["新对话"].waitForExistence(timeout: 4), "New chat shows its own title")
        XCTAssertTrue(app.staticTexts["welcome.greeting"].waitForExistence(timeout: 4))
        XCTAssertTrue(chip(app, "composer.chip.thinking").exists, "Welcome keeps the same composer card as the chat")
    }

    /// A chat top-bar button. With the system title menu, SwiftUI hands the top-bar items to UIKit as bar
    /// button items, which keep their label but not the SwiftUI identifier, so match either.
    private func topBarButton(_ root: XCUIElement, id: String, label: String) -> XCUIElement {
        root.navigationBars.buttons
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", id, label)).firstMatch
    }

    private func chatNewChat(_ root: XCUIElement) -> XCUIElement {
        topBarButton(root, id: "chat.newChatButton", label: "开启新对话")
    }

    /// True when `window`'s navigation bar is titled with a chat containing `title`.
    private func shows(_ window: XCUIElement, _ title: String) -> Bool {
        window.navigationBars.matching(NSPredicate(format: "identifier CONTAINS %@", title)).firstMatch.waitForExistence(timeout: 3)
    }

    private func waitForHittable(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// DeepThink / Search chips are system toggles (button style); match them by identifier whatever the
    /// element type, and read "on" from either the selected trait or the toggle value.
    private func chip(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func waitForSelected(_ element: XCUIElement, _ selected: Bool, timeout: TimeInterval = 6) -> Bool {
        let on = "(isSelected == true OR value == '1' OR value == 1)"
        let predicate = NSPredicate(format: selected ? on : "NOT \(on)")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @discardableResult
    private func waitForValue(of element: XCUIElement, containing text: String, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", text),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    func testConversationListSearchAndSelect() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone conversation list search test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewOpenDrawer", "-previewSearchQuery", "质能"])

        let header = app.staticTexts["搜索结果 (1)"]
        XCTAssertTrue(header.waitForExistence(timeout: 6))
        // Native list page: system search field. The bottom buttons are put away while searching, because the
        // keyboard showed them through.
        XCTAssertTrue(app.searchFields.firstMatch.exists)
        XCTAssertFalse(app.buttons["sidebar.settingsButton"].exists)
        XCTAssertFalse(app.buttons["sidebar.newChatButton"].exists)

        let matchedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "质能等价")).firstMatch
        XCTAssertTrue(matchedRow.waitForExistence(timeout: 4))
        matchedRow.tap()

        // Selecting a result pushes the chat.
        XCTAssertTrue(chatNewChat(app).waitForExistence(timeout: 4))
    }

    func testSettingsNavigationAndSystemPrompt() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone Settings test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewOpenSettings"])

        let settingsNav = app.navigationBars["设置"]
        XCTAssertTrue(settingsNav.waitForExistence(timeout: 6))

        // Root is grouped by purpose: 对话 / 显示 / 账户与数据, then 关于.
        let modelCategory = app.buttons["settings.category.modelAndChat"]
        XCTAssertTrue(modelCategory.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["对话"].exists)
        XCTAssertTrue(app.staticTexts["显示"].exists)
        XCTAssertTrue(app.buttons["settings.themePicker"].exists, "Appearance is a menu picker row")
        XCTAssertTrue(app.buttons["settings.category.general"].exists)
        XCTAssertTrue(app.buttons["settings.category.accountAndAPI"].exists)
        XCTAssertTrue(app.buttons["settings.category.dataAndPrivacy"].exists)
        XCTAssertTrue(app.buttons["settings.category.about"].exists)

        // Default model pushes a model-only list.
        modelCategory.tap()
        let modelNav = app.navigationBars["默认模型"]
        XCTAssertTrue(modelNav.waitForExistence(timeout: 4))
        modelNav.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(settingsNav.waitForExistence(timeout: 4))

        // System prompt is a first-level row in 对话.
        let systemPromptRow = app.buttons["settings.root.systemPrompt"]
        XCTAssertTrue(systemPromptRow.waitForExistence(timeout: 4))
        systemPromptRow.tap()

        XCTAssertTrue(app.navigationBars["系统提示词"].waitForExistence(timeout: 4))
        let concisePreset = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "简洁直达")).firstMatch
        XCTAssertTrue(concisePreset.waitForExistence(timeout: 3))
        concisePreset.tap()

        app.navigationBars["系统提示词"].buttons.element(boundBy: 0).tap()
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

        // System form sheet: Later is in the navigation bar, Verify is the filled button along the bottom edge.
        let laterButton = app.navigationBars.buttons["onboarding.laterButton"]
        XCTAssertTrue(laterButton.exists)
        let continueButton = app.buttons["onboarding.continueButton"]
        XCTAssertTrue(continueButton.exists)
        XCTAssertTrue(continueButton.isEnabled, "Verify never greys out: without a key it points to the field")
        // Without a key it does not verify or leave; it puts the cursor in the key field.
        continueButton.tap()
        let keyField = app.secureTextFields.firstMatch
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: keyField)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 4), .completed, "Tapping Verify without a key focuses the key field")
        XCTAssertTrue(welcomeTitle.exists, "The sheet stays")
        laterButton.tap()

        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: welcomeTitle
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 4), .completed)

        let missingKeyPrompt = app.staticTexts["需要 API Key 才能开始对话"]
        XCTAssertTrue(missingKeyPrompt.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["composer.configureKeyButton"].exists)
        XCTAssertFalse(app.buttons["composer.plusMenu"].exists)
    }

    // MARK: - Long-press menu

    /// Long-pressing a reply selects a word and shows the menu bar; only its first page is visible until ">" is
    /// tapped. The long image used to sit behind that arrow. It now rides on the first page, and tapping it starts
    /// picking messages with this one ticked.
    func testLongPressMenuOffersLongImageOnFirstPage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone long-press menu test")
        let app = launchApp(extraArgs: ["-previewTheme", "light"])
        let paragraph = app.textViews
            .matching(NSPredicate(format: "value CONTAINS %@", "下面是线程安全的异步缓存示例")).firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 8))
        // On the first line's text: pressed at the element's centre it can land in the empty space after the last line.
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2)).press(forDuration: 1.0)

        let longImage = app.menuItems["生成长图…"]
        XCTAssertTrue(longImage.waitForExistence(timeout: 4), "The long image is on the menu bar's first page")
        longImage.tap()

        let create = app.buttons["selection.createImage"]
        XCTAssertTrue(create.waitForExistence(timeout: 4), "Picking messages starts")
        XCTAssertTrue(create.label.contains("1"), "This reply is the one ticked: \(create.label)")
        app.buttons["selection.cancel"].tap()
    }

    /// Your own message keeps Copy and Edit on the menu bar's first page.
    func testLongPressMenuOnYourMessageKeepsEditOnFirstPage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone long-press menu test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewSessionIndex", "1"])
        let message = app.textViews
            .matching(NSPredicate(format: "value CONTAINS %@", "帮我检查刚才那段请求的响应状态")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        message.press(forDuration: 1.0)
        XCTAssertTrue(app.menuItems["复制整条消息"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.menuItems["编辑消息"].exists, "Edit stays on the first page")
    }

    // MARK: - Paste attachments

    /// Mixed clipboard (seeded by the app via `-previewPasteboard mixed`): HEIC/TIFF must arrive as JPEG/PNG,
    /// a PDF as-is, plain text must not become a file, and an undecodable "PNG" is reported without blocking
    /// the valid items.
    func testPasteMixedClipboardAttachments() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer paste test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewPasteboard", "mixed"])
        XCTAssertTrue(app.buttons["composer.plusMenu"].waitForExistence(timeout: 6))

        pasteFromPlusMenu(app)

        let skippedNotice = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "跳过")).firstMatch
        XCTAssertTrue(skippedNotice.waitForExistence(timeout: 4), "The unreadable item must be reported")

        let attachments = app.descendants(matching: .any).matching(identifier: "composer.attachment")
        let arrived = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= 2"), object: attachments)
        XCTAssertEqual(XCTWaiter.wait(for: [arrived], timeout: 10), .completed,
                       "TIFF and PDF (plus HEIC when available) must be attached, got \(attachments.count)")
        let labels = attachments.allElementsBoundByIndex.map { $0.label.lowercased() }
        XCTAssertLessThanOrEqual(labels.count, 3, "Plain text and the broken PNG must not be attached: \(labels)")
        XCTAssertFalse(labels.contains { $0.contains(".heic") || $0.contains(".tif") },
                       "HEIC / TIFF must be converted before upload: \(labels)")
        XCTAssertTrue(labels.contains { $0.contains(".pdf") }, "PDF must be attached: \(labels)")
    }

    /// A copied web link or plain text is not an attachment: pasting explains that and adds nothing.
    func testPasteTextOnlyClipboardAddsNothing() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer paste test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewPasteboard", "link"])
        XCTAssertTrue(app.buttons["composer.plusMenu"].waitForExistence(timeout: 6))

        pasteFromPlusMenu(app)

        XCTAssertTrue(app.staticTexts["剪贴板里没有可添加的图片或文件"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "composer.attachment").count, 0)
    }

    /// The system Paste in the text field's edit menu takes images and files, like ⌘V.
    func testLongPressPasteAttachesImagesInComposer() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer paste test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewPasteboard", "mixed"])
        let field = app.textViews["composer.textField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.press(forDuration: 1.0)
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.menuItems["粘贴"]
        XCTAssertTrue(paste.waitForExistence(timeout: 3), "Edit menu must offer Paste for an image clipboard")
        paste.tap()

        let attachments = app.descendants(matching: .any).matching(identifier: "composer.attachment")
        let arrived = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= 2"), object: attachments)
        XCTAssertEqual(XCTWaiter.wait(for: [arrived], timeout: 10), .completed)
        XCTAssertEqual(field.value as? String ?? "", "", "Images must not paste as text into the field")
        let labels = attachments.allElementsBoundByIndex.map { $0.label }
        XCTAssertTrue(labels.allSatisfy { $0.hasPrefix("Pasted_") }, "Unnamed pastes get readable names: \(labels)")
    }

    /// Goes back to the conversation list and opens the same chat again.
    private func reopenChat(_ app: XCUIApplication) {
        let title = app.navigationBars.firstMatch.identifier
        app.navigationBars.buttons
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "BackButton", "对话")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["对话"].waitForExistence(timeout: 4))
        let row = app.staticTexts[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "The open chat is listed under its title: \(title)")
        row.tap()
    }

    /// Dark mode: the title bar stays the page's own black. A forced bar background once drew a grey slab there
    /// on iOS 26 (iOS 27 did not show it, so run this on 26 as well: see `scripts/uitest.sh`, `SIM_RUNTIME`).
    func testDarkTitleBarIsPageColor() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone title bar test")
        let app = launchApp(extraArgs: ["-previewTheme", "dark"])
        XCTAssertTrue(chatNewChat(app).waitForExistence(timeout: 6))
        reopenChat(app) // pushed from the list, as in the report
        XCTAssertTrue(chatNewChat(app).waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1.5)
        let bar = app.navigationBars.firstMatch.frame
        let window = app.windows.firstMatch.frame
        let image = app.screenshot().image
        // Buttons and the title cover some points; a clean bar still leaves several black ones.
        let darkest = stride(from: 0.08, through: 0.92, by: 0.07)
            .map { brightness(of: image, at: CGPoint(x: window.width * $0, y: bar.minY + 2)) }
            .min() ?? 1
        XCTAssertLessThan(darkest, 0.03, "The title bar is not the page colour (brightness \(darkest))")
    }

    private func brightness(of image: UIImage, at point: CGPoint) -> CGFloat {
        guard let cgImage = image.cgImage,
              let crop = cgImage.cropping(to: CGRect(x: Int(point.x * image.scale), y: Int(point.y * image.scale), width: 1, height: 1)),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data
        else { return 1 }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = data.assumingMemoryBound(to: UInt8.self)
        return (CGFloat(pixel[0]) + CGFloat(pixel[1]) + CGFloat(pixel[2])) / (3 * 255)
    }

    /// Leaving a chat with the keyboard up must not bring the keyboard back with the next chat.
    func testLeavingAChatDropsTheKeyboard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer focus test")
        let app = launchApp(extraArgs: ["-previewTheme", "light"])
        let field = app.textViews["composer.textField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 4), .completed)
        reopenChat(app)
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertNotEqual(field.value(forKey: "hasKeyboardFocus") as? Bool, true, "The reopened chat starts without keyboard")
    }

    /// New Chat while typing must not leave a focus request behind that the next opened chat picks up.
    func testNewChatWhileTypingDoesNotFollowToAnotherChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer focus test")
        let app = launchApp(extraArgs: ["-previewTheme", "light"])
        let field = app.textViews["composer.textField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        let title = app.navigationBars.firstMatch.identifier
        field.tap()
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 4), .completed)
        chatNewChat(app).tap()
        XCTAssertTrue(app.staticTexts["welcome.greeting"].waitForExistence(timeout: 4))
        app.navigationBars.buttons
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "BackButton", "对话")).firstMatch.tap()
        let row = app.staticTexts[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        row.tap()
        XCTAssertTrue(chatNewChat(app).waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertNotEqual(field.value(forKey: "hasKeyboardFocus") as? Bool, true, "The opened chat starts without keyboard")
    }

    /// Starting a new chat puts the cursor in the composer right away, and it stays there. Going back to the
    /// list and reopening a chat first matters: that once left stale composers that took the keyboard away.
    func testNewChatFocusesComposer() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer focus test")
        let app = launchApp(extraArgs: ["-previewTheme", "light"])
        XCTAssertTrue(chatNewChat(app).waitForExistence(timeout: 6))
        reopenChat(app)

        let newChat = chatNewChat(app)
        XCTAssertTrue(newChat.waitForExistence(timeout: 6))
        newChat.tap()
        // Keyboard focus rather than `app.keyboards`: with a hardware keyboard attached no software keyboard shows.
        let field = app.textViews["composer.textField"]
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 4), .completed, "Composer must be focused for a new chat")
        XCTAssertEqual(app.textViews.matching(identifier: "composer.textField").count, 1, "One composer, not stale copies")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(field.value(forKey: "hasKeyboardFocus") as? Bool, true, "Focus must stay in the composer")
    }

    private func pasteFromPlusMenu(_ app: XCUIApplication) {
        app.buttons["composer.plusMenu"].tap()
        let paste = app.buttons["从剪贴板粘贴"]
        XCTAssertTrue(paste.waitForExistence(timeout: 3), "The paste entry is always listed")
        paste.tap()
    }

    func testLegacyThinkingSessionAndReplyMoreMenus() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone reply action menu test")
        let legacyApp = launchApp(extraArgs: ["-previewTheme", "light", "-previewSessionIndex", "3"])

        let thinkingChip = chip(legacyApp, "composer.chip.thinking")
        let searchChip = chip(legacyApp, "composer.chip.search")
        XCTAssertTrue(thinkingChip.waitForExistence(timeout: 6))
        XCTAssertTrue(waitForSelected(thinkingChip, true), "Legacy session keeps DeepThink on")
        XCTAssertTrue(waitForSelected(searchChip, true), "Legacy session keeps Search on")

        let legacyMore = legacyApp.buttons["assistant.moreMenu.legacy-a1"]
        XCTAssertTrue(legacyMore.waitForExistence(timeout: 4))
        legacyMore.tap()
        XCTAssertTrue(legacyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "复制整条回复")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(legacyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "重新生成")).firstMatch.exists)
        legacyApp.terminate()

        let historyApp = launchApp(extraArgs: ["-previewTheme", "light", "-previewSessionIndex", "1"])
        // Only the latest reply keeps its action row; earlier replies use the long-press text menu.
        let latestMore = historyApp.buttons["assistant.moreMenu.p2-a2"]
        XCTAssertTrue(latestMore.waitForExistence(timeout: 6))
        XCTAssertFalse(historyApp.buttons["assistant.moreMenu.p2-a1"].exists)
        latestMore.tap()
        XCTAssertTrue(historyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "复制整条回复")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(historyApp.buttons.matching(NSPredicate(format: "label CONTAINS %@", "重新生成")).firstMatch.exists)
    }

    /// Horizontal drags inside a code block scroll the code and never navigate; the system back button goes
    /// back to the conversation list, and its New chat button opens the welcome screen.
    func testIPhoneBackToListAndCodeBlockScroll() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone list navigation test")
        let app = launchApp(extraArgs: ["-previewTheme", "light"])
        let codeScroll = app.scrollViews["codeBlock.horizontalScroll"].firstMatch
        XCTAssertTrue(codeScroll.waitForExistence(timeout: 6))

        let window = app.windows.firstMatch
        let codeY = min(0.82, max(0.15, (codeScroll.frame.midY - window.frame.minY) / max(1, window.frame.height)))
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: codeY))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: codeY)))
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: codeY))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: codeY)))

        // The list page is recognised by its navigation bar title. (Flat toolbar icon buttons are not
        // reliably reported as `isHittable`, so the test does not use them as a page marker.)
        let listTitle = app.navigationBars["对话"]
        XCTAssertFalse(listTitle.exists, "Dragging a code block must not leave the chat")
        XCTAssertTrue(chatNewChat(app).exists)

        // System back button. (A synthesized edge drag is not recognised as the interactive back swipe,
        // so the test uses the button; the swipe itself is the same system navigation.)
        let backButton = app.navigationBars.buttons
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "BackButton", "对话")).firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 3))
        backButton.tap()
        XCTAssertTrue(listTitle.waitForExistence(timeout: 4), "Back returns to the conversation list")

        let listNewChat = app.buttons["sidebar.newChatButton"]
        XCTAssertTrue(listNewChat.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["sidebar.settingsButton"].exists, "Settings sits beside New chat on the list")
        listNewChat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["welcome.greeting"].waitForExistence(timeout: 4), "New chat from the list opens the welcome screen")
    }

    func testAX3WelcomeLayoutNoTruncation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone AX3 welcome layout test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewWelcome", "-previewContentSize", "AX3"])

        XCTAssertTrue(app.navigationBars["新对话"].waitForExistence(timeout: 6))
        let modelMenu = app.buttons["chat.modelMenu"]
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 3), "A new chat's top bar carries the model menu")
        XCTAssertEqual(modelMenu.label, "DeepSeek Flash")

        // Welcome is just the mark and one greeting; at AX3 it must still be fully visible.
        let greeting = app.staticTexts["welcome.greeting"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 3))
        XCTAssertTrue(greeting.isHittable)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "welcome.quickPrompt")).firstMatch.exists, "Quick prompts are off by default")

        let caveat = app.staticTexts["内容由 AI 生成，请仔细甄别"]
        for _ in 0..<2 where !caveat.exists || !caveat.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(caveat.waitForExistence(timeout: 3))
    }

    /// Regression: at the largest text sizes a short conversation with very tall replies opened on a blank
    /// screen (LazyVStack never built the rows under the bottom-anchored viewport).
    func testLargestTextChatOpensOnLatestReply() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone AX5 chat layout test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewShowcase", "-previewContentSize", "AX5"])

        let latestActions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.moreMenu.")).firstMatch
        XCTAssertTrue(latestActions.waitForExistence(timeout: 8))
        XCTAssertTrue(latestActions.isHittable, "The latest reply's action row must be on screen without scrolling")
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

        // Identify front window ("Liquid Glass 层级规范与限流测试") vs background window ("质能等价与 Swift Actor 缓存设计")
        // by each window's navigation title.
        XCTAssertTrue(win1.navigationBars.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(win2.navigationBars.firstMatch.waitForExistence(timeout: 5))

        let frontIsWin1 = shows(win1, "Liquid Glass")
        let frontWindow = frontIsWin1 ? win1 : win2
        let otherWindow = frontIsWin1 ? win2 : win1

        XCTAssertTrue(shows(frontWindow, "Liquid Glass"))
        XCTAssertTrue(shows(otherWindow, "质能等价"))

        // 2. Switch conversation inside front window -> background window must stay on "质能等价..."
        let tokyoRow = frontWindow.staticTexts["东京与京都五日行程规划"].firstMatch
        XCTAssertTrue(tokyoRow.waitForExistence(timeout: 4))
        tokyoRow.tap()
        let switchedToTokyo = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"),
            object: frontWindow.navigationBars.matching(NSPredicate(format: "identifier CONTAINS %@", "东京与京都")).firstMatch
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switchedToTokyo], timeout: 5), .completed)
        XCTAssertTrue(shows(otherWindow, "质能等价"))

        // 3. Open Settings in front window -> only ONE Settings sheet appears, other window unaffected
        let settingsBtn = frontWindow.buttons["sidebar.settingsButton"].firstMatch
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 4))
        settingsBtn.tap()
        let settingsNav = app.navigationBars["设置"]
        XCTAssertTrue(settingsNav.waitForExistence(timeout: 4))
        XCTAssertEqual(app.navigationBars.matching(identifier: "设置").count, 1)
        XCTAssertFalse(otherWindow.navigationBars["设置"].exists)
        XCTAssertTrue(shows(otherWindow, "质能等价"))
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

        // 5. Delete confirmation + undo toast inside front window via the title menu -> only ONE dialog & toast, other window untouched
        let chatMoreBtn = frontWindow.navigationBars.buttons
            // Step 2 switched the front window to the Tokyo chat; its title is the title-menu button.
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != %@", "东京与京都", "BackButton")).firstMatch
        if !chatMoreBtn.waitForExistence(timeout: 4) {
            XCTFail("Title menu not found. Front window navigation bars:\n\(frontWindow.navigationBars.firstMatch.debugDescription)")
        }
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
        XCTAssertTrue(shows(otherWindow, "质能等价"))
    }

    func testIPhoneExternalDeepLinkPreservesExistingDraft() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone non-overwriting deep link draft test")
        let app = launchApp(extraArgs: ["-previewTheme", "light", "-previewWelcome"])

        let composer = app.textViews["composer.textField"].exists
            ? app.textViews["composer.textField"]
            : app.textFields["composer.textField"]
        XCTAssertTrue(composer.waitForExistence(timeout: 6))

        composer.tap()
        composer.typeText("OriginalUnsentDraft")
        // Keystrokes can land after `typeText` returns; wait for the value, retype once if it was dropped.
        if !waitForValue(of: composer, containing: "OriginalUnsentDraft", timeout: 3) {
            composer.tap()
            composer.typeText("OriginalUnsentDraft")
        }
        XCTAssertTrue(waitForValue(of: composer, containing: "OriginalUnsentDraft", timeout: 3), "Composer should hold user's original text")

        // Trigger external deep link while user has unsent text without relaunching the app
        XCUIDevice.shared.system.open(URL(string: "vitro://new?prompt=ExternalLinkPrompt")!)
        let openConfirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if openConfirm.waitForExistence(timeout: 2) {
            openConfirm.tap()
        }

        let switchedPredicate = NSPredicate(format: "value CONTAINS %@", "ExternalLinkPrompt")
        let switchedExp = XCTNSPredicateExpectation(predicate: switchedPredicate, object: composer)
        XCTAssertEqual(XCTWaiter.wait(for: [switchedExp], timeout: 6), .completed)

        // Must NOT concatenate and must NOT pop a modal alert
        XCTAssertEqual(app.alerts.count, 0, "External entry must not interrupt with a modal alert")
        let externalValue = (composer.value as? String) ?? ""
        XCTAssertFalse(externalValue.contains("OriginalUnsentDraft"), "External entry must not concatenate onto original draft")

        // Original draft must remain recoverable via the inline restore pill
        let restoreBtn = app.buttons["composer.restoreDraftButton"]
        XCTAssertTrue(restoreBtn.waitForExistence(timeout: 5), "Inline restore pill must appear for preserved draft")
        restoreBtn.tap()

        let restoredPredicate = NSPredicate(format: "value CONTAINS %@", "OriginalUnsentDraft")
        let restoredExp = XCTNSPredicateExpectation(predicate: restoredPredicate, object: composer)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredExp], timeout: 5), .completed)
    }

    func testIPadPerWindowNewChatDraftIsolation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad per-window new-chat draft isolation test")
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp(extraArgs: ["-previewTheme", "light"])

        func composerField(in window: XCUIElement) -> XCUIElement {
            let tv = window.textViews["composer.textField"].firstMatch
            return tv.exists ? tv : window.textFields["composer.textField"].firstMatch
        }

        // 1. Move Window 1 to New Chat and enter its own unsent draft.
        let winA = app.windows.element(boundBy: 0)
        XCTAssertTrue(winA.waitForExistence(timeout: 8))
        // iPad has a single new-chat button, in the detail toolbar.
        let newChatA = chatNewChat(winA)
        XCTAssertTrue(newChatA.waitForExistence(timeout: 4))
        XCTAssertFalse(winA.buttons["sidebar.newChatButton"].exists)
        newChatA.tap()

        let composerA = composerField(in: winA)
        XCTAssertTrue(composerA.waitForExistence(timeout: 6))
        composerA.tap()
        composerA.typeText("AlphaWindowDraft")
        // SwiftUI publishes the field value asynchronously, and the first keystrokes can be lost while the
        // iPad keyboard is still attaching; wait for the value and retype once if it never arrived.
        if !waitForValue(of: composerA, containing: "AlphaWindowDraft", timeout: 3) {
            composerA.tap()
            composerA.typeText("AlphaWindowDraft")
        }
        XCTAssertTrue(waitForValue(of: composerA, containing: "AlphaWindowDraft", timeout: 3),
                      "Composer value: \((composerA.value as? String) ?? "nil")")

        // Dismiss keyboard cleanly before opening a second window from the sidebar.
        winA.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.18)).tap()

        // 2. Open Window 2 via sidebar cell context menu (brings Window 2 to the front).
        let sidebarCellText = winA.collectionViews.staticTexts["CAP 定理历史深度思考会话"].firstMatch
        XCTAssertTrue(sidebarCellText.waitForExistence(timeout: 8))
        sidebarCellText.press(forDuration: 1.0)

        let openNewWinItem = app.buttons["在新窗口中打开"].firstMatch
        XCTAssertTrue(openNewWinItem.waitForExistence(timeout: 6))
        openNewWinItem.tap()

        let twoWindows = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "windows.count >= 2"),
            object: app
        )
        XCTAssertEqual(XCTWaiter.wait(for: [twoWindows], timeout: 8), .completed)

        let allWindows = (0..<app.windows.count).map { app.windows.element(boundBy: $0) }
        guard let window1 = allWindows.first(where: { ((composerField(in: $0).value as? String) ?? "").contains("AlphaWindowDraft") }),
              let window2 = allWindows.first(where: {
                  shows($0, "CAP 定理")
              }) else {
            XCTFail("Expected both Window 1 (AlphaWindowDraft) and newly opened Window 2 (CAP 定理)")
            return
        }

        // 3. Switch frontmost Window 2 to New Chat as well -> both windows are now on New Chat.
        let newChat2 = chatNewChat(window2)
        XCTAssertTrue(newChat2.waitForExistence(timeout: 4))
        newChat2.tap()

        let composer1 = composerField(in: window1)
        let composer2 = composerField(in: window2)
        XCTAssertTrue(composer1.waitForExistence(timeout: 6))
        XCTAssertTrue(composer2.waitForExistence(timeout: 6))

        // Window 2 must start with its own empty new-chat draft, NOT Window 1's AlphaWindowDraft.
        XCTAssertTrue(((composer1.value as? String) ?? "").contains("AlphaWindowDraft"))
        XCTAssertFalse(((composer2.value as? String) ?? "").contains("AlphaWindowDraft"),
                       "Window 2 must NOT mirror Window 1's new-chat draft")

        // 4. Type an independent draft in frontmost Window 2 -> Window 1 stays untouched.
        composer2.tap()
        composer2.typeText("BetaWindowDraft")
        if !waitForValue(of: composer2, containing: "BetaWindowDraft", timeout: 3) {
            composer2.tap()
            composer2.typeText("BetaWindowDraft")
        }
        waitForValue(of: composer2, containing: "BetaWindowDraft", timeout: 3)

        let val1AfterType2 = (composer1.value as? String) ?? ""
        let val2AfterType2 = (composer2.value as? String) ?? ""
        XCTAssertTrue(val2AfterType2.contains("BetaWindowDraft"), "Window 2 should hold BetaWindowDraft")
        XCTAssertFalse(val2AfterType2.contains("AlphaWindowDraft"), "Window 2 must not contain Window 1's text")
        XCTAssertTrue(val1AfterType2.contains("AlphaWindowDraft"), "Window 1 must keep AlphaWindowDraft")
        XCTAssertFalse(val1AfterType2.contains("BetaWindowDraft"), "Window 1 must NOT mirror Window 2's text")

        // 5. Sending from Window 2 clears ONLY Window 2's draft; Window 1 keeps AlphaWindowDraft intact.
        let sendBtn2 = window2.buttons["composer.trailingActionButton"].firstMatch
        XCTAssertTrue(sendBtn2.waitForExistence(timeout: 4))
        sendBtn2.tap()

        let win2Cleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "NOT (value CONTAINS %@)", "BetaWindowDraft"),
            object: composer2
        )
        XCTAssertEqual(XCTWaiter.wait(for: [win2Cleared], timeout: 6), .completed)

        let val1AfterSend2 = (composer1.value as? String) ?? ""
        XCTAssertTrue(val1AfterSend2.contains("AlphaWindowDraft"),
                      "Sending Window 2's draft must NOT clear Window 1's new-chat draft")
    }

    func testRemoteMarkdownImagesDoNotAutoLoad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone remote image tap-to-load guard test")
        let app = launchApp(extraArgs: ["-previewLocale", "en-US", "-previewTheme", "light", "-previewRemoteImageCheck"])

        let placeholder = app.buttons["markdown.remoteImage.placeholder"].firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 8))
        XCTAssertTrue(placeholder.label.contains("Architecture diagram"))
        XCTAssertTrue(placeholder.label.contains("cdn.example.invalid"))

        let blocked = app.descendants(matching: .any)["markdown.remoteImage.blocked"].firstMatch
        XCTAssertTrue(blocked.waitForExistence(timeout: 4))
        XCTAssertTrue(blocked.label.contains("Insecure pixel"))
        XCTAssertTrue(blocked.label.contains("insecure.example.invalid"))

        let counter = app.staticTexts["debug.remoteImageRequestCount"].firstMatch
        XCTAssertTrue(counter.waitForExistence(timeout: 4))
        XCTAssertEqual(counter.label, "remoteImageRequests=0")
    }

    func testMermaidAndKaTeXStrictCSPBlocksNetworkInWKWebView() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone live WKWebView CSP + loopback listener verification")

        let server = try LoopbackHTTPProbeServer()
        defer { server.stop() }

        let app = launchApp(extraArgs: ["-previewLocale", "en-US", "-previewTheme", "light", "-previewWebSecurityPort", "\(server.port)"])

        let resultLabel = app.staticTexts["webSecurityAudit.result"].firstMatch
        XCTAssertTrue(resultLabel.waitForExistence(timeout: 10))

        let completed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH %@", "DONE|"),
            object: resultLabel
        )
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 30), .completed,
                       "Audit harness did not finish cleanly; status=\(resultLabel.label)")

        let status = resultLabel.label
        let paths = server.receivedPaths

        // 1. Control WebView (unprotected) MUST hit the local listener to prove the trap actually listens for WKWebView requests.
        XCTAssertTrue(paths.contains("/control-probe.png"),
                      "Unprotected control WKWebView did not reach local listener; received=\(paths), status=\(status)")
        XCTAssertTrue(status.contains("control=1"), "Unprotected control image must actually load in WKWebView: \(status)")

        // 2. ALL Mermaid attack vectors (<img/src=...>, @{ img: ... }, themeCSS, inline background-image, @import)
        //    across streaming, inline, fullscreen, and PDF/HTML export must emit ZERO requests.
        let nonControlRequests = paths.filter { $0 != "/control-probe.png" }
        XCTAssertTrue(nonControlRequests.isEmpty,
                      "Mermaid / KaTeX / Export leaked unexpected HTTP requests: \(nonControlRequests)")

        // 3. Normal Mermaid flowchart, sequence diagram, broken-diagram source fallback, KaTeX + fonts, and export must all succeed.
        XCTAssertTrue(status.contains("flowchart=1"), "Mermaid flowchart failed under CSP: \(status)")
        XCTAssertTrue(status.contains("sequence=1"), "Mermaid sequence diagram failed under CSP: \(status)")
        XCTAssertTrue(status.contains("fallback=1"), "Broken Mermaid must fall back to source view: \(status)")
        XCTAssertTrue(app.descendants(matching: .any)["mermaid.sourceFallback"].firstMatch.exists,
                      "Broken Mermaid source fallback element must be visible")
        XCTAssertTrue(status.contains("katex=1"), "KaTeX snapshot + bundled fonts failed under CSP: \(status)")
        XCTAssertTrue(status.contains("export=1"), "Export HTML / PDF audit failed: \(status)")
    }
}

private final class LoopbackHTTPProbeServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var running = true
    private var paths: [String] = []
    private let queue = DispatchQueue(label: "vitro.uitest.http-probe", attributes: .concurrent)

    var receivedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var yes: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }

    private func isRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func acceptLoop() {
        while isRunning() {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &clientLen)
                }
            }
            if clientFD < 0 {
                if !isRunning() { break }
                continue
            }
            queue.async { [weak self] in
                self?.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { Darwin.close(clientFD) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.recv(clientFD, &buf, buf.count, 0)
        guard n > 0 else { return }
        let requestText = String(decoding: buf.prefix(n), as: UTF8.self)
        let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first
            ?? requestText.split(separator: "\n", maxSplits: 1).first
            ?? ""
        let parts = firstLine.split(separator: " ")
        let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
        let cleanPath = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        lock.lock()
        paths.append(cleanPath)
        lock.unlock()

        let onePixelPNG = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82
        ])
        let isCSS = cleanPath.hasSuffix(".css")
        let body = isCSS ? Data("/* probe */\n".utf8) : onePixelPNG
        let contentType = isCSS ? "text/css; charset=utf-8" : "image/png"
        let header = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        _ = payload.withUnsafeBytes { ptr in
            Darwin.send(clientFD, ptr.baseAddress, payload.count, 0)
        }
    }
}
