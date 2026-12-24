import XCTest

@MainActor
final class RecordingJourneyTests: XCTestCase {
    func testShortFlicksOpenAndCloseSensors() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = ""
        app.launch()

        let handle = element("record.drawer", in: app)
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        XCTAssertEqual(element("record.start", in: app).label, "Start without heart rate")
        XCTAssertEqual(handle.label, "Expand recording controls")
        attach("Map before opening drawer", app: app)
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.02, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: -29)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        let sensors = app.staticTexts["Sensors"]
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        attach("Map with drawer open", app: app)
        grip.press(forDuration: 0.02, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 29)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(sensors.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("record.stats.expand", in: app).isHittable)
        XCTAssertTrue(element("record.start", in: app).isHittable)
        attach("Map after downward flick", app: app)
    }

    func testSensorsDrawerAcrossRecordingControls() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = ""
        app.launch()

        let start = element("record.start", in: app)
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        let ready = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: start)
        wait(for: [ready], timeout: 20)
        let sensors = app.staticTexts["Sensors"]
        let handle = element("record.drawer", in: app)
        handle.tap()
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        handle.tap()
        XCTAssertTrue(sensors.waitForNonExistence(timeout: 5))
        dragDrawer(in: app, offset: -180)
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        start.tap()
        let pause = element("record.pause", in: app)
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        XCTAssertTrue(sensors.isHittable, "Starting with the drawer open should keep the sensors in view")
        pause.tap()
        let resume = element("record.resume", in: app)
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(sensors.isHittable)

        let sensorHeading = sensors.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        sensorHeading.press(forDuration: 0.08, thenDragTo: sensorHeading.withOffset(CGVector(dx: 0, dy: 160)))
        let stats = element("record.stats.expand", in: app)
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        XCTAssertFalse(sensors.exists)

        let finish = element("record.finish", in: app)
        let finishCentre = finish.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        finishCentre.press(forDuration: 0.08, thenDragTo: finishCentre.withOffset(CGVector(dx: 0, dy: -160)))
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        XCTAssertTrue(resume.isHittable)
        XCTAssertFalse(element("record.save", in: app).exists)

        tap("record.finish", in: app)
        tap("record.discard", in: app)
        app.alerts["Discard this run?"].buttons["Discard run"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10))
    }

    func testRunStatsExpandAfterClosingSensors() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = ""
        app.launch()
        startGPSRun(in: app)

        dragDrawer(in: app, offset: -220)
        let sensors = app.staticTexts["Sensors"]
        XCTAssertTrue(sensors.waitForExistence(timeout: 5))
        dragDrawer(in: app, offset: 220)

        let expand = app.buttons["record.stats.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertFalse(sensors.exists)
        XCTAssertTrue(element("record.duration", in: app).label.hasPrefix("Active time"))
        for title in ["Avg. pace", "Distance"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(title), ")).firstMatch.exists)
        }
        expand.tap()

        let minimize = app.buttons["record.stats.minimize"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        XCTAssertTrue(element("record.stats.distance", in: app).exists)
        minimize.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertFalse(element("record.stats.distance", in: app).exists)

        tap("record.finish", in: app)
        tap("record.discard", in: app)
        app.alerts["Discard this run?"].buttons["Discard run"].tap()
        XCTAssertTrue(element("record.start", in: app).waitForExistence(timeout: 10))
    }

    func testNorthUpMapAndStatsSwipes() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = ""
        app.launch()

        let compass = element("record.compass", in: app)
        XCTAssertTrue(compass.waitForExistence(timeout: 10))
        let heading = String(describing: compass.value)
        attach("Recording compass before rotation gesture", app: app)
        app.rotate(.pi / 2, withVelocity: 1)
        XCTAssertTrue(compass.exists)
        XCTAssertEqual(String(describing: compass.value), heading)
        attach("Recording compass after rotation gesture", app: app)

        let compactTime = element("record.duration", in: app)
        XCTAssertTrue(compactTime.waitForExistence(timeout: 5))
        let bottomStats = compactTime.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        bottomStats.press(forDuration: 0.08, thenDragTo: bottomStats.withOffset(CGVector(dx: 0, dy: -170)))
        let minimize = element("record.stats.minimize", in: app)
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        let distance = element("record.stats.distance", in: app)
        XCTAssertTrue(distance.exists)
        let expandedBody = distance.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        expandedBody.press(forDuration: 0.08, thenDragTo: expandedBody.withOffset(CGVector(dx: 0, dy: 180)))
        XCTAssertTrue(element("record.stats.expand", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(compass.exists)
        XCTAssertEqual(String(describing: compass.value), heading)

        tap("record.stats.expand", in: app)
        let header = element("record.duration", in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        header.press(forDuration: 0.08, thenDragTo: header.withOffset(CGVector(dx: 0, dy: 150)))
        XCTAssertTrue(element("record.stats.expand", in: app).waitForExistence(timeout: 5))
    }

    func testOfflineRecordingHistoryAndRecovery() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BETTER_RUN_BACKEND_URL"] = ""
        addUIInterruptionMonitor(withDescription: "System permission") { alert in
            for title in ["Allow While Using App", "Allow", "Don't Allow"] {
                let button = alert.buttons[title]
                if button.exists { button.tap(); return true }
            }
            return false
        }
        app.launch()
        startGPSRun(in: app, reviewBeltSetup: true)
        let duration = element("record.duration", in: app)
        let firstDuration = duration.label
        let changing = expectation(for: NSPredicate(format: "label != %@", firstDuration), evaluatedWith: duration)
        wait(for: [changing], timeout: 12)
        XCTAssertTrue(element("record.finish", in: app).isHittable)
        dragDrawer(in: app, offset: -220)
        XCTAssertTrue(app.staticTexts["Sensors"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["GPS"].exists)
        XCTAssertTrue(app.staticTexts["Heart rate"].exists)
        XCTAssertFalse(app.buttons["Find heart-rate belts"].exists)
        attach("Sensors during recording", app: app)
        dragDrawer(in: app, offset: 220)
        XCTAssertTrue(element("record.compass", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Center on current location"].waitForExistence(timeout: 5))
        XCTAssertFalse(element("record.state", in: app).exists)
        XCTAssertTrue(app.staticTexts["Run"].exists)
        attach("Recording map", app: app)

        let pauseFrame = element("record.pause", in: app).frame
        let finishFrame = element("record.finish", in: app).frame
        let expand = element("record.stats.expand", in: app)
        let compactButtonFrame = expand.frame
        tap("record.stats.expand", in: app)
        let minimize = element("record.stats.minimize", in: app)
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        XCTAssertLessThan(minimize.frame.minY, compactButtonFrame.minY)
        XCTAssertTrue(element("record.stats.distance", in: app).exists)
        XCTAssertTrue(app.staticTexts["Splits"].exists)
        XCTAssertFalse(element("record.compass", in: app).exists)
        XCTAssertEqual(element("record.pause", in: app).frame.maxY, pauseFrame.maxY, accuracy: 2)
        attach("Full-screen run stats", app: app)

        tap("record.pause", in: app)
        let resume = element("record.resume", in: app)
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        XCTAssertEqual(resume.label, "Resume")
        XCTAssertEqual(resume.frame.maxY, pauseFrame.maxY, accuracy: 2)
        XCTAssertTrue(element("record.finish", in: app).isHittable)
        XCTAssertEqual(element("record.finish", in: app).frame.maxY, finishFrame.maxY, accuracy: 2)
        attach("Paused full-screen stats", app: app)
        tap("record.stats.minimize", in: app)
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertEqual(expand.frame.minY, compactButtonFrame.minY, accuracy: 2)
        XCTAssertTrue(element("record.compass", in: app).exists)
        XCTAssertFalse(element("record.stats.distance", in: app).exists)
        XCTAssertTrue(app.staticTexts["Paused"].exists)
        attach("Paused map", app: app)
        tap("record.resume", in: app)
        XCTAssertTrue(element("record.pause", in: app).waitForExistence(timeout: 15))
        tap("record.stats.expand", in: app)
        tap("record.finish", in: app)
        XCTAssertTrue(element("record.save", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(element("record.discard", in: app).exists)
        let reviewBar = app.navigationBars["Review run"]
        XCTAssertTrue(reviewBar.exists)
        let sheetTop = reviewBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        sheetTop.press(forDuration: 0.08, thenDragTo: sheetTop.withOffset(CGVector(dx: 0, dy: 480)))
        XCTAssertTrue(element("record.resume", in: app).waitForExistence(timeout: 10))
        tap("record.finish", in: app)
        tap("record.review.back", in: app)
        let readyToResume = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: resume)
        wait(for: [readyToResume], timeout: 20)
        tap("record.resume", in: app)
        XCTAssertTrue(element("record.pause", in: app).waitForExistence(timeout: 15))
        tap("record.finish", in: app)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Review run"].waitForExistence(timeout: 10))
        XCTAssertTrue(element("detail.summary", in: app).waitForExistence(timeout: 15))
        attach("Review run before saving", app: app)
        let expandRoute = element("detail.expandRoute", in: app)
        // A stationary simulator can produce a saved run without a supported route.
        if expandRoute.exists {
            tap("detail.expandRoute", in: app)
            XCTAssertTrue(app.navigationBars["Route"].waitForExistence(timeout: 5))
            let fitMapButtons = app.buttons.matching(NSPredicate(format: "label == %@", "Fit map"))
            XCTAssertTrue(fitMapButtons.firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(fitMapButtons.allElementsBoundByIndex.contains(where: \.isHittable))
            XCTAssertFalse(app.segmentedControls["Route display"].exists)
            XCTAssertFalse(app.buttons["Offline trace"].exists)
            attach("Expanded route map", app: app)
            app.buttons["Done"].tap()
        } else {
            XCTAssertTrue(app.staticTexts["No route"].exists)
        }
        tap("detail.actions", in: app)
        let export = app.buttons["detail.export"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        XCTAssertEqual(export.label, "Export .fit")
        attach("Run actions", app: app)
        export.tap()
        let share = app.otherElements["ActivityListView"]
        XCTAssertTrue(share.waitForExistence(timeout: 15))
        attach("Export track file", app: app)
        // iOS puts the sheet at the top or the bottom. Tapping the other half closes it.
        let isAtTop = share.frame.midY < app.frame.midY
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: isAtTop ? 0.6 : 0.2)).tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 10))
        tap("record.save", in: app)
        XCTAssertTrue(element("record.start", in: app).waitForExistence(timeout: 15))
        XCTAssertTrue(element("record.stats.expand", in: app).exists)
        app.terminate()

        app.launch()
        XCTAssertTrue(element("record.start", in: app).waitForExistence(timeout: 15))
        tapTab("History", in: app)
        XCTAssertTrue(app.staticTexts["Sign in from Account to see your saved runs."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "history.run.")).firstMatch.exists)
        tapTab("Account", in: app)
        XCTAssertTrue(app.staticTexts["Recordings on this iPhone"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Sign in, then choose which recordings to add to History."].exists)
        let unassigned = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Import to this account")).firstMatch
        if !unassigned.exists { app.swipeUp() }
        XCTAssertTrue(unassigned.waitForExistence(timeout: 10))
        XCTAssertFalse(unassigned.isEnabled)
        attach("Local recording awaits explicit import", app: app)

        startGPSRun(in: app)
        let changed = expectation(for: NSPredicate(format: "label != %@", element("record.duration", in: app).label), evaluatedWith: element("record.duration", in: app))
        wait(for: [changed], timeout: 12)
        let beforeHistory = element("record.duration", in: app).label
        tapTab("History", in: app)
        XCTAssertTrue(app.staticTexts["Sign in from Account to see your saved runs."].waitForExistence(timeout: 10))
        tapTab("Record", in: app)
        XCTAssertTrue(element("record.pause", in: app).waitForExistence(timeout: 15))
        let stillRecording = expectation(for: NSPredicate(format: "label != %@", beforeHistory), evaluatedWith: element("record.duration", in: app))
        wait(for: [stillRecording], timeout: 12)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Recording interrupted"].waitForExistence(timeout: 15))
        attach("Interrupted recording", app: app)
        tap("record.finish", in: app)
        tap("record.discard", in: app)
        let discardAlert = app.alerts["Discard this run?"]
        XCTAssertTrue(discardAlert.waitForExistence(timeout: 5))
        discardAlert.buttons["Cancel"].tap()
        tap("record.discard", in: app)
        discardAlert.buttons["Discard run"].tap()
        XCTAssertTrue(element("record.start", in: app).waitForExistence(timeout: 15))
    }

    private func startGPSRun(in app: XCUIApplication, reviewBeltSetup: Bool = false) {
        tapTab("Record", in: app)
        XCTAssertTrue(element("record.duration", in: app).waitForExistence(timeout: 15))
        if reviewBeltSetup {
            attach("Before the run", app: app)
            tap("record.stats.expand", in: app)
            XCTAssertTrue(element("record.stats.distance", in: app).waitForExistence(timeout: 5))
            XCTAssertTrue(element("record.start", in: app).isHittable)
            tap("record.stats.minimize", in: app)
            XCTAssertFalse(app.staticTexts["Sensors"].exists)
            dragDrawer(in: app, offset: -220)
            XCTAssertTrue(app.staticTexts["Sensors"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["GPS"].exists)
            XCTAssertTrue(app.buttons["Find heart-rate belts"].waitForExistence(timeout: 5))
            attach("Connect a belt", app: app)
            tap("record.drawer", in: app)
        }
        let start = element("record.start", in: app)
        XCTAssertTrue(start.waitForExistence(timeout: 20), "Record should find GPS without tapping Retry GPS")
        XCTAssertEqual(start.label, "Start without heart rate")
        let enabled = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: start)
        wait(for: [enabled], timeout: 20)
        start.tap()
        XCTAssertTrue(element("record.pause", in: app).waitForExistence(timeout: 15))
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tapTab(_ title: String, in app: XCUIApplication) {
        let close = element("record.close", in: app)
        if close.exists {
            if title == "Record" { return }
            close.tap()
        }
        let target = app.tabBars.buttons[title]
        XCTAssertTrue(target.waitForExistence(timeout: 15), title)
        target.tap()
    }

    private func dragDrawer(in app: XCUIApplication, offset: CGFloat) {
        let handle = reveal("record.drawer", in: app)
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: offset)))
    }

    private func tap(_ identifier: String, in app: XCUIApplication) {
        reveal(identifier, in: app).tap()
    }

    @discardableResult
    private func reveal(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let target = element(identifier, in: app)
        _ = target.waitForExistence(timeout: 2)
        for _ in 0..<24 {
            if target.exists && target.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5), identifier)
        XCTAssertTrue(target.isHittable, identifier)
        return target
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
