// GPL-3.0 · Exercise AVKit through public accessibility controls on the simulator.
import XCTest

final class PlayerTests:XCTestCase {
    @MainActor func testBilingualFullScreen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(en)","-AppleLocale","en_US","--ci-preview","--subtitles"]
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
        sleep(12)
        XCTAssertEqual(app.state,.runningForeground)
    }
}
