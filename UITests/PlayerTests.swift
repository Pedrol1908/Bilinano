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
        let match = NSPredicate(format:"label CONTAINS[c] 'full screen' OR label CONTAINS[c] 'fullscreen' OR label CONTAINS '全屏' OR identifier CONTAINS[c] 'fullscreen'")
        let button = app.buttons.matching(match).firstMatch
        sleep(2)
        for _ in 0..<3 {
            if button.exists && button.isHittable { break }
            app.coordinate(withNormalizedOffset:CGVector(dx:0.27,dy:0.18)).tap()
            if button.waitForExistence(timeout:2) && button.isHittable { break }
        }
        if !button.exists || !button.isHittable {
            print("AVKit buttons",app.buttons.allElementsBoundByIndex.map { $0.label + " / " + $0.identifier })
            XCTFail("AVKit full-screen button unavailable")
            return
        }
        button.tap()
        // The app checks the AVKit delegate callback and both playback clocks.
        // Keep it in the foreground until the simctl screenshot and process sample.
        sleep(12)
        XCTAssertEqual(app.state,.runningForeground)
    }
}
