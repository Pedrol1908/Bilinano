// GPL-3.0 · VideoPlayerSectionPolicy / VideoPlayerSurfaceRecoveryEffects.
import Foundation
import CoreGraphics

// VideoPlayerSectionPolicy and VideoAspectRatio (686). The hosting view's
// final placement owns both dimensions. An AVKit rebind may refresh that size,
// never replace it with the previous child bounds during a transition.
struct PlayerPlacement {
    private(set) var expanded = false
    private(set) var revision:UInt = 0
    private(set) var size:CGSize?
    mutating func transition(_ full:Bool) {
        guard expanded != full else { return }
        expanded = full
        revision &+= 1
        size = nil
    }
    @discardableResult mutating func place(_ bounds:CGSize) -> Bool {
        guard bounds.width.isFinite,bounds.height.isFinite,bounds.width > 0,bounds.height > 0,
              size != bounds else { return false }
        size = bounds
        revision &+= 1
        return true
    }
    func current(_ ticket:UInt,host:CGSize) -> Bool {
        revision == ticket && size == host
    }
}

// PlaybackFirstFrameTracker and VideoPlayerSurfaceRecoveryEffects. Each watch
// belongs to just one AVPlayerItem, even if an automatic switch keeps the CID.
struct SurfaceWatch {
    enum Action:Equatable { case wait, rebind, replace }
    // No string formatting on each display sample. Ownership is kept by
    // the transport and AVKit. Neither object is retained by this key.
    struct Output:Equatable {
        let item,host:ObjectIdentifier
        init(_ item:AnyObject,_ host:AnyObject) {
            self.item = ObjectIdentifier(item)
            self.host = ObjectIdentifier(host)
        }
    }
    private var since:TimeInterval?
    private var rebound = false
    private var identity:Output?
    private var lostSince:TimeInterval?
    private var restoredPause = false
    private var startPosition:Double?

    mutating func bind(_ token:Output) {
        guard identity != token else { return }
        self = SurfaceWatch()
        identity = token
    }

    mutating func check(now:TimeInterval,visible:Bool,starting:Bool,hasFrame:Bool,inline:Bool,
                        token:Output? = nil,pausedLoss:Bool = false,position:Double? = nil) -> Action {
        if let token {
            if identity == nil { identity = token }
            guard identity == token else { return .wait }
        }
        if hasFrame {
            if since != nil || lostSince != nil || rebound || restoredPause {
                let keep = identity
                self = SurfaceWatch()
                identity = keep
            }
            return .wait
        }
        guard visible,now.isFinite else {
            since = nil; lostSince = nil; startPosition = nil
            return .wait
        }
        if !starting {
            // No new frame can be decoded by advancing a paused player.
            // Reattach just the lost output once. Never replace the source.
            since = nil; startPosition = nil
            guard pausedLoss,inline,!restoredPause else { lostSince = nil; return .wait }
            guard let lost = lostSince,now >= lost else { lostSince = now; return .wait }
            guard (now-lost)*1000 >= Double(Pai.surfaceDelayMS) else { return .wait }
            restoredPause = true
            lostSince = nil
            rebound = false
            return .rebind
        }
        lostSince = nil
        guard let start = since,now >= start else {
            since = now
            startPosition = position
            return .wait
        }
        let waited = (now-start)*1000
        if restoredPause {
            // A paused rebind may need one retry after Play. A stall, seek
            // or pause is not evidence of advancing video with lost output.
            guard let origin = startPosition,origin.isFinite,
                  let position,position.isFinite,position > origin else {
                since = now
                startPosition = position
                return .wait
            }
        }
        if inline,!rebound,waited >= Double(Pai.surfaceTimeoutMS) {
            rebound = true
            restoredPause = false
            since = now
            return .rebind
        }
        if waited >= Double(Pai.frameTimeoutMS) {
            since = nil
            return .replace
        }
        return .wait
    }
}
