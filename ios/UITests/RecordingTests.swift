import XCTest

/// What happens to a run from Start until it is saved, discarded or recovered.
final class RecordingTests: JourneyTestCase {
    func testAReviewCanGoBackToTheRun() {
        app.launch()
        startGPSRun()
        tap("record.stats.expand")
        tap("record.finish")
        XCTAssertTrue(element("record.save").waitForExistence(timeout: 10))
        XCTAssertTrue(element("record.discard").exists)
        let reviewBar = app.navigationBars["Review run"]
        XCTAssertTrue(reviewBar.exists)
        let sheetTop = reviewBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        sheetTop.press(forDuration: 0.08, thenDragTo: sheetTop.withOffset(CGVector(dx: 0, dy: 480)))
        let resume = element("record.resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        tap("record.finish")
        tap("record.review.back")
        waitUntilEnabled(resume)
        tap("record.resume")
        XCTAssertTrue(element("record.pause").waitForExistence(timeout: 15))
        waitForTheClock()
    }

    func testAReviewSurvivesARelaunchAndExports() {
        // Norwegian distances have a decimal comma, on every screen.
        app.launchArguments += ["-AppleLocale", "nb_NO"]
        app.launch()
        startGPSRun()
        waitForTheClock()
        waitForDistance(matching: #"\d+,\d\d km"#)
        tap("record.finish")
        XCTAssertTrue(app.navigationBars["Review run"].waitForExistence(timeout: 10))

        relaunch()
        XCTAssertTrue(app.navigationBars["Review run"].waitForExistence(timeout: 10))
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 15))
        waitForDistance(matching: #"\d+,\d\d km"#)
        attach("Review run before saving")
        // The simulated route moves, so this run has one.
        tap("detail.expandRoute")
        XCTAssertTrue(app.navigationBars["Route"].waitForExistence(timeout: 5))
        let fitMap = app.buttons.matching(NSPredicate(format: "label == %@", "Fit map"))
        XCTAssertTrue(fitMap.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(fitMap.allElementsBoundByIndex.contains(where: \.isHittable))
        attach("Expanded route map")
        app.buttons["Done"].tap()

        tap("detail.actions")
        let export = app.buttons["detail.export"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        XCTAssertEqual(export.label, "Export .fit")
        attach("Run actions")
        export.tap()
        let share = app.otherElements["ActivityListView"]
        XCTAssertTrue(share.waitForExistence(timeout: 15))
        attach("Export track file")
        // iOS puts the sheet at the top or the bottom. Tapping the other half closes it.
        let isAtTop = share.frame.midY < app.frame.midY
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: isAtTop ? 0.6 : 0.2)).tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 10))
    }

    func testASavedRunIsKeptAcrossRelaunches() {
        app.launch()
        startGPSRun()
        waitForTheClock()
        tap("record.finish")
        tap("record.save")
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
        XCTAssertTrue(element("record.stats.expand").exists)

        relaunch()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
        tapTab("History")
        tap("unsynced.open")
        XCTAssertTrue(element("unsynced.run").waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "unsynced.run").count, 1)
        attach("Local recording is not synced")
        tap("unsynced.run")
        XCTAssertTrue(app.staticTexts["Not added to an account"].waitForExistence(timeout: 10))
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["unsynced.add"].exists)
    }

    func testRecordingContinuesBehindHistory() {
        app.launch()
        startGPSRun()
        waitForTheClock()
        let before = element("record.duration").label
        tapTab("History")
        XCTAssertFalse(element("unsynced.open").exists, "An unfinished run isn't waiting to sync")
        tapTab("Record")
        XCTAssertTrue(element("record.pause").waitForExistence(timeout: 15))
        XCTAssertNotEqual(element("record.duration").label, before)
        waitForTheClock()
    }

    func testAnInterruptedRunCanBeSaved() {
        app.launch()
        startGPSRun()
        tap("record.pause")
        tap("record.resume")
        XCTAssertTrue(element("record.pause").waitForExistence(timeout: 15))
        waitForTheClock()

        relaunch()
        XCTAssertTrue(app.staticTexts["Recording interrupted"].waitForExistence(timeout: 15))
        attach("Interrupted recording")
        tap("record.finish")
        XCTAssertTrue(app.navigationBars["Review run"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 15))
        tap("record.save")
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
        tapTab("History")
        tap("unsynced.open")
        XCTAssertTrue(element("unsynced.run").waitForExistence(timeout: 10))
    }

    func testDiscardingAsksFirstAndLeavesNothingBehind() {
        app.launch()
        startGPSRun()
        tap("record.finish")
        tap("record.discard")
        let alert = app.alerts["Discard this run?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(element("record.save").waitForExistence(timeout: 5))
        discardReviewedRun()

        relaunch()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
        tapTab("History")
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 10))
        XCTAssertFalse(element("unsynced.open").exists)
    }
}
