// GPL-3.0 · VideoCommentRefreshContainer, PortraitDetailPresentationPolicy,
// VideoDetailInlineScrollRecovery and VideoDetailReturnLoadBudgetPolicy (BiliPai 700).
import Foundation

struct InlineCommentRefreshPolicy {
    // iOS supplies the already-damped vertical overscroll in points. Do not
    // add a second translation / spring on top of UIScrollView's own rebound.
    static let threshold = 72.0
    enum Hint:Equatable { case none,pull,release }
    private var started = false
    private var eligible = false
    private(set) var hint:Hint = .none

    static func expanded(_ progress:Double) -> Bool { progress.isFinite && progress <= 0 }
    static func suspendInline(fullscreen:Bool,preview:Bool,restoring:Bool,leaving:Bool) -> Bool {
        fullscreen || preview || restoring || leaving
    }
    // The first touch owns this entire pull. Reaching the top from a lower
    // row, or expanding the player in this drag, cannot arm the same drag.
    mutating func begin(offset:Double,collapse:Double,allowed:Bool,tracking:Bool) {
        if !tracking && started { return }
        started = true
        eligible = allowed && Self.expanded(collapse) && offset.isFinite &&
            offset <= 0.5 && (!tracking || offset >= -0.5)
        hint = .none
    }
    mutating func observe(offset:Double,allowed:Bool) {
        guard started,eligible else { return }
        guard offset.isFinite,allowed,offset <= 0.5 else {
            eligible = false
            hint = .none
            return
        }
        let distance = -offset
        let next:Hint = distance >= Self.threshold ? .release : (distance >= 14 ? .pull : .none)
        if hint != next { hint = next }
    }
    mutating func release(offset:Double,allowed:Bool) -> Bool {
        defer { reset() }
        // Do not latch an earlier threshold crossing if the user reversed.
        return started && eligible && allowed && offset.isFinite && offset <= -Self.threshold
    }
    mutating func reset() { self = Self() }
}
