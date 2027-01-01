import XCTest

/// Launching runs both sides of a transfer between friends (any mistake
/// crashes the app); then the seller answers a bid on the real screens.
final class FriendTransferTests: XCTestCase {

    func testFriendBidIsAnsweredByThePlayer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uitest-friend"]
        app.launch()
        let answer = app.buttons["Answer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 240), "The bid never showed")
        shot("1-banner")
        answer.tap()
        let accept = app.buttons["Accept"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 15), "No way to accept")
        shot("2-talks")
        app.swipeUp()
        shot("3-price")
        accept.tap()
        XCTAssertTrue(app.staticTexts["Agreed. Your friend is finishing the deal"].waitForExistence(timeout: 10), "Accepting did nothing")
        shot("4-accepted")
    }

    func testTwoPlayersShareAWorld() { runCheck("-uitest-together") }
    func testTwoPlayersMeetInA1v1() { runCheck("-uitest-duel") }

    /// The formation can be changed wherever a side is picked.
    func testFormationPicker() {
        for place in ["career", "damaged", "world", "duel"] {
            let app = XCUIApplication()
            app.launchArguments = ["-uitest-shape-\(place)"]
            app.launch()
            if place == "duel" {
                let team = app.buttons["Team"].firstMatch
                XCTAssertTrue(team.waitForExistence(timeout: 120), "No match day")
                team.tap()
                let edit = app.buttons["Manage Lineup"].firstMatch
                XCTAssertTrue(edit.waitForExistence(timeout: 10))
                for _ in 0..<5 where !edit.isHittable { app.swipeUp() }
                edit.tap()
            }
            let menu = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'Change formation'")).firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 120), "\(place): no formation picker")
            shot("shape-\(place)-1")
            for shape in ["4-5-1", "4-3-3"] {
                if menu.label.contains("Formation \(shape).") { continue }
                menu.tap()
                sleep(3)
                shot("shape-\(place)-2")
                let option = app.buttons[shape].firstMatch
                for _ in 0..<6 where !option.isHittable { app.swipeUp() }
                XCTAssertTrue(option.isHittable, "\(place): the list did not stay open")
                option.tap()
                sleep(3)
                XCTAssertTrue(menu.label.contains("Formation \(shape)."), "\(place): picked \(shape), shows \(menu.label)")
            }
            shot("shape-\(place)-3")
            app.terminate()
        }
    }

    /// Both devices run inside the app; any mistake crashes it with the reason.
    private func runCheck(_ argument: String) {
        let app = XCUIApplication()
        app.launchArguments = [argument]
        app.launch()
        let end = Date().addingTimeInterval(900)
        while Date() < end, app.state == .runningForeground {
            if app.staticTexts["CHECK PASSED"].waitForExistence(timeout: 5) { return }
        }
        XCTFail("The check did not pass; the reason is in the log")
    }

    /// Saved where the CI job can collect it.
    private func shot(_ name: String) {
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/touchline-shots/\(name).png"))
    }
}
