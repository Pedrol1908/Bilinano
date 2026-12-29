// GPL-3.0 · PlaybackLifecycleCoordinator.kt, PlayerLifecyclePlaybackPolicy.kt.
import Foundation

// This is an in-memory claim on one automatic pause. It must never be
// serialized, used as a position to seek to, or transferred to a new owner.
struct PlaybackLifetimePolicy {
    // PlaybackWindowVisibility / VideoDetailPlatformPolicy. The scene that
    // actually owns the picture may be inactive while another scene is key.
    // A live PiP claim outranks the application window, even when stashed.
    enum Window:Equatable {
        case active,floating,inactive,background,picture
        static func resolve(foreground:Bool,active:Bool,picture:Bool,visible:Bool,
                            size:CGSize?,screen:CGSize?) -> Self {
            if picture { return .picture }
            guard foreground else { return .background }
            if active { return .active }
            guard visible,let size,let screen,
                  [size.width,size.height,screen.width,screen.height].allSatisfy({ $0.isFinite && $0 > 1 }),
                  !PlayerRotation.wholeWindow(size,screen:screen) else { return .inactive }
            return .floating
        }
        var visiblePlayback:Bool { self == .active || self == .floating || self == .picture }
        // Prepare media controls before iOS suspends a background-capable
        // player. A pending PiP launch already manages its own two tracks.
        func prepareAudio(enabled:Bool,playing:Bool,requested:Bool,blocked:Bool) -> Bool {
            self != .picture && self != .background && enabled && (playing || requested) && !blocked
        }
        func keepScreenOn(audioOnly:Bool,departing:Bool) -> Bool {
            !audioOnly && (self == .picture || (!departing && self != .background))
        }
    }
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
