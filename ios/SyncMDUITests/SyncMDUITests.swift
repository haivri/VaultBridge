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

    func testLaunch() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertEqual(app.state, .runningForeground)
    }
}
