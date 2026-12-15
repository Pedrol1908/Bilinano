// GPL-3.0 · Exercise AVKit through public accessibility controls on the simulator.
import XCTest

final class PlayerTests:XCTestCase {
    // No live service, real phone, login credentials, SMS or account is used.
    @MainActor func testSMSInput() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","--sms-input-check"]
        app.launch()
        let phone = app.textFields["sms-phone"]
        let send = app.buttons["sms-send"]
        let submit = app.buttons["passport-submit"]
        let code = app.textFields["sms-code"]
        XCTAssertTrue(phone.waitForExistence(timeout:30))
        XCTAssertFalse(send.isEnabled)
        phone.tap()
        phone.typeText("1730000000")
        XCTAssertFalse(send.isEnabled)
        phone.typeText("0")
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(app.staticTexts["sms-ticket-accepted"].waitForExistence(timeout:15))
        XCTAssertFalse(send.isEnabled)
        XCTAssertFalse(submit.isEnabled)
        code.tap()
        code.typeText("00001")
        XCTAssertFalse(submit.isEnabled)
        code.typeText("2")
        XCTAssertTrue(submit.isEnabled)
        phone.tap()
        phone.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(app.staticTexts["sms-ticket-accepted"].exists)
    }

    @MainActor func testWebSMSSubmit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","--sms-input-check","--sms-web-error"]
        app.launch()
        let phone = app.textFields["sms-phone"]
        XCTAssertTrue(phone.waitForExistence(timeout:30))
        phone.tap()
        phone.typeText("17300000000")
        app.buttons["sms-send"].tap()
        XCTAssertTrue(app.staticTexts["sms-ticket-accepted"].waitForExistence(timeout:15))
        let code = app.textFields["sms-code"]
        code.tap()
        code.typeText("000012")
        let submit = app.buttons["passport-submit"]
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        let error = app.staticTexts["passport-error"]
        XCTAssertTrue(error.waitForExistence(timeout:15))
        XCTAssertTrue(error.label.contains("网页提交验证码") && error.label.contains("86005"))
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(app.buttons["sms-send"].isEnabled)
    }

    @MainActor func testPlayerSurface() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","--surface-check","-playerControlsTimeout","30"]
        app.launch()
        defer {
            // Preserve the actual frame on failure, even before the first control is found.
            if (testRun?.failureCount ?? 0) > 0 {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("surface-diagnostic.png"))
            }
        }
        let play = app.buttons["pai-play"]
        let found = play.waitForExistence(timeout:35)
        if !found {
            print("Local playback UI buttons",app.buttons.allElementsBoundByIndex.map { $0.identifier + " " + $0.label })
            print("Cached sample unavailable",app.staticTexts["上游样本尚未缓存"].exists)
        }
        XCTAssertTrue(found)
        if play.label == "暂停" { play.tap() }
        func expectPlayLabel(_ label:String) {
            let predicate = NSPredicate(format:"label == %@",label)
            let change = XCTNSPredicateExpectation(predicate:predicate,object:play)
            XCTAssertEqual(XCTWaiter.wait(for:[change],timeout:6),.completed)
        }
        expectPlayLabel("播放")
        let expand = app.buttons["pai-expand"]
        XCTAssertTrue(expand.waitForExistence(timeout:8))
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-inline.png"))
        expand.tap()
        let tools = app.buttons["full-screen-tools"]
        XCTAssertTrue(tools.waitForExistence(timeout:10))
        func expectGeometry(wide:Bool) {
            let predicate = NSPredicate { _,_ in
                let frame = app.frame
                return wide ? frame.width > frame.height : frame.height > frame.width
            }
            let geometry = XCTNSPredicateExpectation(predicate:predicate,object:app)
            XCTAssertEqual(XCTWaiter.wait(for:[geometry],timeout:12),.completed)
        }
        expectGeometry(wide:true)
        play.tap()
        expectPlayLabel("暂停")
        play.tap()
        expectPlayLabel("播放")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-expanded.png"))
        let panel = app.buttons["pai-drawer"]
        XCTAssertTrue(panel.waitForExistence(timeout:10))
        panel.tap()
        let middle = app.buttons["drawer-chapter-8"]
        XCTAssertTrue(middle.waitForExistence(timeout:10))
        XCTAssertTrue(middle.isHittable)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-drawer.png"))
        middle.tap()
        XCTAssertTrue(middle.waitForNonExistence(timeout:8))
        let clock = app.staticTexts["pai-clock"]
        let arrived = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label BEGINSWITH %@", "00:08"),object:clock)
        XCTAssertEqual(XCTWaiter.wait(for:[arrived],timeout:8),.completed)
        expectPlayLabel("播放")
        expand.tap()
        XCTAssertTrue(tools.waitForNonExistence(timeout:8))
        expectGeometry(wide:false)
        XCTAssertTrue(play.exists)
        XCTAssertEqual(app.state,.runningForeground)
    }

    @MainActor func testBilingualFullScreen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(en)","-AppleLocale","en_US","--ci-preview","--subtitles"]
        let capture = FileManager.default.temporaryDirectory.appendingPathComponent("bilipai-subtitles-captured")
        try? FileManager.default.removeItem(at:capture)
        app.launch()
        let heading = app.staticTexts["subtitle-probe"]
        XCTAssertTrue(heading.waitForExistence(timeout:25))
        let button = app.buttons["Fullscreen Button"]
        if !button.exists {
            app.coordinate(withNormalizedOffset:CGVector(dx:0.27,dy:0.18)).tap()
        }
        // Resolve and tap immediately. AVKit auto-hides the transport controls.
        button.tap()
        let fullTools = app.buttons["full-screen-tools"]
        XCTAssertTrue(fullTools.waitForExistence(timeout:10))
        // The app checks the AVKit delegate callback and both playback clocks.
        // Keep it in the foreground until the simctl screenshot and process sample.
        // A busy simulator can take over 12 seconds to return a screenshot.
        // simctl acknowledges only after the process and the screenshot were recorded.
        for _ in 0..<60 {
            if FileManager.default.fileExists(atPath:capture.path) { break }
            sleep(1)
        }
        XCTAssertEqual(app.state,.runningForeground)
        func openTools() {
            // Refresh the visibility window even when we found the button
            // near the end of the previous one. Tap away from AVKit controls.
            app.coordinate(withNormalizedOffset:CGVector(dx:0.32,dy:0.30)).tap()
            if !fullTools.exists { XCTAssertTrue(fullTools.waitForExistence(timeout:8)) }
            fullTools.tap()
        }
        openTools()
        let speeds = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "播放倍速")).firstMatch
        XCTAssertTrue(speeds.waitForExistence(timeout:10))
        speeds.tap()
        let rate = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "1.25×")).firstMatch
        XCTAssertTrue(rate.waitForExistence(timeout:8))
        rate.tap()
        XCTAssertEqual(fullTools.value as? String,"1.25×")
        openTools()
        let chapters = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "视频章节")).firstMatch
        XCTAssertTrue(chapters.waitForExistence(timeout:10))
        chapters.tap()
        let middle = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@ AND label CONTAINS %@", "00:08","中段")).firstMatch
        XCTAssertTrue(middle.waitForExistence(timeout:8))
        middle.tap()
        XCTAssertTrue(middle.waitForNonExistence(timeout:8))
        func tapOption(_ name:String) {
            let entry = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@",name)).firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout:10))
            entry.tap()
        }
        openTools()
        tapOption("画面比例")
        tapOption("等高")
        XCTAssertTrue(fullTools.waitForExistence(timeout:8))
        openTools()
        tapOption("锁定全屏操作")
        XCTAssertTrue(fullTools.waitForNonExistence(timeout:8))
        let unlock = app.buttons["full-screen-unlock"]
        // A tap on the shield shows the unlock affordance again after its timeout.
        app.coordinate(withNormalizedOffset:CGVector(dx:0.64,dy:0.57)).tap()
        XCTAssertTrue(unlock.waitForExistence(timeout:5))
        unlock.tap()
        XCTAssertTrue(unlock.waitForNonExistence(timeout:8))
        // Unlock must restore the settings button without a second tap.
        XCTAssertTrue(fullTools.waitForExistence(timeout:8))
        fullTools.tap()
        XCTAssertTrue(speeds.waitForExistence(timeout:8))
        XCTAssertEqual(app.state,.runningForeground)
    }
}
