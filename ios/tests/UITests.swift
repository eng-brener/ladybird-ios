// Drives the app in the simulator against www/, which reports what reached the page to the log of its server.
import XCTest

final class UITests: XCTestCase {
    func testBrowser() throws {
        let app = XCUIApplication(bundleIdentifier: "org.ladybird.ios")
        app.launchArguments = ["-OpenURL", "http://localhost:8123/index.html"]
        if let log = ProcessInfo.processInfo.environment["LADYBIRD_LOG"] { app.launchEnvironment["LADYBIRD_LOG"] = log }
        app.launch()
        sleep(8)
        let w = app.windows.firstMatch
        let top = w.frame.height * 0.0 + 62 // below the status bar
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: top + y)) }
        func shot(_ name: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
        shot("0-start")
        at(150, 168).tap(); sleep(1)
        at(150, 222).tap(); sleep(3); shot("1-keyboard")
        app.typeText("ola Mundo 1.\n"); sleep(2); shot("2-typed")
        at(150, 110).tap(); sleep(2)
        at(150, 276).tap(); sleep(2); shot("3-alert")
        if app.alerts.buttons["OK"].exists { app.alerts.buttons["OK"].tap() }; sleep(1)
        at(150, 330).tap(); sleep(2)
        if app.alerts.buttons["OK"].exists { app.alerts.buttons["OK"].tap() }; sleep(1)
        at(150, 384).tap(); sleep(2); shot("4-select")
        if app.buttons["dois"].exists { app.buttons["dois"].tap() }; sleep(2)
        at(100, 500).press(forDuration: 1.2); sleep(1); shot("5-menu")
        app.swipeDown(); if app.sheets.firstMatch.exists { at(100, 20).tap() }; sleep(1)
        at(60, 424).tap(); sleep(3); shot("6-two")
        app.buttons.matching(NSPredicate(format: "label IN {'Back','Voltar'}")).firstMatch.tap(); sleep(3)
        at(50, 472).tap(); sleep(4); shot("7-new-tab")
        app.buttons.matching(NSPredicate(format: "label IN {'Tabs','Abas'}")).firstMatch.tap(); sleep(2); shot("8-tabs")
        app.cells.firstMatch.tap(); sleep(2)
        at(200, 520).press(forDuration: 0.05, thenDragTo: at(200, 100)); sleep(3); shot("9-scrolled")
        let field = app.textFields["address"]; field.tap(); sleep(1)
        shot("10-editing"); app.typeText("https://example.com\n"); sleep(6); shot("11-address")
        // Tabs come and go: each one is a copy of the engine that is loaded and unloaded.
        let tabs = app.buttons.matching(NSPredicate(format: "label IN {'Tabs','Abas'}")).firstMatch
        for i in 0..<9 {
            tabs.tap(); sleep(1)
            app.navigationBars.buttons.firstMatch.tap(); sleep(2)
            field.tap(); sleep(1)
            app.typeText("http://localhost:8123/two.html?tab\(i)\n"); sleep(3)
        }
        shot("12-many")
        tabs.tap(); sleep(1); shot("13-tab-list")
        XCTAssertEqual(app.cells.count, 11, "tabs closed by themselves")
        // This one gave up its page meanwhile.
        app.cells.element(boundBy: 0).tap(); sleep(4); shot("13b-reloaded")
        tabs.tap(); sleep(1)
        for _ in 0..<9 {
            let cell = app.cells.element(boundBy: 1)
            cell.swipeLeft(); sleep(1)
            let close = app.buttons.matching(NSPredicate(format: "label IN {'Close','Fechar'}")).firstMatch
            if close.exists { close.tap() }; sleep(2)
        }
        shot("14-closed")
        app.navigationBars.buttons.element(boundBy: 1).tap(); sleep(2)
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(3); shot("15-landscape")
        XCUIDevice.shared.orientation = .portrait; sleep(2)
        XCUIDevice.shared.press(.home); sleep(3); app.activate(); sleep(3); shot("16-back")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
