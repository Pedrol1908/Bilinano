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
        if !fullTools.exists {
            app.coordinate(withNormalizedOffset:CGVector(dx:0.35,dy:0.55)).tap()
        }
        XCTAssertTrue(fullTools.waitForExistence(timeout:8))
        fullTools.tap()
        let speeds = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "播放倍速")).firstMatch
        XCTAssertTrue(speeds.waitForExistence(timeout:10))
        speeds.tap()
        let rate = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "1.25×")).firstMatch
        XCTAssertTrue(rate.waitForExistence(timeout:8))
        rate.tap()
        XCTAssertEqual(fullTools.value as? String,"1.25×")
        if !fullTools.exists {
            app.coordinate(withNormalizedOffset:CGVector(dx:0.35,dy:0.55)).tap()
        }
        XCTAssertTrue(fullTools.waitForExistence(timeout:8))
        fullTools.tap()
        let chapters = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "视频章节")).firstMatch
        XCTAssertTrue(chapters.waitForExistence(timeout:10))
        chapters.tap()
        let middle = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@ AND label CONTAINS %@", "00:08","中段")).firstMatch
        XCTAssertTrue(middle.waitForExistence(timeout:8))
        middle.tap()
        XCTAssertTrue(middle.waitForNonExistence(timeout:8))
        func openTools() {
            if !fullTools.exists {
                app.coordinate(withNormalizedOffset:CGVector(dx:0.32,dy:0.55)).tap()
            }
            XCTAssertTrue(fullTools.waitForExistence(timeout:8))
            fullTools.tap()
        }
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
        app.coordinate(withNormalizedOffset:CGVector(dx:0.32,dy:0.55)).tap()
        XCTAssertTrue(fullTools.waitForExistence(timeout:8))
        XCTAssertEqual(app.state,.runningForeground)
    }
}
