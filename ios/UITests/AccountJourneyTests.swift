import XCTest

@MainActor
final class AccountJourneyTests: XCTestCase {
    func testSignedOutHistoryShowsAccountSignIn() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = ""
        app.launch()
        closeRecordCanvas(in: app)
        let history = app.tabBars.buttons["History"]
        XCTAssertTrue(history.waitForExistence(timeout: 15))
        history.tap()
        XCTAssertTrue(app.staticTexts["Sign in from Account to see your saved runs."].waitForExistence(timeout: 10))

        let account = app.buttons["Open Account"]
        XCTAssertTrue(account.isHittable)
        account.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["The Better Run server is not configured for this build."].exists)
    }

    func testAccountAsksForAHandle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Opening Account sends nothing, so this needs no server.
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = "https://better-run.app"
        app.launch()
        closeRecordCanvas(in: app)

        let account = app.tabBars.buttons["Account"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        XCTAssertTrue(app.textFields["account.handle"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["account.signIn"].exists)
    }

    private func closeRecordCanvas(in app: XCUIApplication) {
        let close = app.buttons["record.close"]
        if close.waitForExistence(timeout: 3) { close.tap() }
    }
}
