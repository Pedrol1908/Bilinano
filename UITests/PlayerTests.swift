// GPL-3.0 · Exercise AVKit through public accessibility controls on the simulator.
import XCTest

final class PlayerTests:XCTestCase {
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
        // The app checks the AVKit delegate callback and both playback clocks.
        // Keep it in the foreground until the simctl screenshot and process sample.
        // A busy simulator can take over 12 seconds to return a screenshot.
        // simctl acknowledges only after the process and the screenshot were recorded.
        for _ in 0..<60 {
            if FileManager.default.fileExists(atPath:capture.path) { break }
            sleep(1)
        }
        XCTAssertEqual(app.state,.runningForeground)
    }
}
