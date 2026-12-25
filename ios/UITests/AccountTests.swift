import XCTest

final class AccountTests: JourneyTestCase {
    private let notConfigured = "The Better Run server is not configured for this build."

    func testHistoryAndAccountWithoutAServer() {
        app.launch()
        tapTab("History")
        XCTAssertTrue(text(notConfigured).waitForExistence(timeout: 10))
        XCTAssertFalse(element("history.signIn").exists)
        XCTAssertFalse(element("unsynced.open").exists)

        tapTab("Account")
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10))
        XCTAssertTrue(text(notConfigured).waitForExistence(timeout: 10))
        tapTab("Record")
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 10))
    }

    func testSignInAsksForAHandle() {
        // An empty handle or an invalid one sends nothing, so this needs no server.
        app.launchEnvironment["BETTER_RUN_SIGN_IN_URL"] = "https://better-run.app"
        app.launch()
        tapTab("Account")
        tap("account.signIn")
        let handle = app.textFields["account.handle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        handle.tap()
        handle.typeText("nobody")
        app.buttons["signIn.continue"].tap()
        XCTAssertTrue(element("signIn.issue").waitForExistence(timeout: 10))
        app.buttons["signIn.cancel"].tap()
        XCTAssertTrue(handle.waitForNonExistence(timeout: 10))

        tapTab("History")
        tap("history.signIn")
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
    }
}
