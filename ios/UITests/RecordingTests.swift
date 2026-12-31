import XCTest

/// What happens to a run from Start until it is saved, discarded or recovered.
final class RecordingTests: JourneyTestCase {
    func testAReviewCanGoBackToTheRun() {
        app.launch()
        startGPSRun()
        pullCard("record.distance", -520)
        tap("record.finish")
        XCTAssertTrue(element("record.save").waitForExistence(timeout: 10))
        XCTAssertTrue(element("record.discard").exists)
        tap("record.review.back")
        let resume = element("record.resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Paused"].exists)
        tap("record.finish")
        XCTAssertTrue(element("record.save").waitForExistence(timeout: 10))
        // Going to History and back shows the review again.
        tap("record.review.back")
        tapTab("History")
        tapTab("Record")
        XCTAssertTrue(element("record.save").waitForExistence(timeout: 10))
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
        XCTAssertTrue(element("record.save").waitForExistence(timeout: 10))

        relaunch()
        XCTAssertTrue(element("record.save").waitForExistence(timeout: 10))
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 15))
        waitForDistance(matching: #"\d+,\d\d km"#)
        attach("Review run before saving")
        XCTAssertEqual(element("record.aim").label, "Show the whole route")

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
        saveReviewedRun()
        XCTAssertTrue(element("unsynced.open").waitForExistence(timeout: 10), "The run should be in the History that Done opens")
        tapTab("Record")
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15), "Record should be ready for the next run")

        relaunch()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 15))
        tapTab("History")
        tap("unsynced.open")
        XCTAssertTrue(element("unsynced.run").waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "unsynced.run").count, 1)
        attach("Local recording is not synced")
        // Record opens on top of any page that shows the tabs, and leads back to it.
        app.tabBars.buttons["Record"].tap()
        XCTAssertTrue(element("record.start").waitForExistence(timeout: 5))
        leaveRecord()
        XCTAssertTrue(element("unsynced.run").waitForExistence(timeout: 5))
        tap("unsynced.run")
        XCTAssertTrue(app.staticTexts["Not added to an account"].waitForExistence(timeout: 10))
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["unsynced.add"].exists)
        XCTAssertTrue(element("detail.route").exists, "The simulated route moves, so this run has one")
        attach("Saved run")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "The tab bar would shine through the card")
        // The card belongs to the page, so it leaves with it.
        pullCard("detail.summary", -520)
        XCTAssertTrue(element("detail.splits").waitForExistence(timeout: 5))
        attach("Saved run with the card up")
        pullCard("detail.summary", 300)
        // A swipe back that is let go too early keeps the page, and its card.
        swipeBack(to: 0.25, velocity: 150, hold: 0.8)
        XCTAssertTrue(element("detail.fitRoute").isHittable)
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element("detail.summary").waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["Record"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("unsynced.run").isHittable)
        // A quick swipe back has to work too, although the card is in front of the page.
        tap("unsynced.run")
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 15))
        swipeBack(to: 0.5, velocity: 2000)
        XCTAssertTrue(element("detail.summary").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("unsynced.run").isHittable)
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
        XCTAssertFalse(app.tabBars.firstMatch.exists, "The tab bar would shine through the card")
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
        XCTAssertTrue(element("detail.summary").waitForExistence(timeout: 15))
        saveReviewedRun()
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
