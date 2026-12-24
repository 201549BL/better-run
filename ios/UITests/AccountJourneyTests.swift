import XCTest

@MainActor
final class AccountJourneyTests: XCTestCase {
    func testHistoryAndAccountWithoutAServer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = ""
        app.launch()
        closeRecordCanvas(in: app)
        let history = app.tabBars.buttons["History"]
        XCTAssertTrue(history.waitForExistence(timeout: 15))
        history.tap()
        XCTAssertTrue(app.staticTexts["The Better Run server is not configured for this build."].waitForExistence(timeout: 10))

        XCTAssertFalse(app.buttons["history.signIn"].exists)
        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["The Better Run server is not configured for this build."].exists)
    }

    func testSignInAsksForAHandle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // An empty handle or an invalid one sends nothing, so this needs no server.
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = "https://better-run.app"
        app.launch()
        closeRecordCanvas(in: app)

        let account = app.tabBars.buttons["Account"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        let signIn = app.buttons["account.signIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 15))
        signIn.tap()
        enterInvalidHandle(in: app)

        app.tabBars.buttons["History"].tap()
        app.buttons["history.signIn"].tap()
        XCTAssertTrue(app.textFields["account.handle"].waitForExistence(timeout: 10))
    }

    private func enterInvalidHandle(in app: XCUIApplication) {
        let handle = app.textFields["account.handle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        handle.tap()
        handle.typeText("nobody")
        app.buttons["signIn.continue"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["signIn.issue"].waitForExistence(timeout: 10))
        app.buttons["signIn.cancel"].tap()
        XCTAssertTrue(handle.waitForNonExistence(timeout: 10))
    }

    private func closeRecordCanvas(in app: XCUIApplication) {
        let close = app.buttons["record.close"]
        if close.waitForExistence(timeout: 3) { close.tap() }
    }
}
