// GPL-3.0 · FullscreenPlayerOverlay.kt / shouldWaitForFullscreenLandscapeRotation.
import Foundation

enum MiniFullscreenRotationPolicy {
    static let timeoutMS = 450
    // Compare the scene and its own display in points. The axes can change
    // in different layout passes during a rotation. iPad never requests a
    // phone orientation, including Stage Manager and split windows.
    static func shouldWait(expanding:Bool,request:PhoneExpansion?,portrait:Bool,
                           window:CGSize,screen:CGSize,timedOut:Bool = false) -> Bool {
        guard expanding,!timedOut,request == .horizontal,portrait,
              window.width.isFinite,window.height.isFinite,screen.width.isFinite,screen.height.isFinite,
              window.height > window.width,window.width > 1 else { return false }
        let short = min(screen.width,screen.height),long = max(screen.width,screen.height)
        guard short > 1,short < 600 else { return false }
        return abs(window.width - short) <= 1 && abs(window.height - long) <= 1
    }
}
