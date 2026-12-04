import XCTest

final class ShellTests: XCTestCase {
    func testCanOpenFindsConnectionSettings() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.textFields["settings.server"].waitForExistence(timeout: 5))
    }

    func testUsernameWithoutTokenKeepsMyFindsAndEditorBehindSettings() {
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let server = app.textFields["settings.server"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        // A unique server isolates this case from any credentials saved by an earlier test run.
        replace(server, with: "https://\(UUID().uuidString.lowercased()).invalid")
        replace(app.textFields["settings.username"], with: "ui_guest")
        let save = app.buttons["settings.saveConnection"]
        if !save.isHittable { app.swipeUp() }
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

    private func replace(_ field: XCUIElement, with value: String) {
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.press(forDuration: 1.0)
            let selectAll = XCUIApplication().menuItems["Select All"]
            if selectAll.waitForExistence(timeout: 1) {
                selectAll.tap()
            } else {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
            }
        }
        field.typeText(value + "\n")
    }
}
