// GPL-3.0 · PlaybackSeekController, VideoPlayerSection and PortraitVideoPager (700).
import Foundation

struct PlaybackSeekPolicy {
    let ticket:UUID
    let origin:Double
    let target:Double
    let wasPlaying:Bool
    let resumingSource:Bool
    private var since:Double?
    private var last:Double?
    enum Decision:Equatable { case hold, waiting, reached, expired }
    init(ticket:UUID,origin:Double,target:Double,playing:Bool,now:Double,resumingSource:Bool = false) {
        self.resumingSource = resumingSource
        self.ticket = ticket
        self.origin = origin
        self.target = target
        wasPlaying = playing
        since = now.isFinite ? now : nil
        last = since
    }
    // Only the UI position is held. A late network seek must not be mistaken
    // for a local-file failure, a request to repeat the seek, or permission to play.
    func arrived(_ seconds:Double) -> Bool {
        guard seconds.isFinite,seconds >= 0,target.isFinite,origin.isFinite else { return false }
        // Unlike a scrub, a new source may already have advanced beyond
        // its target while the old prepared frame was being replaced.
        if resumingSource { return seconds >= target-0.5 }
        if abs(seconds-target) <= 0.5 { return true }
        return target > origin ? seconds > target : (target < origin && seconds < target)
    }
    mutating func observe(ticket:UUID,seconds:Double,now:Double,eligible:Bool,running:Bool,
                          waiting:Bool,wantsPlay:Bool,ended:Bool = false) -> Decision {
        guard ticket == self.ticket else { return .hold }
        if ended { return .expired }
        if (running || (resumingSource && eligible && !waiting)) && arrived(seconds) { return .reached }
        guard eligible,now.isFinite else { since = nil; last = nil; return .hold }
        defer { last = now }
        guard let start = since,let previous = last,now >= previous,now-previous < 1 else {
            since = now
            return .hold
        }
        let age = now-start
        if age >= 2 { return .expired }
        if age >= 0.45 && wasPlaying && wantsPlay && waiting && !running {
            return .waiting
        }
        return .hold
    }
    // Media3 seeks the whole presentation. On iOS the separate audio item
    // can reach a chapter before the video decoder leaves the old frame.
    // An unrelated audio drift correction must not pause a running pair.
    static func holdSound(picture:UUID?,online:Self?,offline:Bool,soundSeeking:Bool,silent:Bool) -> Bool {
        if let picture,offline || online?.ticket == picture { return true }
        return silent && soundSeeking
    }
    static func staleDrag(last:Double,now:Double,actual:Double,slider:Double,playing:Bool) -> Bool {
        playing && last.isFinite && last > 0 && now.isFinite && now-last >= 5 &&
            actual.isFinite && slider.isFinite && abs(actual-slider) >= 3
    }
}
