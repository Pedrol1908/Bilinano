// GPL-3.0 · Exercise AVKit through public accessibility controls on the simulator.
import XCTest
import UIKit

final class PlayerTests:XCTestCase {
    // Finish rotation and stop the AVKit scene while its XCTest runner still
    // owns it. This keeps the next cold launch independent of teardown.
    @MainActor private func closeLandscapeSession(_ app:XCUIApplication) {
        XCTAssertEqual(app.state,.runningForeground)
        app.terminate()
        XCTAssertTrue(app.wait(for:.notRunning,timeout:15))
    }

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

    // The offline XML has a white scrolling pair (501/502, merged, expires
    // by 7.2 s) and a cyan mode 7 row (503, 1...19 s). Measure the finished
    // screen, not the rows scheduled for a Canvas or the host's work mode.
    private struct BulletFrame {
        let ordinary,advanced,position:Double
    }
    @MainActor private func bulletFrame(_ name:String,clock:String,size:CGSize) throws -> BulletFrame {
        let screen = XCUIScreen.main.screenshot()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("player-dm-" + name + ".png")
        let png = screen.pngRepresentation
        try png.write(to:file)
        let image = try XCTUnwrap(UIImage(data:png))
        XCTAssertGreaterThan(size.width,size.height)
        // The PNG may be portrait with EXIF orientation 8. UIKit applies
        // orientation before sampling at one pixel per point on any device.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let normalized = UIGraphicsImageRenderer(size:size,format:format).image { _ in
            image.draw(in:CGRect(origin:.zero,size:size))
        }
        let frame = try XCTUnwrap(normalized.cgImage)
        // Use fractions of the landscape screen. Both lanes are above the
        // transport buttons and below the title bar in this local fixture.
        func band(_ y:CGFloat,_ height:CGFloat,cyan:Bool) throws -> (coverage:Double,x:Double) {
            let rect = CGRect(x:size.width*0.1,y:size.height*y,width:size.width*0.8,height:size.height*height)
            let crop = try XCTUnwrap(frame.cropping(to:rect.integral))
            let w = crop.width,h = crop.height
            let colors = try XCTUnwrap(CGColorSpace(name:CGColorSpace.sRGB))
            let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let raster = try XCTUnwrap(CGContext(data:nil,width:w,height:h,bitsPerComponent:8,
                bytesPerRow:w*4,space:colors,bitmapInfo:flags))
            raster.draw(crop,in:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)))
            defer { withExtendedLifetime(raster) {} }
            let bytes = try XCTUnwrap(raster.data).assumingMemoryBound(to:UInt8.self)
            var sum = 0,count = 0
            for i in 0..<(w*h) {
                let r = Int(bytes[i*4]),g = Int(bytes[i*4+1]),b = Int(bytes[i*4+2])
                // Separate the two glyph colors from the saturated blue video.
                let match = cyan ? g > r*2 && g*4 > b*3 && b*4 > g*3 && b+g > 340 :
                    min(r,g,b)*4 > max(r,g,b)*3 && r+g+b > 510
                if match { sum += i % w; count += 1 }
            }
            return (Double(count)/Double(w*h),Double(sum)/Double(max(1,count)*w))
        }
        let text = try band(0.11,0.10,cyan:false)
        let path = try band(0.255,0.21,cyan:true)
        print("Danmaku screen",name,clock,"white",text.coverage,"cyan",path.coverage,"x",path.x)
        XCTAssertTrue((0.001...0.15).contains(path.coverage),"Missing or obscured mode 7 row at " + name)
        return BulletFrame(ordinary:text.coverage,advanced:path.coverage,position:path.x)
    }

    @MainActor func testPlayerSurface() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","-hideCenterPlayback","NO","--surface-check","-playerControlsTimeout","30","-videoFreeDragReturn","YES","-speedGesture","2","-screenDrags","YES","-pinchZoomSnapAndBadgeEnabled","YES",
                               "-danmaku","YES","-dmAdvanced","YES","-dmColor","NO","-dmScroll","NO",
                               "-dmDuration","7","-dmOffset","0","-dmMerge","YES","-dmSuppress","0"]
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
        func diagnosePlay(_ reason:String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(
                to:FileManager.default.temporaryDirectory.appendingPathComponent("surface-diagnostic.png"))
            print("Surface control",reason,"app",app.frame,"buttons",app.buttons.matching(identifier:"pai-play").count)
            if play.exists { print("Surface state",play.label,play.frame,play.isHittable) }
        }
        func expectPlayLabel(_ label:String,file:StaticString = #filePath,line:UInt = #line) {
            let predicate = NSPredicate(format:"label == %@",label)
            let change = XCTNSPredicateExpectation(predicate:predicate,object:play)
            let result = XCTWaiter.wait(for:[change],timeout:6)
            if result != .completed { diagnosePlay("expected " + label) }
            XCTAssertEqual(result,.completed,file:file,line:line)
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
        // The window can rotate before the SwiftUI button reaches its final
        // hit target. Require two stable observations, then send one tap.
        var previousFrame:CGRect?
        let centered = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard app.buttons.matching(identifier:"pai-play").count == 1,
                  play.isHittable,play.label == "播放" else { previousFrame = nil; return false }
            let frame = play.frame
            let window = app.frame
            guard window.width > window.height,frame.width >= 44,frame.height >= 44,
                  abs(frame.midX - window.midX) < 32,abs(frame.midY - window.midY) < 48 else {
                previousFrame = nil
                return false
            }
            defer { previousFrame = frame }
            guard let before = previousFrame else { return false }
            return abs(before.midX - frame.midX) <= 1 && abs(before.midY - frame.midY) <= 1
        },object:app)
        let settled = XCTWaiter.wait(for:[centered],timeout:12)
        if settled != .completed { diagnosePlay("fullscreen button not stable") }
        XCTAssertEqual(settled,.completed)
        let clock = app.staticTexts["pai-clock"]
        func waitForPausedFrame(_ seconds:Int) {
            let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "settled-\(seconds)"),object:clock)
            let result = XCTWaiter.wait(for:[ready],timeout:10)
            if result != .completed { diagnosePlay("paused audio, video or viewport not ready at \(seconds)") }
            XCTAssertEqual(result,.completed)
        }
        waitForPausedFrame(3)
        let startClock = clock.label
        XCTAssertTrue(startClock.hasPrefix("00:03") || startClock.hasPrefix("00:02"),"Expected the initial 3 s seek")
        let opening = try bulletFrame("opening",clock:startClock,size:app.frame.size)
        XCTAssertTrue((0.001...0.15).contains(opening.ordinary),"Missing white merged scrolling row at opening")
        XCTAssertTrue((0.2...0.5).contains(opening.position),"Mode 7 must begin on the left")
        print("Surface ready for one tap",play.frame,app.frame)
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
        let arrived = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label BEGINSWITH %@", "00:08"),object:clock)
        XCTAssertEqual(XCTWaiter.wait(for:[arrived],timeout:8),.completed)
        expectPlayLabel("播放")
        waitForPausedFrame(8)
        let chapter = try bulletFrame("chapter",clock:clock.label,size:app.frame.size)
        let holdUntil = Date.now.addingTimeInterval(0.65)
        let restore = app.buttons["pai-reset-zoom"]
        XCTAssertFalse(restore.exists)
        let beforeZoom = play.frame
        // Keep the viewport fixed until both samples are taken. A pinch may
        // legitimately move an authored row outside the visible video.
        if holdUntil > Date.now { RunLoop.current.run(until:holdUntil) }
        waitForPausedFrame(8)
        let heldClock = clock.label
        XCTAssertTrue(heldClock.hasPrefix("00:08"))
        let held = try bulletFrame("held",clock:heldClock,size:app.frame.size)
        XCTAssertLessThan(max(chapter.ordinary,held.ordinary),opening.ordinary*0.15,
                          "Expired scrolling row survived a paused chapter seek")
        XCTAssertGreaterThan(chapter.position,opening.position+0.16,"Mode 7 failed to follow the chapter seek")
        XCTAssertTrue((0.55...0.8).contains(chapter.position),"Mode 7 must move right of center by 8 s")
        XCTAssertEqual(held.position,chapter.position,accuracy:0.01,"Mode 7 drifted during pause")
        XCTAssertEqual(held.advanced,chapter.advanced,accuracy:chapter.advanced*0.20,"Mode 7 faded during pause")
        print("Danmaku screen verified ordinary expiry, mode 7 seek and pause")
        app.pinch(withScale:2.0,velocity:1.4)
        XCTAssertTrue(restore.waitForExistence(timeout:8))
        let factor = Double(restore.value as? String ?? "") ?? 0
        XCTAssertGreaterThan(factor,1.01)
        XCTAssertLessThanOrEqual(factor,5)
        XCTAssertTrue(clock.label.hasPrefix("00:08"))
        expectPlayLabel("播放")
        XCTAssertEqual(play.frame.midX,beforeZoom.midX,accuracy:2)
        XCTAssertEqual(play.frame.width,beforeZoom.width,accuracy:2)
        XCTAssertEqual(tools.value as? String,"1×")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-zoom.png"))
        // After both contacts lift, use one finger below the play button.
        let drag = play.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
            .withOffset(CGVector(dx:-70,dy:78))
        print("Viewport drag",drag.screenPoint,"button",play.frame,"window",app.frame)
        drag.press(forDuration:0.07,thenDragTo:drag.withOffset(CGVector(dx:145,dy:0)),
                   withVelocity:.slow,thenHoldForDuration:0.08)
        let moved = XCTNSPredicateExpectation(predicate:NSPredicate(format:"NOT (label BEGINSWITH %@)","00:08"),object:clock)
        XCTAssertEqual(XCTWaiter.wait(for:[moved],timeout:8),.completed)
        print("Viewport clock after drag",clock.label)
        let reached = Int(clock.label.dropFirst(3).prefix(2)) ?? -1
        XCTAssertTrue((10...20).contains(reached))
        XCTAssertEqual(Double(restore.value as? String ?? "") ?? 0,factor,accuracy:0.01)
        expectPlayLabel("播放")
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout:6))
        expectPlayLabel("播放")
        print("Viewport pinch percent \(Int((factor*100).rounded())) seek 8 -> \(reached) paused reset")
        expand.tap()
        XCTAssertTrue(tools.waitForNonExistence(timeout:8))
        expectGeometry(wide:false)
        XCTAssertTrue(play.exists)
        let title = app.staticTexts["video-detail-title"]
        XCTAssertTrue(title.waitForExistence(timeout:8))
        let before = play.frame
        let origin = title.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.5))
        let end = origin.withOffset(CGVector(dx:52,dy:2))
        origin.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.24)
        XCTAssertTrue(app.staticTexts["video-detail-after-cancel"].waitForExistence(timeout:8))
        XCTAssertEqual(play.frame.midX,before.midX,accuracy:2)
        XCTAssertEqual(play.frame.midY,before.midY,accuracy:2)
        XCTAssertEqual(play.frame.width,before.width,accuracy:2)
        expectPlayLabel("播放")
        XCTAssertEqual(app.state,.runningForeground)
        closeLandscapeSession(app)
    }

    @MainActor func testMiniPlayback() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview",
                               "--mini-check","-miniPlayerMode","1","-playerControlsTimeout","30",
                               "-backgroundPlaybackEnabled","YES","-stopPlaybackOnExit","NO"]
        app.launch()
        let temp = FileManager.default.temporaryDirectory
        func capture(_ name:String) throws {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to:temp.appendingPathComponent(name + ".png"))
        }
        defer {
            if (testRun?.failureCount ?? 0) > 0 {
                print("Mini controls",app.buttons.allElementsBoundByIndex.map { "\($0.identifier):\($0.label)=\($0.value ?? "-")" })
                try? capture("mini-diagnostic")
            }
        }
        func wait(_ button:XCUIElement,_ state:String) {
            let expected = NSPredicate(format:"exists == true AND hittable == true AND value == %@",state)
            let condition = XCTNSPredicateExpectation(predicate:expected,object:button)
            XCTAssertEqual(XCTWaiter.wait(for:[condition],timeout:16),.completed,"Mini stage " + state)
        }
        let open = app.buttons["mini-source"]
        XCTAssertTrue(open.waitForExistence(timeout:22))
        open.tap()
        let handoff = app.buttons["pai-mini"]
        let mini = app.buttons["mini-play"]
        wait(handoff,"detail")
        handoff.tap()
        wait(mini,"float")
        XCTAssertEqual(mini.label,"播放")
        XCTAssertFalse(app.buttons["pai-play"].exists)
        try capture("player-mini")
        app.buttons["mini-forward"].tap()
        wait(mini,"forward")
        app.buttons["mini-back"].tap()
        wait(mini,"back")
        mini.tap()
        wait(mini,"playing")
        XCTAssertEqual(mini.label,"暂停")
        mini.tap()
        wait(mini,"paused")
        app.buttons["mini-menu"].tap()
        let detail = app.buttons.matching(NSPredicate(format:"identifier == 'mini-detail' OR label == '返回播放详情'")).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout:6))
        detail.tap()
        wait(handoff,"restored")
        XCTAssertEqual(app.buttons["pai-play"].label,"播放")
        XCTAssertFalse(mini.exists)
        try capture("player-restored")
        app.buttons["pai-back"].tap()
        wait(mini,"again")
        XCTAssertEqual(mini.label,"播放")
        let card = app.descendants(matching:.any).matching(identifier:"mini-card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout:8))
        let initial = card.frame
        let screen = app.frame
        let center = card.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.50))
        let target = center.withOffset(CGVector(dx:screen.minX + 24 - initial.minX,dy:-36))
        center.press(forDuration:0.08,thenDragTo:target,withVelocity:.slow,thenHoldForDuration:0.08)
        wait(mini,"again")
        let docked = card.frame
        XCTAssertGreaterThan(initial.minX - docked.minX,60)
        XCTAssertLessThanOrEqual(abs(docked.minX - screen.minX - 12),2)
        XCTAssertLessThanOrEqual(abs(docked.width - initial.width),1)
        card.pinch(withScale:1.35,velocity:1.2)
        wait(mini,"again")
        let zoomed = card.frame
        XCTAssertGreaterThan(zoomed.width,docked.width + 8)
        XCTAssertLessThanOrEqual(zoomed.maxX,screen.maxX)
        XCTAssertLessThanOrEqual(abs(zoomed.minX - docked.minX),2)
        XCTAssertEqual(mini.label,"播放")
        XCTAssertFalse(app.buttons["pai-play"].exists)
        let left = [initial,docked,zoomed].map { String(Int(($0.minX-screen.minX).rounded())) }.joined(separator:"/")
        let widths = [initial,docked,zoomed].map { String(Int($0.width.rounded())) }.joined(separator:"/")
        print("Mini gesture x=\(left) width=\(widths) screen=\(Int(screen.width.rounded())) held")
        app.buttons["mini-close"].tap()
        XCTAssertTrue(mini.waitForNonExistence(timeout:8))
        XCTAssertTrue(open.isHittable)
        print("Mini handoff paused seek play pause restore auto close passed")
    }

    @MainActor func testLandscapeComments() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview",
                               "--surface-check","--comments-check","-phoneExpansion","0",
                               "-playerControlsTimeout","30","-commentPreviewVisible","YES","-commentPreviewLimit","3"]
        app.launch()
        let tmp = FileManager.default.temporaryDirectory
        defer {
            if (testRun?.failureCount ?? 0) > 0 {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to:tmp.appendingPathComponent("panel-diagnostic.png"))
            }
        }
        let play = app.buttons["pai-play"]
        let expand = app.buttons["pai-expand"]
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        let load = app.buttons["comments-open-sample"]
        XCTAssertTrue(load.waitForExistence(timeout:30))
        XCTAssertTrue(load.isHittable)
        load.tap()
        print("Landscape comments opened cached playback after launch")
        let open = app.buttons["pai-comments"]
        let side = app.buttons["pai-comments-side"]
        let close = app.buttons["pai-comments-close"]
        let hot = app.descendants(matching:.any).matching(identifier:"精选评论").firstMatch
        let latest = app.staticTexts["最新一条"]
        func awaitSide(_ left:Bool) {
            let expected = left ? "移到右侧" : "移到左侧"
            XCTAssertTrue(side.waitForExistence(timeout:10))
            let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",expected),object:side)
            XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:8),.completed)
            XCTAssertEqual(side.frame.midX < app.frame.midX,left)
        }
        XCTAssertTrue(play.waitForExistence(timeout:35))
        XCTAssertEqual(play.label,"播放")
        XCTAssertFalse(open.exists)
        expand.tap()
        let wide = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            app.frame.width > app.frame.height
        },object:app)
        XCTAssertEqual(XCTWaiter.wait(for:[wide],timeout:12),.completed)
        XCTAssertTrue(open.waitForExistence(timeout:8))
        open.tap()
        awaitSide(false)
        XCTAssertTrue(hot.waitForExistence(timeout:10))
        let wideWidth = app.frame.width
        let right = side.frame.midX
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:tmp.appendingPathComponent("comments-right.png"))
        side.tap()
        awaitSide(true)
        let left = side.frame.midX
        XCTAssertTrue(hot.exists)
        XCTAssertGreaterThan(right-left,100)
        app.buttons["comment-sort"].tap()
        XCTAssertTrue(app.buttons["最新"].waitForExistence(timeout:8))
        app.buttons["最新"].tap()
        XCTAssertTrue(latest.waitForExistence(timeout:10))
        XCTAssertFalse(hot.exists)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:tmp.appendingPathComponent("comments-left.png"))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout:8))
        XCTAssertTrue(play.waitForExistence(timeout:8))
        XCTAssertEqual(play.label,"播放")
        open.tap()
        awaitSide(true)
        XCTAssertTrue(latest.waitForExistence(timeout:8))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout:8))
        expand.tap()
        XCTAssertTrue(app.staticTexts["video-detail-title"].waitForExistence(timeout:12))
        XCTAssertFalse(open.exists)
        XCTAssertEqual(play.label,"播放")
        print("Landscape comments right \(Int(right)) left \(Int(left)) width \(Int(wideWidth)) reopened latest paused")
        closeLandscapeSession(app)
    }

    @MainActor func testInlinePlayerCollapse() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","--surface-check",
                               "-playerControlsTimeout","30","-videoFreeDragReturn","NO",
                               "-playerCollapseMode","3","-pauseOnPlayerCollapse","YES",
                               // A slow AX snapshot can consume the last 12 s after unfold.
                               // Use the normal half-speed setting for this 30 s clip only.
                               "--inline-clock-check","-rememberRate","NO","-initialRate","0.5"]
        app.launch()
        let play = app.buttons.matching(identifier:"pai-play").firstMatch
        let unfold = app.buttons.matching(identifier:"pai-unfold").firstMatch
        let compact = app.buttons.matching(identifier:"pai-fold-play").firstMatch
        // One AX query covers visibility and the requested state. On a busy
        // simulator a single snapshot can take longer than six seconds.
        func expect(_ button:XCUIElement,_ label:String,_ step:String,timeout:TimeInterval = 18) {
            let predicate = NSPredicate(format:"exists == true AND hittable == true AND label == %@",label)
            let condition = XCTNSPredicateExpectation(predicate:predicate,object:button)
            let result = XCTWaiter.wait(for:[condition],timeout:timeout)
            if result != .completed {
                // continueAfterFailure=false can interrupt the method before a
                // deferred capture. Write the foreground screen first.
                let path = FileManager.default.temporaryDirectory.appendingPathComponent("inline-diagnostic.png")
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to:path)
                print("Inline timeout",step,"expected",label,"state",app.state.rawValue)
                print("Inline observed",button.exists ? button.label : "absent")
            }
            XCTAssertEqual(result,.completed,"Inline \(step) must show \(label) and accept taps")
            print("Inline verified",step,label)
        }
        func checkPause(_ step:String) throws {
            let clock = app.staticTexts["pai-clock"]
            let prefix = "inline-ms \(step) "
            let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value BEGINSWITH %@",prefix),object:clock)
            XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:10),.completed)
            let sample = try XCTUnwrap(clock.value as? String)
            let fields = sample.split(separator:" ")
            XCTAssertEqual(fields.count,4)
            let times = try XCTUnwrap(fields.last).split(separator:"/").compactMap { Int($0) }
            guard times.count == 5 else { XCTFail("Invalid pause sample"); return }
            XCTAssertLessThanOrEqual(abs(times[0] - times[1]),50)
            XCTAssertGreaterThan(times[2] - times[1],100)
            XCTAssertLessThanOrEqual(abs(times[2] - times[3]),50)
            XCTAssertLessThanOrEqual(abs(times[2] - times[4]),150)
            print("Inline tracks",sample)
        }
        func fold(_ step:String) {
            let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.53,dy:0.79))
            let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.53,dy:0.40))
            start.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.12)
            XCTAssertTrue(unfold.waitForExistence(timeout:8))
            expect(compact,"播放",step)
        }
        expect(play,"播放","initial",timeout:35)
        let row = app.buttons["pai-expand"]
        XCTAssertTrue(row.waitForExistence(timeout:6))
        XCTAssertEqual(app.buttons.matching(identifier:"pai-play").count,1)
        let initialButton = play.frame
        XCTAssertGreaterThanOrEqual(initialButton.width,44)
        XCTAssertGreaterThanOrEqual(initialButton.height,44)
        XCTAssertLessThanOrEqual(abs(initialButton.midY - row.frame.midY),4)
        XCTAssertLessThan(initialButton.maxX,row.frame.minX)
        play.tap()
        expect(play,"暂停","started")
        XCTAssertEqual(app.state,.runningForeground)
        fold("collapsed")
        XCTAssertFalse(play.exists)
        app.buttons["pai-tab-2"].tap()
        expect(compact,"播放","notes")
        app.buttons["pai-tab-0"].tap()
        expect(compact,"播放","introduction")
        let next = app.buttons["pai-chapter-next"]
        let card = app.buttons["pai-chapter-card-8"]
        XCTAssertTrue(next.waitForExistence(timeout:6))
        XCTAssertTrue(card.waitForExistence(timeout:6))
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-folded.png"))
        let gap = card.frame.minY-next.frame.maxY
        print("Inline chapter gap points \(Int(gap.rounded()))")
        XCTAssertGreaterThanOrEqual(gap,-1)
        XCTAssertLessThanOrEqual(gap,24)
        unfold.tap()
        expect(play,"暂停","auto-resumed")
        play.tap()
        expect(play,"播放","manual-pause")
        try checkPause("manual")
        fold("collapsed-manual")
        unfold.tap()
        expect(play,"播放","still-paused")
        try checkPause("reopened")
        XCTAssertTrue(unfold.waitForNonExistence(timeout:5))
        XCTAssertEqual(app.state,.runningForeground)
        print("Inline player collapsed, retained tabs, resumed own pause and preserved manual pause")
    }

    @MainActor func testBilingualFullScreen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Use the same user-selectable window as the surface test. Under load,
        // accessibility snapshots during an AVKit transition can take several seconds.
        app.launchArguments = ["-AppleLanguages","(en)","-AppleLocale","en_US","--ci-preview","--subtitles","-playerControlsTimeout","30"]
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
        XCTAssertTrue(FileManager.default.fileExists(atPath:capture.path))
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

    // Constructed responses only: verifies the production action bar, count
    // labels, selected feedback, failure rollback, coin limit and large text.
    @MainActor func testStoryPager() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview",
                               "--discovery","--story-check","-autoplay","YES","-miniPlayerMode","0"]
        app.launch()
        func capture(_ name:String) throws {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to:file)
        }
        defer {
            if (testRun?.failureCount ?? 0) > 0 { try? capture("story-diagnostic") }
        }
        let open = app.buttons["discovery-story"]
        XCTAssertTrue(open.waitForExistence(timeout:30))
        open.tap()
        let controls = app.buttons.matching(identifier:"story-play")
        let play = controls.firstMatch
        typealias Sample = (row:Int, load:Int, position:Int, drags:Int)
        // Read one accessibility snapshot per poll. A stale page cannot satisfy
        // the target row, completed drag count and playback generation together.
        func sample(_ row:Int,_ load:Int,_ drags:Int,_ state:String,minimum:Int = 0) throws -> Sample {
            let deadline = Date.now.addingTimeInterval(24)
            var last = "missing"
            while Date.now < deadline {
                if play.exists,let button = try? play.snapshot(),let value = button.value as? String {
                    last = button.label + " " + value
                    let fields = value.split(separator:" ")
                    if fields.count == 6,fields[2] == "phase=idle",fields[3] == "state=\(state)",
                       fields[0].hasPrefix("row="),let page = Int(fields[0].dropFirst(4)),page == row,
                       fields[1].hasPrefix("load="),let starts = Int(fields[1].dropFirst(5)),starts == load,
                       fields[4].hasPrefix("pos="),let position = Int(fields[4].dropFirst(4)),
                       position >= minimum,position < 30_000,fields[5].hasPrefix("drags="),
                       let interactions = Int(fields[5].dropFirst(6)),interactions == drags {
                        XCTAssertEqual(button.label,state == "playing" ? "暂停" : "播放")
                        XCTAssertEqual(controls.count,1)
                        XCTAssertTrue(play.isHittable)
                        return (page,starts,position,interactions)
                    }
                }
                RunLoop.current.run(until:Date.now.addingTimeInterval(0.18))
            }
            throw NSError(domain:"StoryPager",code:1,userInfo:[NSLocalizedDescriptionKey:
                "Expected row \(row), load \(load), drags \(drags), \(state) >= \(minimum) ms, got \(last)"])
        }
        func drag(_ from:CGFloat,_ to:CGFloat) {
            let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.50,dy:from))
            let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.50,dy:to))
            start.press(forDuration:0.08,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.30)
        }
        _ = try sample(1,1,0,"playing",minimum:500)
        play.tap()
        let paused = try sample(1,1,0,"paused",minimum:500)
        drag(0.44,0.36)
        let cancelled = try sample(1,1,1,"paused")
        XCTAssertLessThanOrEqual(abs(paused.position-cancelled.position),100)
        try capture("story-paused")
        XCUIDevice.shared.press(.home)
        let background = NSPredicate { _,_ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }
        let left = XCTNSPredicateExpectation(predicate:background,object:app)
        XCTAssertEqual(XCTWaiter.wait(for:[left],timeout:12),.completed)
        app.activate()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        let foreground = try sample(1,1,1,"paused")
        XCTAssertLessThanOrEqual(abs(paused.position-foreground.position),100)
        play.tap()
        let resumed = try sample(1,1,1,"playing",minimum:foreground.position+400)
        drag(0.73,0.19)
        let next = try sample(2,2,2,"playing",minimum:400)
        try capture("story-next")
        drag(0.19,0.73)
        let back = try sample(1,3,3,"playing",minimum:400)
        let values = [paused,cancelled,foreground,resumed,next,back]
        let loads = values.map { String($0.load) }.joined(separator:",")
        let drags = values.map { String($0.drags) }.joined(separator:",")
        let rows = values.map { String($0.row) }.joined(separator:",")
        print("Story pager paused=\(paused.position) cancel=\(cancelled.position) foreground=\(foreground.position) " +
              "resumed=\(resumed.position) next=\(next.position) back=\(back.position) loads=\(loads) drags=\(drags) rows=\(rows)")
        closeLandscapeSession(app)
    }

    @MainActor func testVideoQueueRestart() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview",
                    "--queue-check","-privateMode","NO","-privacyLock","NO"]
        app.launchArguments = base + ["--queue-seed"]
        app.launch()
        func verifySelection() {
            XCTAssertTrue(app.descendants(matching:.any)["queue-current-102"].waitForExistence(timeout:20))
            XCTAssertTrue(app.buttons["drawer-play-101"].waitForExistence(timeout:8))
            XCTAssertEqual(app.buttons["drawer-play-101"].value as? String,"下一条播放")
            XCTAssertTrue(app.buttons["drawer-play-201"].waitForExistence(timeout:6))
            XCTAssertFalse(app.buttons["drawer-play-301"].exists)
        }
        verifySelection()
        let process = app.staticTexts["queue-process"]
        let firstPID = try XCTUnwrap(Int(process.label.filter { $0.isNumber }))
        let random = app.buttons["queue-shuffle"]
        let loop = app.buttons["queue-loop"]
        XCTAssertEqual(random.value as? String,"关")
        random.tap()
        loop.tap()
        XCTAssertEqual(random.value as? String,"开")
        XCTAssertEqual(loop.value as? String,"开")
        app.terminate()
        app.launchArguments = base + ["--queue-resume"]
        app.launch()
        verifySelection()
        let secondPID = try XCTUnwrap(Int(process.label.filter { $0.isNumber }))
        XCTAssertNotEqual(firstPID,secondPID)
        print("Video queue processes \(firstPID) -> \(secondPID)")
        XCTAssertEqual(random.value as? String,"开")
        XCTAssertEqual(loop.value as? String,"开")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("queue-resume.png"))
        XCTAssertEqual(app.state,.runningForeground)
    }

    @MainActor func testSeasonSections() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","--season-check"]
        app.launch()
        let all = app.descendants(matching:.any)
        let main = app.buttons["season-section-0"]
        let preview = app.buttons["season-section-2"]
        let first = all["season-episode-11"]
        let second = all["season-episode-12"]
        XCTAssertTrue(main.waitForExistence(timeout:25))
        XCTAssertTrue(preview.exists)
        XCTAssertTrue(first.waitForExistence(timeout:8))
        XCTAssertTrue(second.exists)
        XCTAssertTrue(all["season-play"].exists)
        preview.tap()
        let trailer = all["season-episode-21"]
        XCTAssertTrue(trailer.waitForExistence(timeout:10))
        XCTAssertTrue(all["season-disabled-22"].waitForExistence(timeout:8))
        XCTAssertFalse(all["season-episode-22"].exists)
        XCTAssertFalse(first.exists)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("season-preview.png"))
        main.tap()
        XCTAssertTrue(second.waitForExistence(timeout:8))
        XCTAssertTrue(first.exists)
        XCTAssertFalse(trailer.exists)
        XCTAssertEqual(app.state,.runningForeground)
    }

    @MainActor func testPlayerActions() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","--actions-check"]
        app.launchArguments = base
        app.launch()
        XCTAssertTrue(app.staticTexts["actions-probe"].waitForExistence(timeout:20))
        let status = app.staticTexts["actions-status"]
        func expectValue(_ element:XCUIElement,_ value:String,line:UInt = #line) {
            let predicate = NSPredicate(format:"value == %@",value)
            let change = XCTNSPredicateExpectation(predicate:predicate,object:element)
            XCTAssertEqual(XCTWaiter.wait(for:[change],timeout:6),.completed,line:line)
        }
        func expectStatus(_ value:String,line:UInt = #line) {
            let predicate = NSPredicate(format:"label == %@",value)
            let change = XCTNSPredicateExpectation(predicate:predicate,object:status)
            XCTAssertEqual(XCTWaiter.wait(for:[change],timeout:6),.completed,line:line)
        }
        let ids = ["pai-action-like","pai-action-coin","pai-action-favorite","pai-action-comment",
                   "pai-action-dislike","pai-action-later","pai-action-note","pai-action-cache"]
        for id in ids {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout:8),id)
            XCTAssertGreaterThanOrEqual(button.frame.width,44,id)
            XCTAssertGreaterThanOrEqual(button.frame.height,44,id)
        }
        let share = app.descendants(matching:.any).matching(identifier:"pai-action-share").firstMatch
        XCTAssertTrue(share.waitForExistence(timeout:8))
        XCTAssertEqual(share.label,"分享")
        XCTAssertEqual(share.value as? String,"分享")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-actions.png"))
        let feedback = app.descendants(matching:.any).matching(identifier:"player-gesture-feedback")
        XCTAssertTrue(feedback.firstMatch.waitForExistence(timeout:8))
        XCTAssertEqual(feedback.count,4)
        XCTAssertEqual(feedback.element(boundBy:0).value as? String,"68%")
        XCTAssertEqual(feedback.element(boundBy:1).value as? String,"36%")
        XCTAssertEqual(feedback.element(boundBy:2).value as? String,"1.5×")
        let normalLikeWidth = app.buttons["pai-action-like"].frame.width
        XCTAssertEqual(app.buttons["pai-action-like"].frame.minY,app.buttons["pai-action-comment"].frame.minY,accuracy:2)
        let like = app.buttons["pai-action-like"]
        let coin = app.buttons["pai-action-coin"]
        let favorite = app.buttons["pai-action-favorite"]
        XCTAssertEqual(like.value as? String,"9999")
        XCTAssertFalse(like.isSelected)
        like.press(forDuration:1.25)
        expectStatus("等待三连确认")
        XCTAssertEqual(like.value as? String,"9999")
        XCTAssertFalse(like.isSelected)
        let dislike = app.buttons["pai-action-dislike"]
        XCTAssertTrue(dislike.waitForExistence(timeout:6))
        dislike.tap()
        expectStatus("已点踩")
        XCTAssertTrue(dislike.isSelected)
        like.tap()
        expectStatus("已点赞")
        expectValue(like,"1.0万")
        XCTAssertFalse(dislike.isSelected)
        XCTAssertTrue(like.isSelected)
        like.press(forDuration:1.25)
        expectStatus("等待三连确认")
        XCTAssertTrue(like.isSelected)
        XCTAssertEqual(like.value as? String,"1.0万")
        like.tap()
        expectStatus("已取消点赞")
        expectValue(like,"9999")
        XCTAssertFalse(like.isSelected)
        app.buttons["actions-fail-like"].tap()
        expectStatus("下次点赞失败：开")
        like.tap()
        expectStatus("点赞失败")
        XCTAssertEqual(like.value as? String,"9999")
        XCTAssertFalse(like.isSelected)
        like.tap()
        expectValue(like,"1.0万")
        XCTAssertEqual(coin.value as? String,"200")
        XCTAssertFalse(coin.isSelected)
        coin.tap()
        expectValue(coin,"201")
        XCTAssertTrue(coin.isSelected)
        coin.tap()
        expectValue(coin,"202")
        coin.tap()
        expectStatus("已达投币上限")
        XCTAssertEqual(coin.value as? String,"202")
        XCTAssertEqual(favorite.value as? String,"300")
        favorite.tap()
        expectValue(favorite,"301")
        XCTAssertTrue(favorite.isSelected)
        favorite.tap()
        expectValue(favorite,"300")
        XCTAssertFalse(favorite.isSelected)
        XCTAssertEqual(app.buttons["pai-action-comment"].value as? String,"评论 42")
        app.buttons["pai-action-comment"].tap()
        expectStatus("已打开评论")
        let later = app.buttons["pai-action-later"]
        later.tap()
        expectValue(later,"已添加")
        XCTAssertTrue(later.isSelected)
        app.buttons["pai-action-note"].tap()
        expectStatus("已记录笔记时间")
        let cache = app.buttons["pai-action-cache"]
        cache.tap()
        expectValue(cache,"已缓存")
        XCTAssertTrue(cache.isSelected)

        let intro = app.buttons["player-info-toggle"]
        XCTAssertTrue(intro.waitForExistence(timeout:8))
        expectValue(intro,"已收起")
        intro.tap()
        expectValue(intro,"已展开")
        XCTAssertTrue(app.buttons["#音乐"].waitForExistence(timeout:8))
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-introduction.png"))
        intro.tap()
        expectValue(intro,"已收起")
        XCTAssertFalse(app.buttons["#音乐"].exists)

        // Relaunch with an accessibility text size and dark appearance. The
        // adaptive grid must keep every action readable and at least 44 points.
        app.terminate()
        app.launchArguments = base + ["--actions-large"]
        app.launch()
        XCTAssertTrue(app.staticTexts["actions-probe"].waitForExistence(timeout:20))
        for id in ids {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout:8),id)
            XCTAssertGreaterThanOrEqual(button.frame.width,44,id)
            XCTAssertGreaterThanOrEqual(button.frame.height,44,id)
        }
        let largeShare = app.descendants(matching:.any).matching(identifier:"pai-action-share").firstMatch
        XCTAssertTrue(largeShare.exists)
        let largeLike = app.buttons["pai-action-like"].frame
        let largeCoin = app.buttons["pai-action-coin"].frame
        let largeFavorite = app.buttons["pai-action-favorite"].frame
        XCTAssertGreaterThan(largeLike.width,normalLikeWidth*1.5)
        XCTAssertEqual(largeLike.minY,largeCoin.minY,accuracy:2)
        XCTAssertGreaterThan(largeFavorite.minY,largeLike.midY)
        XCTAssertEqual(largeFavorite.minX,largeLike.minX,accuracy:2)
        XCTAssertGreaterThanOrEqual(largeShare.frame.height,44)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-actions-large.png"))
        XCTAssertEqual(app.state,.runningForeground)

        app.terminate()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN","--ci-preview","--comments-check",
                               "-commentPreviewVisible","YES","-commentPreviewLimit","3"]
        app.launch()
        let replies = app.buttons["comment-replies-71"]
        XCTAssertTrue(replies.waitForExistence(timeout:22))
        expectValue(replies,"预览 3 条")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("player-comments.png"))
        let composer = app.descendants(matching:.any).matching(identifier:"comment-compose").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout:8))
        composer.tap()
        composer.typeText("681")
        let body = app.descendants(matching:.any).matching(identifier:"精选评论").firstMatch
        XCTAssertTrue(body.waitForExistence(timeout:8))
        body.tap()
        let reply = app.descendants(matching:.any).matching(identifier:"comment-reply-field").firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout:10))
        reply.tap()
        reply.typeText("42")
        XCTAssertEqual(reply.value as? String,"42")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("comment-reply.png"))
        app.buttons["取消回复"].tap()
        XCTAssertTrue(reply.waitForNonExistence(timeout:8))
        XCTAssertTrue(composer.waitForExistence(timeout:8))
        XCTAssertEqual(composer.value as? String,"681")
        replies.tap()
        XCTAssertTrue(app.staticTexts["楼中楼正文"].waitForExistence(timeout:10))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["comment-sort"].waitForExistence(timeout:8))
        app.buttons["comment-sort"].tap()
        let newest = app.buttons["最新"]
        XCTAssertTrue(newest.waitForExistence(timeout:6))
        newest.tap()
        XCTAssertTrue(app.staticTexts["最新一条"].waitForExistence(timeout:10))
        XCTAssertFalse(replies.exists)
    }
}
