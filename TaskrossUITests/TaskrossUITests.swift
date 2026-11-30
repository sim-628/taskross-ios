import XCTest

@MainActor
final class TaskrossUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TASKROSS_UI_TEST_LIBRARY"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testBrowseArtworkAndReadSource() {
        let app = launch()
        let wave = app.buttons["topic.example.wave"]
        XCTAssertTrue(wave.waitForExistence(timeout: 8))
        snapshot("Taskross-Library", app)
        wave.tap()
        XCTAssertTrue(app.staticTexts["神奈川冲浪里"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["大都会艺术博物馆 · 馆藏资料"].exists)
        XCTAssertTrue(app.buttons["detail.add"].exists)
        snapshot("Taskross-Topic", app)
    }

    func testCreateRecordToggleAndSearchAfterRelaunch() {
        let app = launch()
        let title = "Studio " + String(UUID().uuidString.prefix(6))
        let note = "Contact sheet approved"
        app.buttons["library.compose"].tap()
        let composer = app.descendants(matching: .any)["composer.field"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        app.typeText(title)
        app.buttons["composer.action"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 7))
        composer.tap()
        app.typeText(note)
        app.buttons["composer.action"].tap()
        XCTAssertTrue(app.staticTexts[note].waitForExistence(timeout: 6))
        app.buttons["detail.add"].tap()
        app.buttons["待办"].tap()
        let field = app.textFields["record.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.typeText("Scan negatives")
        app.buttons["record.save"].tap()
        let todo = app.buttons.containing(.staticText, identifier: "Scan negatives").firstMatch
        XCTAssertTrue(todo.waitForExistence(timeout: 6))
        todo.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "value == %@", "已完成")).firstMatch.waitForExistence(timeout: 5))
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
        app.buttons["恢复主题"].tap()
        XCTAssertTrue(options.waitForExistence(timeout: 6))
        options.tap()
        app.buttons["全部主题"].tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 6))
    }
}
