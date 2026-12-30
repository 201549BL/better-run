import XCTest

/// The recording screen's map and the card in front of it.
final class RecordScreenTests: JourneyTestCase {
    func testBeltSetupBeforeARun() {
        app.launch()
        let start = element("record.start")
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        attach("Ready")
        tap("record.belt")
        XCTAssertTrue(app.buttons["Find heart-rate belts"].waitForExistence(timeout: 5))
        attach("Connect a belt")
        tap("belt.done")
        XCTAssertTrue(app.buttons["Find heart-rate belts"].waitForNonExistence(timeout: 5))
        waitUntilEnabled(start)
        XCTAssertTrue(start.isHittable)
    }

    func testBackLeadsToTheTabBeforeRecord() {
        app.launch()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
        // The app opens on Record, so nothing is behind it yet.
        tap("record.back")
        let tabs = app.tabBars.buttons
        XCTAssertTrue(tabs["History"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["History"].isSelected)
        tabs["Account"].tap()
        tabs["Record"].tap()
        tap("record.back")
        XCTAssertTrue(tabs["Account"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Account"].isSelected)
    }

    func testTheCardGrowsAndKeepsItsControls() {
        app.launch()
        startGPSRun()
        waitForTheClock()
        for number in ["record.distance", "record.duration", "record.pace"] { XCTAssertTrue(element(number).isHittable, number) }
        XCTAssertFalse(element("record.kilometre").exists, "A lowered card shows three numbers")
        attach("Running")

        pullCard("record.distance", -520)
        XCTAssertTrue(element("record.kilometre").waitForExistence(timeout: 5))
        XCTAssertTrue(element("record.heartRate").exists)
        for number in ["record.distance", "record.duration", "record.pace"] { XCTAssertTrue(element(number).isHittable, number) }
        attach("Running with the card up")
        tap("record.pause")
        let resume = element("record.resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Paused"].exists)
        XCTAssertTrue(element("record.kilometre").exists, "Pausing shouldn't move the card")
        attach("Paused with the card up")

        pullCard("record.distance", 560)
        XCTAssertTrue(element("record.kilometre").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Paused"].exists)
        attach("Paused")
        tap("record.resume")
        XCTAssertTrue(element("record.pause").waitForExistence(timeout: 15))
        waitForTheClock()
    }

    func testTheMapShowsTheRunnerOrTheWholeRoute() {
        app.launch()
        startGPSRun()
        let aim = element("record.aim")
        XCTAssertTrue(aim.waitForExistence(timeout: 5))
        XCTAssertEqual(aim.label, "Show the whole route")
        aim.tap()
        expectLabel("Center on current location", on: aim)
        attach("Whole route during a run")
        aim.tap()
        expectLabel("Show the whole route", on: aim)
        // A map that a finger has moved stays where it is, until the runner asks for the way back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)))
        expectLabel("Center on current location", on: aim)
    }

    private func expectLabel(_ label: String, on target: XCUIElement) {
        wait(for: [expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: target)], timeout: 5)
    }
}
