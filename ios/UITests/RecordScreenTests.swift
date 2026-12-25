import XCTest

/// The recording screen's drawer, stats card and map.
final class RecordScreenTests: JourneyTestCase {
    func testShortFlicksOpenAndCloseSensors() {
        app.launch()
        let handle = element("record.drawer")
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        XCTAssertEqual(element("record.start").label, "Start without heart rate")
        XCTAssertEqual(handle.label, "Expand recording controls")
        attach("Map before opening drawer")
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.02, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: -29)), withVelocity: .fast, thenHoldForDuration: 0)
        let sensors = app.staticTexts["Sensors"]
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        attach("Map with drawer open")
        grip.press(forDuration: 0.02, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 29)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(sensors.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("record.stats.expand").isHittable)
        XCTAssertTrue(element("record.start").isHittable)
        attach("Map after downward flick")
    }

    func testSensorsDrawerAcrossRecordingControls() {
        app.launch()
        let start = element("record.start")
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        waitUntilEnabled(start)
        let sensors = app.staticTexts["Sensors"]
        let handle = element("record.drawer")
        handle.tap()
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        handle.tap()
        XCTAssertTrue(sensors.waitForNonExistence(timeout: 5))
        dragDrawer(-180)
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        start.tap()
        let pause = element("record.pause")
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        XCTAssertTrue(sensors.isHittable, "Starting with the drawer open should keep the sensors in view")
        pause.tap()
        let resume = element("record.resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(sensors.isHittable)

        drag(sensors, 160)
        XCTAssertTrue(element("record.stats.expand").waitForExistence(timeout: 5))
        XCTAssertFalse(sensors.exists)
        drag(element("record.finish"), -160)
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        XCTAssertTrue(resume.isHittable)
        XCTAssertFalse(element("record.save").exists)

        tap("record.finish")
        discardReviewedRun()
    }

    func testRunStatsExpandAfterClosingSensors() {
        app.launch()
        startGPSRun()
        dragDrawer(-220)
        let sensors = app.staticTexts["Sensors"]
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        dragDrawer(220)

        let expand = app.buttons["record.stats.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertFalse(sensors.exists)
        XCTAssertTrue(element("record.duration").label.hasPrefix("Active time"))
        for title in ["Avg. pace", "Distance"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(title), ")).firstMatch.exists)
        }
        expand.tap()
        let minimize = app.buttons["record.stats.minimize"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        XCTAssertTrue(element("record.stats.distance").exists)
        minimize.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertFalse(element("record.stats.distance").exists)
    }

    func testNorthUpMapAndStatsSwipes() {
        app.launch()
        let compass = element("record.compass")
        XCTAssertTrue(compass.waitForExistence(timeout: 10))
        let heading = String(describing: compass.value)
        attach("Recording compass before rotation gesture")
        app.rotate(.pi / 2, withVelocity: 1)
        XCTAssertTrue(compass.exists)
        XCTAssertEqual(String(describing: compass.value), heading)
        attach("Recording compass after rotation gesture")

        drag(element("record.duration"), -170)
        XCTAssertTrue(element("record.stats.minimize").waitForExistence(timeout: 5))
        let distance = element("record.stats.distance")
        XCTAssertTrue(distance.exists)
        drag(distance, 180)
        XCTAssertTrue(element("record.stats.expand").waitForExistence(timeout: 5))
        XCTAssertTrue(compass.exists)
        XCTAssertEqual(String(describing: compass.value), heading)

        tap("record.stats.expand")
        drag(element("record.duration"), 150)
        XCTAssertTrue(element("record.stats.expand").waitForExistence(timeout: 5))
    }

    func testBeltSetupBeforeARun() {
        app.launch()
        tapTab("Record")
        XCTAssertTrue(element("record.duration").waitForExistence(timeout: 15))
        attach("Before the run")
        tap("record.stats.expand")
        XCTAssertTrue(element("record.stats.distance").waitForExistence(timeout: 5))
        XCTAssertTrue(element("record.start").isHittable)
        tap("record.stats.minimize")
        XCTAssertFalse(app.staticTexts["Sensors"].exists)
        dragDrawer(-220)
        XCTAssertTrue(app.staticTexts["Sensors"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["GPS"].exists)
        XCTAssertTrue(app.buttons["Find heart-rate belts"].waitForExistence(timeout: 5))
        attach("Connect a belt")
    }

    func testMapAndStatsKeepTheirPlacesDuringARun() {
        app.launch()
        startGPSRun()
        waitForTheClock()
        dragDrawer(-220)
        XCTAssertTrue(app.staticTexts["Sensors"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["GPS"].exists)
        XCTAssertTrue(app.staticTexts["Heart rate"].exists)
        XCTAssertFalse(app.buttons["Find heart-rate belts"].exists)
        attach("Sensors during recording")
        dragDrawer(220)
        XCTAssertTrue(element("record.compass").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Center on current location"].waitForExistence(timeout: 5))
        XCTAssertFalse(element("record.state").exists)
        XCTAssertTrue(app.staticTexts["Run"].exists)
        attach("Recording map")

        let pauseBottom = element("record.pause").frame.maxY, finishBottom = element("record.finish").frame.maxY
        let expand = element("record.stats.expand"), cardTop = expand.frame.minY
        tap("record.stats.expand")
        let minimize = element("record.stats.minimize")
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        XCTAssertLessThan(minimize.frame.minY, cardTop)
        XCTAssertTrue(element("record.stats.distance").exists)
        XCTAssertTrue(text("Splits").exists)
        XCTAssertFalse(element("record.compass").exists)
        XCTAssertEqual(element("record.pause").frame.maxY, pauseBottom, accuracy: 2)
        attach("Full-screen run stats")

        tap("record.pause")
        let resume = element("record.resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        XCTAssertEqual(resume.label, "Resume")
        XCTAssertEqual(resume.frame.maxY, pauseBottom, accuracy: 2)
        XCTAssertEqual(element("record.finish").frame.maxY, finishBottom, accuracy: 2)
        attach("Paused full-screen stats")
        tap("record.stats.minimize")
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertEqual(expand.frame.minY, cardTop, accuracy: 2)
        XCTAssertTrue(element("record.compass").exists)
        XCTAssertFalse(element("record.stats.distance").exists)
        XCTAssertTrue(app.staticTexts["Paused"].exists)
        attach("Paused map")
        tap("record.resume")
        XCTAssertTrue(element("record.pause").waitForExistence(timeout: 15))
    }
}
