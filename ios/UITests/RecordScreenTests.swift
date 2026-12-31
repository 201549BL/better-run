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
        // The app opens on Record, and History is behind it.
        leaveRecord()
        expectTab("History")
        app.tabBars.buttons["Account"].tap()
        app.tabBars.buttons["Record"].tap()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 5))
        leaveRecord()
        expectTab("Account")
    }

    func testASwipeLeavesRecordButNotARun() {
        app.launch()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
        // Letting go too early keeps the page, and its card.
        swipeBack(to: 0.25, velocity: 150, hold: 0.8)
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 5))
        swipeBack(to: 0.5, velocity: 2000)
        XCTAssertTrue(element("record.start").waitForNonExistence(timeout: 5))
        expectTab("History")
        app.tabBars.buttons["Account"].tap()
        app.tabBars.buttons["Record"].tap()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 5))
        swipeBack(to: 0.7, velocity: 400)
        XCTAssertTrue(element("record.start").waitForNonExistence(timeout: 5))
        expectTab("Account")

        startGPSRun()
        swipeBack(to: 0.7, velocity: 2000)
        XCTAssertFalse(element("record.pause").waitForNonExistence(timeout: 2), "A swipe on the map shouldn't leave a run")
        leaveRecord()
        expectTab("Account")
    }

    private func expectTab(_ title: String) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), title)
        XCTAssertTrue(tab.isSelected, title)
        XCTAssertTrue(tab.isHittable, title)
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
