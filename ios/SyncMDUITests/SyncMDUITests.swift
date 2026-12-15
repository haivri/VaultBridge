import XCTest

final class SyncMDUITests: XCTestCase {
    /// Opens the practice vault and taps its one primary action.
    private func openPrimaryAction(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-SyncSafetyUITest"] + arguments
        app.launch()
        let next = app.buttons["vault.nextAction"]
        if !next.waitForExistence(timeout: 5) {
            let open = app.buttons["Review"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 20)); open.tap()
        }
        XCTAssertTrue(next.waitForExistence(timeout: 10)); next.tap()
        return app
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testConflictCardExplainsTheClashAndOneTapFinishesSyncing() {
        let app = openPrimaryAction([])
        let title = app.staticTexts["card.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Note")
        XCTAssertTrue(app.staticTexts["card.what"].label.contains("both changed the same lines"))
        // Only the line both devices reworded is shown; the rest is already combined.
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Meet at 5pm'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Meet at 4pm'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Bring notes'")).firstMatch.exists)
        attach(app, "Conflict card")
        app.buttons["card.keepOther.0"].tap()
        // No confirm step: the choice saves, uploads and closes the card.
        let next = app.buttons["vault.nextAction"]
        let done = NSPredicate(format: "label == 'Sync now' AND hittable == true")
        wait(for: [expectation(for: done, evaluatedWith: next)], timeout: 30)
        attach(app, "After the choice")
    }

    func testTaskClashKeepsTheTickAndAsksOnlyAboutTheWording() {
        let app = openPrimaryAction(["-SyncTaskConflictUITest"])
        XCTAssertTrue(app.staticTexts["card.title"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Stretch for 10 minutes'")).firstMatch.exists)
        // The Walk task was ticked on one device only, so it is not a question.
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Walk'")).firstMatch.exists)
        attach(app, "Task conflict card")
        app.buttons["card.keepPhone.0"].tap()
        let next = app.buttons["vault.nextAction"]
        wait(for: [expectation(for: NSPredicate(format: "label == 'Sync now' AND hittable == true"), evaluatedWith: next)], timeout: 30)
    }

    func testDetailedToolsStayReachableFromTheCard() {
        let app = openPrimaryAction([])
        let more = app.buttons["card.moreOptions"]
        XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
        XCTAssertTrue(app.buttons["conflict.mergeOneFile"].waitForExistence(timeout: 10))
    }

    func testBeforeSavingCheckKeepsThePhoneVersionWithOneTap() {
        let app = openPrimaryAction(["-SyncRecoveryUITest"])
        XCTAssertTrue(app.staticTexts["safety.title"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Time 12:00'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["Pick lines to bring back"].exists)
        attach(app, "Before saving check")
        app.buttons["safety.keep"].tap()
        let next = app.buttons["vault.nextAction"]
        wait(for: [expectation(for: NSPredicate(format: "label == 'Sync now' AND hittable == true"), evaluatedWith: next)], timeout: 30)
    }

    func testStartupSyncLayout() {
        checkStartupSyncLayout()
    }

    func testStartupSyncLayoutWithLargeText() {
        checkStartupSyncLayout(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    }

    private func checkStartupSyncLayout(_ arguments: [String] = []) {
        let app = XCUIApplication()
        app.launchArguments = ["-SyncSafetyUITest", "-SyncStartupUITest", "-SyncProgressUITest"] + arguments
        app.launch()
        let stage = app.staticTexts["vault.syncProgress.stage"]
        let title = app.staticTexts["vault.saveStatus"]
        let activity = app.staticTexts["vault.syncProgress.activity"]
        let bar = app.progressIndicators["vault.syncProgress"]
        let action = app.buttons["vault.nextAction"]
        XCTAssertTrue(stage.waitForExistence(timeout: 10))
        attach(app, "Initial sync")
        for number in [3, 5] {
            let predicate = NSPredicate(format: "label == %@", "Step \(number) of 5")
            wait(for: [expectation(for: predicate, evaluatedWith: stage)], timeout: 15)
            attach(app, "Step \(number)")
            let stepFrame = stage.frame
            let barFrame = bar.frame
            let activityFrame = activity.frame
            XCTAssertLessThanOrEqual(title.frame.maxY, min(stepFrame.minY, barFrame.minY))
            XCTAssertLessThanOrEqual(stepFrame.maxX, barFrame.minX)
            XCTAssertLessThanOrEqual(max(stepFrame.maxY, barFrame.maxY), activityFrame.minY)
            XCTAssertLessThanOrEqual(activityFrame.maxY, action.frame.minY)
            XCTAssertFalse(action.isEnabled)
        }
        XCTAssertTrue(app.staticTexts["All saved — you’re all set"].waitForExistence(timeout: 15))
        XCTAssertFalse(stage.exists)
        XCTAssertFalse(activity.exists)
        XCTAssertTrue(action.isEnabled)
        attach(app, "Finished")
    }

    func testLaunch() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertEqual(app.state, .runningForeground)
    }
}
