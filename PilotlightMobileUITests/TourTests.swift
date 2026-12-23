import XCTest

/// Walks through the app and the widget picker against real Macs, attaching screenshots.
/// Needs a pairing link: TEST_RUNNER_PAIR_LINK='pilotlight://pair?…' xcodebuild test -scheme PilotlightTour …
final class TourTests: XCTestCase {
    private var link: String { ProcessInfo.processInfo.environment["PAIR_LINK"] ?? "" }

    /// One of the machines it should find.
    private var server: String { ProcessInfo.processInfo.environment["TOUR_SERVER"] ?? "" }

    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipIf(link.isEmpty || server.isEmpty, "Set TEST_RUNNER_PAIR_LINK and TEST_RUNNER_TOUR_SERVER")
    }

    @MainActor private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor func testTour() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication()
        // What has been delivered so far: pull down Notification Center.
        XCUIDevice.shared.press(.home)
        sleep(1)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.001))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)))
        sleep(2)
        shot("0-notifications")
        XCUIDevice.shared.press(.home)
        app.launchArguments = ["-pair", link] + (ProcessInfo.processInfo.environment["TOUR_ARGS"] ?? "").split(separator: " ").map(String.init)
        app.launch()
        let allow = springboard.alerts.buttons["Allow"]
        while allow.waitForExistence(timeout: 5) { allow.tap() }
        sleep(8)
        shot("1-servers")
        app.buttons["Sort and Group"].firstMatch.tap()
        sleep(1)
        shot("1-menu")
        app.buttons["Edit Names, Groups and Order…"].firstMatch.tap()
        sleep(2)
        XCTAssertTrue(app.buttons[server].firstMatch.waitForExistence(timeout: 20), "It never connected")
        shot("1-arrange")
        // Rename a machine, see it change, then put its own name back.
        let row = app.buttons[server].firstMatch
        row.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, server)
        field.typeText(" box")
        shot("1-rename")
        app.alerts.buttons["Rename"].tap()
        let renamed = app.buttons["\(server) box"].firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 5))
        shot("1-renamed")
        sleep(1)
        renamed.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        sleep(1)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: server.count + 6))
        sleep(2) // The keyboard moves the alert as it slides in.
        shot("1-cleared")
        app.alerts.buttons["Rename"].tap()
        sleep(2)
        shot("1-restored")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        shot("1-restored")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        let chosen = app.staticTexts[server].firstMatch
        if !chosen.isHittable { app.swipeUp() }
        chosen.tap()
        sleep(6)
        shot("2-server")
        app.swipeUp(); sleep(1); shot("3-server")
        app.swipeUp(); sleep(1); shot("4-server")
        app.swipeUp(); sleep(1); shot("5-server")
        for tab in ["Media", "Internet", "Alerts", "Settings"] {
            app.tabBars.buttons[tab].tap()
            sleep(3)
            shot("6-\(tab)")
            if tab == "Media" || tab == "Internet" { app.swipeUp(); sleep(1); shot("6-\(tab)-2") }
        }
    }

    /// Folds a group away and drags machines and groups around. Needs three or more Linux machines and a Mac.
    @MainActor func testDragging() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication()
        app.launchArguments = ["-pair", link]
        app.launch()
        let allow = springboard.alerts.buttons["Allow"]
        while allow.waitForExistence(timeout: 5) { allow.tap() }
        sleep(8)
        app.buttons["Sort and Group"].firstMatch.tap()
        app.buttons["Type of Machine"].firstMatch.tap()
        sleep(1)
        func title(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND value IN {'Collapsed', 'Expanded'}", name)).firstMatch
        }
        func isAbove(_ a: XCUIElement, _ b: XCUIElement) -> Bool { a.frame.minY < b.frame.minY }
        func drag(_ a: XCUIElement, to b: XCUIElement) {
            a.press(forDuration: 0.7, thenDragTo: b, withVelocity: 300, thenHoldForDuration: 1)
            sleep(2)
        }
        let kinds = ["Mac Desktops", "Mac Laptops", "Linux"].map(title).filter(\.exists)
        for kind in kinds where kind.value as? String == "Expanded" { kind.tap(); sleep(1) }
        shot("d-1-collapsed")
        for kind in kinds { XCTAssertEqual(kind.value as? String, "Collapsed") }

        let linux = title("Linux"), first = kinds.min { $0.frame.minY < $1.frame.minY }!
        if first.label != linux.label {
            drag(linux, to: first)
            shot("d-2-group-moved")
            XCTAssertTrue(isAbove(linux, title("Mac Desktops")))
        }
        linux.tap()
        sleep(1)
        shot("d-3-expanded")
        let cards = app.buttons.matching(NSPredicate(format: "label CONTAINS 'CPU' AND label CONTAINS ' GB'"))
        func name(_ i: Int) -> String { cards.element(boundBy: i).label.components(separatedBy: ",")[0] }
        let (top, second) = (name(0), name(1))
        let upper = CGVector(dx: 0.5, dy: 0.15)
        cards.element(boundBy: 1).coordinate(withNormalizedOffset: upper)
            .press(forDuration: 0.6, thenDragTo: cards.element(boundBy: 0).coordinate(withNormalizedOffset: upper), withVelocity: 300, thenHoldForDuration: 1)
        sleep(2)
        shot("d-4-machine-dragged")
        XCTAssertEqual(name(0), second)
        // And back, with the menu.
        cards.element(boundBy: 0).press(forDuration: 1.5)
        shot("d-4-menu")
        app.buttons["Move Down"].firstMatch.tap()
        sleep(2)
        XCTAssertEqual(name(0), top)
        cards.element(boundBy: 0).tap()
        sleep(2)
        shot("d-5-opened")
    }

    /// First launch: a pairing link (as from the Camera app) asks before connecting. Needs a fresh install.
    @MainActor func testPairingFromLink() throws {
        let app = XCUIApplication()
        app.launch()
        try XCTSkipUnless(app.staticTexts["Pilotlight"].waitForExistence(timeout: 5), "Already paired")
        app.open(URL(string: link)!)
        let connect = app.alerts.buttons["Connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        while allow.waitForExistence(timeout: 5) { allow.tap() }
        XCTAssertTrue(app.staticTexts[server].waitForExistence(timeout: 15))
    }

    @MainActor func testWidgets() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        sleep(1)
        springboard.swipeLeft()
        sleep(1)
        for (index, name) in ["All Servers", "One Server", "Media", "Internet"].enumerated() {
            let empty = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
            empty.press(forDuration: 2)
            let edit = springboard.buttons["Edit"]
            shot("w-\(index)a")
            if edit.waitForExistence(timeout: 4) { edit.tap() }
            shot("w-\(index)b")
            let add = springboard.buttons["Add Widget"]
            if add.waitForExistence(timeout: 4) { add.tap() }
            let search = springboard.searchFields.firstMatch
            guard search.waitForExistence(timeout: 6) else { shot("w-nosearch-\(name)"); print(springboard.debugDescription); return }
            shot("w-\(index)c")
            search.tap()
            search.typeText("Pilotlight")
            sleep(2)
            let cell = springboard.collectionViews.cells.containing(NSPredicate(format: "label CONTAINS 'Pilotlight'")).firstMatch
            if cell.waitForExistence(timeout: 4) { cell.tap() } else { springboard.staticTexts["Pilotlight"].firstMatch.tap() }
            sleep(2)
            for _ in 0..<(index == 0 ? 1 : index == 1 ? 6 : index == 2 ? 9 : 11) { springboard.swipeLeft(); usleep(500_000) }
            shot("w-picker-\(name)")
            springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch.tap()
            sleep(2)
            XCUIDevice.shared.press(.home)
            sleep(2)
        }
        sleep(15)
        shot("w-home")
    }
}
