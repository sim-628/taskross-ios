import XCTest

@MainActor
final class TaskrossUITests: XCTestCase {
    private func launch(dark: Bool = false, guest: Bool = true, slowDetail: Bool = false,
                        detailPageSize: Int? = nil) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["TASKROSS_UI_TEST_LIBRARY"] = UUID().uuidString
        if dark { app.launchEnvironment["TASKROSS_UI_TEST_APPEARANCE"] = "dark" }
        if slowDetail { app.launchEnvironment["TASKROSS_UI_TEST_SLOW_DETAIL"] = "1" }
        if let detailPageSize { app.launchEnvironment["TASKROSS_UI_TEST_DETAIL_PAGE_SIZE"] = String(detailPageSize) }
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        if guest {
            app.buttons["login.options"].tap()
            app.buttons["Continue without signing in"].tap()
        }
        return app
    }

    func testWelcomeGoogleLoginAndGuestChoice() {
        let app = launch(guest: false)
        let google = app.buttons["login.google"]
        XCTAssertTrue(google.waitForExistence(timeout: 5))
        XCTAssertEqual(google.label, "Sign in with Google")
        snapshot("Taskross-Login", app)
        app.buttons["login.options"].tap()
        app.buttons["Continue without signing in"].tap()
        XCTAssertTrue(app.buttons["topic.example.wave"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["topic.example.wave"].waitForExistence(timeout: 5))
        app.buttons["library.options"].tap()
        app.buttons["登录"].tap()
        XCTAssertTrue(google.waitForExistence(timeout: 5))
        google.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let cancel = system.alerts.buttons.matching(NSPredicate(format:
            "label IN %@", ["Cancel", "取消", "Don’t Allow", "不允许"])).firstMatch
        if cancel.waitForExistence(timeout: 4) { cancel.tap() }
        else {
            let browserCancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消", "Done", "完成"])).firstMatch
            XCTAssertTrue(browserCancel.waitForExistence(timeout: 8))
            browserCancel.tap()
        }
        XCTAssertTrue(google.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["login.options"].isEnabled)
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testInitialTaskLoadingIndicatorIsCentered() {
        let app = launch(slowDetail: true)
        let task = app.buttons["topic.example.screening"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        task.tap()

        let loading = app.descendants(matching: .any)["detail.loading"].firstMatch
        XCTAssertTrue(loading.waitForExistence(timeout: 3))
        let top = app.navigationBars.firstMatch.frame.maxY
        let tabs = app.tabBars.firstMatch
        let bottom = tabs.exists ? tabs.frame.minY : app.toolbars.containing(.button, identifier: "Files").firstMatch.frame.minY
        let frame = loading.frame
        snapshot("Taskross-Task-Loading", app)
        XCTAssertEqual(frame.midX, app.frame.midX, accuracy: 1)
        XCTAssertEqual(frame.midY, (top + bottom) / 2, accuracy: 4)

        XCTAssertTrue(app.staticTexts["detail.heading"].waitForExistence(timeout: 7))
        XCTAssertFalse(loading.exists)
    }

    func testReferenceOverflowShowsTheCountFromRemainingPages() {
        let app = launch(detailPageSize: 2)
        let wave = app.buttons["topic.example.wave"]
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        wave.tap()

        let files = app.buttons["Show all Files"]
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertEqual(files.value as? String, "+1")
        let references = app.buttons["Show all References"]
        XCTAssertFalse(references.exists)

        app.buttons["detail.options"].tap()
        app.buttons["添加记录"].tap()
        app.buttons["参考来源"].tap()
        let source = app.textFields["record.link"]
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        source.tap()
        source.typeText("Third source")
        app.buttons["record.save"].tap()

        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 where !references.isHittable { scroll.swipeUp() }
        XCTAssertTrue(references.waitForExistence(timeout: 5))
        XCTAssertEqual(references.value as? String, "+1")
        snapshot("Taskross-Reference-Overflow", app)
        references.tap()
        XCTAssertTrue(app.staticTexts["Third source"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["record.example.wave.museum"].exists)
    }

    func testTaskSupportsInteractiveBack() {
        let app = launch()
        let task = app.buttons["topic.example.screening"]
        let options = app.buttons["library.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        let toolbarCenter = options.frame.midY
        task.tap()
        XCTAssertTrue(app.staticTexts["detail.heading"].waitForExistence(timeout: 5))
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertEqual(back.frame.midY, toolbarCenter, accuracy: 2)

        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.006, dy: 0.48))
        let partway = edge.withOffset(CGVector(dx: app.frame.width * 0.24, dy: 0))
        edge.press(forDuration: 0.1, thenDragTo: partway, withVelocity: .slow, thenHoldForDuration: 1.5)
        XCTAssertTrue(app.staticTexts["detail.heading"].isHittable)
        edge.press(forDuration: 0.1, thenDragTo: edge.withOffset(CGVector(dx: app.frame.width * 0.76, dy: 0)))
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        XCTAssertTrue(task.isHittable)
        XCTAssertEqual(options.frame.midY, toolbarCenter, accuracy: 2)
    }

    func testBrowseArtworkAndReadSource() {
        let app = launch()
        let wave = app.buttons["topic.example.wave"]
        XCTAssertTrue(wave.waitForExistence(timeout: 8))
        snapshot("Taskross-Library", app)
        wave.tap()
        XCTAssertTrue(app.staticTexts["detail.heading"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["record.example.wave.label"].exists)
        XCTAssertTrue(app.buttons["Read full task description"].exists)
        let trailing = app.navigationBars.buttons.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.midX > app.frame.midX }
        XCTAssertEqual(trailing.map(\.identifier), ["detail.options"])
        snapshot("Taskross-Topic", app)
        app.buttons["Read full task description"].press(forDuration: 1)
        XCTAssertTrue(app.buttons["information.close"].waitForExistence(timeout: 5))
        snapshot("Taskross-Description", app)
        app.buttons["information.close"].tap()
        let calendar = app.buttons["record.example.wave.gallery"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 5))
        if !calendar.isHittable { app.scrollViews.firstMatch.swipeUp() }
        calendar.tap()
        XCTAssertTrue(app.buttons["information.close"].waitForExistence(timeout: 5))
    }

    func testTaskSelectionInDarkAppearance() {
        let app = launch(dark: true)
        app.buttons["topic.example.wave"].tap()
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.buttons["Task"].waitForExistence(timeout: 6))
        XCTAssertTrue(bar.buttons["Task"].isSelected)
        snapshot("Taskross-Topic-Dark", app)
        bar.buttons["Files"].tap()
        XCTAssertTrue(bar.buttons["Files"].isSelected)
        snapshot("Taskross-Files-Dark", app)
        bar.buttons["搜索"].tap()
        XCTAssertTrue(app.textFields["topic.searchField"].waitForExistence(timeout: 5))
        snapshot("Taskross-Search-Dark", app)
    }

    func testTaskTitleMovesToNavigationBarWhenScrolledPast() {
        let app = launch()
        app.buttons["topic.example.wave"].tap()
        let title = "北斋版画中的海浪"
        let inline = app.navigationBars.staticTexts[title]
        XCTAssertTrue(app.staticTexts["detail.heading"].waitForExistence(timeout: 5))
        XCTAssertFalse(inline.exists)
        let scroll = app.scrollViews.firstMatch
        let heading = app.staticTexts["detail.heading"]
        let navigation = app.navigationBars.firstMatch
        func dragUp(_ amount: CGFloat) {
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -amount)),
                        withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        dragUp((heading.frame.maxY - navigation.frame.maxY) / 2)
        XCTAssertGreaterThan(heading.frame.maxY, navigation.frame.maxY)
        XCTAssertFalse(inline.exists)
        snapshot("Taskross-Gradient", app)
        dragUp(heading.frame.maxY - navigation.frame.maxY + 24)
        XCTAssertTrue(inline.waitForExistence(timeout: 5))
        snapshot("Taskross-Scrolled", app)
        for _ in 0..<3 where inline.exists { scroll.swipeDown() }
        XCTAssertFalse(inline.exists)
        XCTAssertTrue(app.staticTexts["detail.heading"].isHittable)
    }

    func testAddThreadAndToggleTodoThenSearchAfterRelaunch() {
        let app = launch()
        let title = "周末短片放映计划"
        let note = "Contact sheet approved"
        XCTAssertFalse(app.buttons["新建主题"].exists)
        app.buttons["library.options"].tap()
        XCTAssertTrue(app.buttons["全部主题"].exists)
        XCTAssertFalse(app.buttons["新建主题"].exists)
        app.buttons["全部主题"].tap()
        app.buttons["topic.example.screening"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 7))
        app.buttons["detail.options"].tap()
        app.buttons["添加记录"].tap()
        app.buttons["会话"].tap()
        app.textFields["record.title"].tap()
        app.typeText("Contact sheet")
        app.descendants(matching: .any)["record.body"].firstMatch.tap()
        app.typeText(note)
        app.buttons["record.save"].tap()
        let tabs = app.tabBars.firstMatch
        tabs.buttons["Chats"].tap()
        XCTAssertTrue(app.staticTexts[note].waitForExistence(timeout: 6))
        tabs.buttons["Task"].tap()
        app.buttons["detail.options"].tap()
        app.buttons["添加记录"].tap()
        app.buttons["事项"].tap()
        let field = app.textFields["record.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.typeText("Scan negatives")
        app.buttons["record.save"].tap()
        let todo = app.buttons["Scan negatives"]
        XCTAssertTrue(todo.waitForExistence(timeout: 6))
        todo.tap()
        let completed = app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@", "Scan negatives", "已完成")).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        app.buttons["library.search"].tap()
        let search = app.textFields["library.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        app.typeText(note)
        let result = app.buttons[title]
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        result.tap()
        tabs.buttons["Chats"].tap()
        XCTAssertTrue(app.staticTexts[note].waitForExistence(timeout: 6))
    }

    func testDeletedTopicCanBeRestoredFromLibraryMenu() {
        let app = launch()
        let wave = app.buttons["topic.example.wave"]
        XCTAssertTrue(wave.waitForExistence(timeout: 8))
        wave.tap()
        app.buttons["detail.options"].tap()
        app.buttons["删除主题"].tap()
        app.buttons["删除主题"].tap()
        let options = app.buttons["library.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 6))
        XCTAssertFalse(wave.exists)
        options.tap()
        app.buttons["最近删除"].tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 6))
        wave.tap()
        app.buttons["detail.options"].tap()
        app.buttons["恢复主题"].tap()
        XCTAssertTrue(options.waitForExistence(timeout: 6))
        options.tap()
        app.buttons["全部主题"].tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 6))
    }

    func testTaskTabsAndSearchStayInsideCurrentTopic() {
        let app = launch()
        app.buttons["topic.example.wave"].tap()
        let systemTabs = app.tabBars.firstMatch
        let bar = systemTabs.exists ? systemTabs : app.toolbars.containing(.button, identifier: "Files").firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 6))
        let task = bar.buttons["Task"]
        let chats = bar.buttons["Chats"]
        let files = bar.buttons["Files"]
        let search = bar.buttons["搜索"]
        XCTAssertTrue(task.isSelected)
        XCTAssertTrue(task.images["inset.filled.circle"].exists)
        XCTAssertTrue(chats.images["person"].exists)
        XCTAssertTrue(files.images["document"].exists)
        XCTAssertLessThan(task.images["inset.filled.circle"].frame.width, 26)
        XCTAssertLessThan(search.images["magnifyingglass"].frame.width, 27)
        XCTAssertLessThan(task.frame.midX, chats.frame.midX)
        XCTAssertLessThan(chats.frame.midX, files.frame.midX)
        XCTAssertGreaterThan(search.frame.minX - files.frame.maxX, 4)
        XCTAssertEqual(search.frame.width, search.frame.height, accuracy: 2)
        XCTAssertGreaterThan(task.frame.midY, app.frame.height * 0.75)
        XCTAssertEqual(search.frame.midY, task.frame.midY, accuracy: 10)
        chats.tap()
        XCTAssertTrue(app.staticTexts["神奈川冲浪里"].waitForExistence(timeout: 5))
        snapshot("Taskross-Chats", app)
        XCTAssertTrue(task.images["circle"].exists)
        XCTAssertTrue(chats.images["person.fill"].exists)
        files.tap()
        let fileCard = app.buttons["record.example.wave.source"]
        XCTAssertTrue(fileCard.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["record.example.wave.museum"].exists)
        XCTAssertFalse(app.buttons["record.example.wave.met"].exists)
        XCTAssertEqual(fileCard.frame.height, 72, accuracy: 1)
        XCTAssertEqual(fileCard.frame.width, app.frame.width - 48, accuracy: 1)
        snapshot("Taskross-Files", app)
        XCTAssertTrue(files.images["document.fill"].exists)
        XCTAssertTrue(chats.images["person"].exists)
        XCTAssertFalse(app.staticTexts["神奈川冲浪里"].exists)
        search.tap()
        let field = app.textFields["topic.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.typeText("metmuseum")
        XCTAssertTrue(app.buttons["record.example.wave.source"].waitForExistence(timeout: 5))
        let film = app.buttons["topic.example.screening"]
        if !film.isHittable { app.navigationBars.buttons.element(boundBy: 0).tap() }
        film.tap()
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        XCTAssertTrue(task.isSelected)
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.typeText("metmuseum")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "metmuseum")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["record.example.wave.source"].exists)
    }
}
