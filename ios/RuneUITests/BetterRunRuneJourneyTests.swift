import XCTest

@MainActor
final class BetterRunRuneJourneyTests: XCTestCase {
    func testSignedOutHistoryNavigatesToAccountAndRecord() {
        continueAfterFailure = false
        let app = launch()
        tapTab("History", in: app)
        XCTAssertTrue(label("Sign in from Account to see your saved runs.", in: app).waitForExistence(timeout: 10))
        app.buttons["Open Account"].tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10))
        XCTAssertTrue(label("The Better Run server is not configured for this build.", in: app).waitForExistence(timeout: 10))
        tapTab("Record", in: app)
        XCTAssertTrue(element("record.start", in: app).waitForExistence(timeout: 10))
    }

    func testAccountAsksForAHandle() {
        continueAfterFailure = false
        // Opening Account sends nothing, so this needs no server.
        let app = launch(backend: "https://better-run.app")
        tapTab("Account", in: app)
        XCTAssertTrue(element("account.handle", in: app).waitForExistence(timeout: 15))
        XCTAssertTrue(element("account.signIn", in: app).exists)
    }

    func testGPSRunPausesRecoversAndSavesLocally() {
        continueAfterFailure = false
        let app = launch()
        let start = element("record.start", in: app)
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        wait(for: [expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: start)], timeout: 30)
        tap("record.start", in: app)
        tap("record.pause", in: app)
        tap("record.resume", in: app)
        XCTAssertTrue(element("record.pause", in: app).waitForExistence(timeout: 15))

        app.terminate()
        app.launch()
        XCTAssertTrue(label("Recording interrupted", in: app).waitForExistence(timeout: 15))
        tap("record.finish", in: app)
        XCTAssertTrue(app.navigationBars["Review run"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("detail.summary", in: app).waitForExistence(timeout: 15))
        tap("record.save", in: app)
        XCTAssertTrue(start.waitForExistence(timeout: 15))

        app.terminate()
        app.launch()
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        tapTab("Account", in: app)
        XCTAssertTrue(label("Recordings on this iPhone", in: app).waitForExistence(timeout: 10))
        let pending = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Import to this account")).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        XCTAssertFalse(pending.isEnabled)
    }

    private func launch(backend: String = "") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = backend
        app.launch()
        return app
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func label(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    private func tapTab(_ title: String, in app: XCUIApplication) {
        let close = element("record.close", in: app)
        if close.exists {
            if title == "Record" { return }
            close.tap()
        }
        let target = app.tabBars.buttons[title]
        XCTAssertTrue(target.waitForExistence(timeout: 15), title)
        if !target.isSelected { target.tap() }
    }

    private func tap(_ identifier: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let target = element(identifier, in: app)
        XCTAssertTrue(target.waitForExistence(timeout: 15), identifier, file: file, line: line)
        for _ in 0..<4 where !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable, identifier, file: file, line: line)
        target.tap()
    }
}
