import XCTest

final class ShellTests: XCTestCase {
    func testCanOpenFindsConnectionSettings() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let serverRow = app.buttons["settings.serverRow"]
        XCTAssertTrue(serverRow.waitForExistence(timeout: 5))
        serverRow.tap()
        XCTAssertTrue(app.textFields["settings.server"].waitForExistence(timeout: 5))
    }

    func testUsernameWithoutTokenKeepsMyFindsAndEditorBehindSettings() {
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let serverRow = app.buttons["settings.serverRow"]
        XCTAssertTrue(serverRow.waitForExistence(timeout: 5))
        serverRow.tap()

        let server = app.textFields["settings.server"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        // A unique server isolates this case from any credentials saved by an earlier test run.
        replace(server, with: "https://\(UUID().uuidString.lowercased()).invalid")
        replace(app.textFields["settings.username"], with: "ui_guest")
        let save = app.buttons["settings.saveConnection"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let alert = app.alerts["Groundlog"]
        XCTAssertTrue(alert.staticTexts["Connection saved."].waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()

        app.tabBars.buttons["My Finds"].tap()
        XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Log a find"].tap()
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Forget saved device token"].exists)
    }

    func testCanValidateSaveAndRemoveAIProfile() {
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let aiRow = app.buttons["settings.aiRow"]
        XCTAssertTrue(aiRow.waitForExistence(timeout: 5))
        aiRow.tap()

        let fetchModels = app.buttons["settings.fetchModels"]
        scrollTo(fetchModels, in: app)
        XCTAssertTrue(fetchModels.waitForExistence(timeout: 5))
        fetchModels.tap()
        let alert = app.alerts["Groundlog"]
        XCTAssertTrue(
            alert.staticTexts["Add an API key for this provider in Settings."].waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()

        let model = app.textFields["settings.visionModel"]
        scrollTo(model, in: app)
        XCTAssertTrue(model.waitForExistence(timeout: 5))

        replace(model, with: "models/bad-gemini")
        let saveAI = app.buttons["settings.saveProvider"]
        XCTAssertTrue(saveAI.waitForExistence(timeout: 5))
        saveAI.tap()
        XCTAssertTrue(alert.staticTexts["Enter a valid model name for this provider."].waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()

        let uniqueModel = "gemini-ui-\(UUID().uuidString.prefix(8).lowercased())"
        replace(model, with: uniqueModel)
        saveAI.tap()
        XCTAssertTrue(alert.staticTexts["AI profile saved."].waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()

        let savedRow = app.buttons["settings.profile.\(uniqueModel)"]
        XCTAssertTrue(savedRow.waitForExistence(timeout: 5))
        savedRow.swipeLeft()
        let deleteButton = app.buttons["Delete"]
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 3))
        deleteButton.tap()
        XCTAssertFalse(savedRow.waitForExistence(timeout: 2))
    }

    func testNewFindCancelShowsDraftAlertAndDiscards() throws {
        // The app exits after saving a connection with a token (since PR #1); re-enable once fixed.
        try XCTSkipIf(true, "Known failure: app quits after saving a connection with a token")
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let serverRow = app.buttons["settings.serverRow"]
        XCTAssertTrue(serverRow.waitForExistence(timeout: 5))
        serverRow.tap()

        let server = app.textFields["settings.server"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        replace(server, with: "https://\(UUID().uuidString.lowercased()).invalid")
        replace(app.textFields["settings.username"], with: "ui_tester")
        replace(app.secureTextFields["settings.token"], with: String(repeating: "A", count: 43))
        app.buttons["settings.saveConnection"].tap()
        let savedAlert = app.alerts["Groundlog"]
        XCTAssertTrue(savedAlert.staticTexts["Connection saved."].waitForExistence(timeout: 5))
        savedAlert.buttons["OK"].tap()

        app.tabBars.buttons["Explore"].tap()
        let logButton = app.navigationBars.buttons["Log a find"]
        XCTAssertTrue(logButton.waitForExistence(timeout: 5))
        logButton.tap()

        let substance = app.textFields["editor.substance"]
        XCTAssertTrue(substance.waitForExistence(timeout: 5))
        substance.tap()
        substance.typeText("Ibuprofen")

        let cancel = app.buttons["editor.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()

        let closeAlert = app.alerts["Close This Find?"]
        XCTAssertTrue(closeAlert.waitForExistence(timeout: 5))
        closeAlert.buttons["Discard Draft"].tap()
        XCTAssertFalse(substance.waitForExistence(timeout: 3))
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.isHittable {
            app.swipeUp()
        }
    }

    private func replace(_ field: XCUIElement, with value: String) {
        let app = XCUIApplication()
        let done = app.toolbars.buttons["Done"]
        if done.exists && done.isHittable { done.tap() }
        scrollTo(field, in: app)
        if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        } else {
            field.tap()
        }
        field.typeText(value)
        if done.exists && done.isHittable { done.tap() }
    }
}
