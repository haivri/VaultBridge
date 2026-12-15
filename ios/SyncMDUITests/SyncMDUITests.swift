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
        // One line while working: a spinner and a playful word. The plain
        // step is what VoiceOver reads, and what this test follows.
        let progress = app.descendants(matching: .any)["vault.syncProgress"]
        let title = app.staticTexts["vault.saveStatus"]
        let action = app.buttons["vault.nextAction"]
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        attach(app, "Initial sync")
        for number in [3, 5] {
            let predicate = NSPredicate(format: "value == %@", "Step \(number) of 5")
            wait(for: [expectation(for: predicate, evaluatedWith: progress)], timeout: 15)
            attach(app, "Step \(number)")
            XCTAssertFalse(progress.label.isEmpty)
            XCTAssertFalse(progress.label.hasSuffix("…"), "VoiceOver hears the plain step, not the playful word")
            XCTAssertLessThanOrEqual(title.frame.maxY, progress.frame.minY)
            XCTAssertLessThanOrEqual(progress.frame.maxY, action.frame.minY)
            XCTAssertLessThan(progress.frame.height, title.frame.height * 2.5, "The status is a single line")
            XCTAssertFalse(app.staticTexts["Step \(number) of 5"].exists, "No step counter on the card")
            XCTAssertFalse(action.isEnabled)
        }
        XCTAssertTrue(app.staticTexts["All saved — you’re all set"].waitForExistence(timeout: 15))
        XCTAssertFalse(progress.exists)
        XCTAssertTrue(action.isEnabled)
        attach(app, "Finished")
    }

    func testKeptBothIsMentionedAfterwardsAndOneTapKeepsOneVersion() {
        let app = XCUIApplication()
        app.launchArguments = ["-SyncSafetyUITest", "-SyncKeptBothUITest"]
        app.launch()
        let notice = app.staticTexts["vault.keptBoth"]
        if !notice.waitForExistence(timeout: 5) {
            // The dashboard mentions it too; open the vault from there.
            XCTAssertTrue(app.staticTexts["Kept both versions in 1 file"].waitForExistence(timeout: 20))
            let open = app.buttons["View vault"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 10)); open.tap()
        }
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertEqual(notice.label, "Kept both versions in 1 file")
        // Nothing is blocked: the ordinary action is still there to tap.
        let next = app.buttons["vault.nextAction"]
        XCTAssertTrue(next.exists)
        XCTAssertFalse(next.label.contains("Choose"))
        attach(app, "Kept both notice")

        app.buttons["vault.keptBoth.review"].tap()
        XCTAssertTrue(app.staticTexts["Note"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Both wordings are in the note'")).firstMatch.exists)
        attach(app, "Kept both review")
        app.buttons["Use this iPhone’s only"].tap()
        // The list is empty, so the sheet closes and the notice is gone.
        let gone = NSPredicate(format: "exists == false")
        wait(for: [expectation(for: gone, evaluatedWith: notice)], timeout: 15)
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        attach(app, "After choosing")
    }

    func testLaunch() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertEqual(app.state, .runningForeground)
    }
}
