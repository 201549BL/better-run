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

    func testAccountOffersAppleSignInAfterChallenge() throws {
        guard let origin = ProcessInfo.processInfo.environment["BETTER_RUN_UI_BACKEND_URL"] else {
            throw XCTSkip("Provide a local Worker URL in the UI test runner to exercise Apple challenge setup.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = origin
        app.launch()
        closeRecordCanvas(in: app)

        let account = app.tabBars.buttons["Account"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        let signIn = app.descendants(matching: .any).matching(identifier: "account.signIn").firstMatch
        XCTAssertTrue(signIn.waitForExistence(timeout: 15))
        XCTAssertTrue(signIn.isHittable)
    }

    private func closeRecordCanvas(in app: XCUIApplication) {
        let close = app.buttons["record.close"]
        if close.waitForExistence(timeout: 3) { close.tap() }
    }
}
