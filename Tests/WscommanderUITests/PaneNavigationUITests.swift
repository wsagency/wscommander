import XCTest

final class PaneNavigationUITests: XCTestCase {
    func testTabSwitchesActivePaneAndPathCommandNavigatesThatPane() throws {
        let app = XCUIApplication()
        app.launch()

        let leftTable = app.tables["left-pane-table"]
        let rightTable = app.tables["right-pane-table"]
        XCTAssertTrue(leftTable.waitForExistence(timeout: 10))
        XCTAssertTrue(rightTable.exists)
        leftTable.click()

        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        app.typeKey("l", modifierFlags: [.command, .shift])
        let rightPath = app.textFields["pane-right-path"]
        XCTAssertTrue(rightPath.waitForExistence(timeout: 5))
        app.typeText("/tmp")
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: [])

        let navigated = NSPredicate(format: "value == %@", "/tmp")
        expectation(for: navigated, evaluatedWith: rightPath)
        waitForExpectations(timeout: 5)
        XCTAssertNotEqual(app.textFields["pane-left-path"].value as? String, "/tmp")
    }
}
