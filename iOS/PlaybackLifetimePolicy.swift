// GPL-3.0 · PlaybackLifecycleCoordinator.kt, PlayerLifecyclePlaybackPolicy.kt.
import Foundation

// This is an in-memory claim on one automatic pause. It must never be
// serialized, used as a position to seek to, or transferred to a new owner.
struct PlaybackLifetimePolicy {
    struct Identity:Equatable {
        let media:String
        let scope:HistoryScope
        let player,pair,detail,route:UUID
        let window:String
        let seek:UInt
        let deadline:Date?
        let afterCurrent:Bool
    }
    private struct Pause {
        let identity:Identity
        let seconds:Double
    }
    private var pause:Pause?
    var pending:Bool { pause != nil }
    static func shouldRetain(keep:Bool,leaving:Bool,requested:Bool,moving:Bool,waiting:Bool,
                             suppressed:Bool) -> Bool {
        !keep && !leaving && !suppressed && requested && (moving || waiting)
    }
    static func eligible(position:Double,duration:Double) -> Bool {
        position.isFinite && position >= 0 && duration.isFinite && duration > 0 && position < duration-0.2
    }
    mutating func suspend(_ identity:Identity,seconds:Double,duration:Double) {
        guard Self.eligible(position:seconds,duration:duration) else { discard(); return }
        pause = Pause(identity:identity,seconds:seconds)
    }
    mutating func discard() { pause = nil }
    mutating func take(_ identity:Identity?,now:Date,position:Double,duration:Double,
                       stopped:Bool,allowed:Bool) -> Bool {
        let previous = pause
        discard()
        guard allowed,stopped,let previous,let identity,previous.identity == identity,
              identity.deadline.map({ $0 > now }) ?? true,
              Self.eligible(position:position,duration:duration) else { return false }
        // Native AVKit can seek without going through the SwiftUI timeline.
        // A changed playhead is a new action, never roll it back on return.
        return abs(previous.seconds-position) <= 0.25
    }
}
