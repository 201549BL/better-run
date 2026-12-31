import XCTest

/// Launches the app with storage of its own, so a test only ever sees the runs it made itself.
@MainActor
class JourneyTestCase: XCTestCase {
    let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchEnvironment["BETTER_RUN_TEST_DATA"] = UUID().uuidString
        // Without a server nothing can leave the simulator.
        app.launchEnvironment["BETTER_RUN_SIGN_IN_URL"] = ""
    }

    /// Relaunching keeps this test's data, as on a phone.
    func relaunch() {
        app.terminate()
        app.launch()
    }

    // ── Recording ──

    func startGPSRun() {
        tapTab("Record")
        let start = element("record.start")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "Record should find GPS without tapping Retry GPS")
        XCTAssertEqual(start.label, "Start without heart rate")
        waitUntilEnabled(start)
        start.tap()
        XCTAssertTrue(element("record.pause").waitForExistence(timeout: 15))
    }

    func waitUntilEnabled(_ target: XCUIElement) {
        wait(for: [expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: target)], timeout: 30)
    }

    /// Waits until the active time has moved on from what it shows now.
    func waitForTheClock() {
        let duration = element("record.duration")
        XCTAssertTrue(duration.waitForExistence(timeout: 15))
        let moved = expectation(for: NSPredicate(format: "label != %@", duration.label), evaluatedWith: duration)
        wait(for: [moved], timeout: 12)
    }

    /// Waits for a "Distance" that looks like `pattern`, on whichever screen is in front.
    func waitForDistance(matching pattern: String) {
        let distance = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "Distance, " + pattern)).firstMatch
        XCTAssertTrue(distance.waitForExistence(timeout: 15), "No distance looks like \(pattern)")
    }

    /// Saves the run in review and leaves it for History.
    func saveReviewedRun() {
        tap("record.save")
        XCTAssertTrue(element("record.saved").waitForExistence(timeout: 15), "The saved run should stay on screen")
        attach("Saved")
        tap("record.done")
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 15))
    }

    func discardReviewedRun() {
        tap("record.discard")
        app.alerts["Discard this run?"].buttons["Discard run"].tap()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
    }

    // ── Elements ──

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Finds text in whatever kind of element holds it.
    func text(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    func tapTab(_ title: String) {
        // Record covers the tabs.
        if element("record.aim").waitForExistence(timeout: 3) {
            if title == "Record" { return }
            leaveRecord()
        }
        let target = app.tabBars.buttons[title]
        XCTAssertTrue(target.waitForExistence(timeout: 15), title)
        if !target.isSelected { target.tap() }
    }

    /// Taps the back button at the top left. Before a run and after it is saved, it is iOS's own.
    func leaveRecord() {
        app.navigationBars.buttons.matching(NSPredicate(format: "identifier IN %@", ["BackButton", "record.back"])).firstMatch.tap()
        XCTAssertTrue(element("record.aim").waitForNonExistence(timeout: 5), "Record should close")
    }

    /// Moves the card in front of a map by its numbers.
    func pullCard(_ numbers: String, _ offset: CGFloat) { drag(reveal(numbers), offset) }

    func drag(_ target: XCUIElement, _ offset: CGFloat) {
        let start = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: offset)))
    }

    /// Swipes from the screen's left edge to `reach`, a share of its width.
    func swipeBack(to reach: CGFloat, velocity: XCUIGestureVelocity, hold: TimeInterval = 0) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.35))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: reach, dy: 0.35)),
                   withVelocity: velocity, thenHoldForDuration: hold)
    }

    func tap(_ identifier: String) { reveal(identifier).tap() }

    @discardableResult
    func reveal(_ identifier: String) -> XCUIElement {
        let target = element(identifier)
        XCTAssertTrue(target.waitForExistence(timeout: 15), identifier)
        for _ in 0..<24 where !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable, identifier)
        return target
    }

    func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
