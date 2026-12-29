// GPL-3.0 · BiliPai continuation policies for recovery, gestures, layout and collapse.
import Foundation
import CoreGraphics
import CoreFoundation
import AVFoundation

// Only time our own local seek. An expired network preroll, a background
// suspension and AVError.unknown alone cannot establish a local timeout.
struct LocalSeekDeadline {
    private var ticket:UUID?
    private var since:TimeInterval?
    private var last:TimeInterval?
    mutating func expired(ticket:UUID?,now:TimeInterval,eligible:Bool) -> Bool {
        guard eligible,let ticket,now.isFinite else {
            self = LocalSeekDeadline()
            return false
        }
        // Do not charge an app suspension or a long gap in polling to AVPlayer.
        defer { self.last = now }
        guard ticket == self.ticket,let since,let last,now >= last,now-last <= 1 else {
            self.ticket = ticket
            self.since = now
            return false
        }
        guard now - since >= Double(Pai.stallTimeoutMS) / 1000 else { return false }
        self = LocalSeekDeadline()
        return true
    }
}

// PlayerErrorRecoveryPolicy: local player-operation timeouts are not network I/O.
struct PlayerTimeoutRecovery: Sendable {
    static var localSeek:NSError {
        NSError(domain:"BiliPaiPlayerTimeout",code:1,userInfo:[NSLocalizedDescriptionKey:"本机视频定位超时"])
    }
    private(set) var retries = 0
    static func isLocalTimeout(_ error: NSError?, status: Int = 0) -> Bool {
        // Transport status and concrete network causes take precedence over
        // wrapper text. AVError.unknown (-11800) by itself is not a timeout.
        guard let error, !(400...599).contains(status),
              SourceRecovery.classify(status:status,error:error) == .other else { return false }
        var cause: NSError? = error
        var local = false
        for _ in 0..<SourceRecovery.causeLimit {
            guard let current = cause else { break }
            if current.domain == NSURLErrorDomain { return false }
            let text = [current.localizedDescription,current.localizedFailureReason ?? "",current.domain]
                .joined(separator:" ").lowercased()
            if current.domain == "BiliPaiPlayerTimeout" ||
                text.contains("detaching surface timed out") || text.contains("setting foreground mode timed out") ||
                text.contains("player release timed out") || text.contains("exotimeoutexception") { local = true }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return local
    }
    mutating func consume(_ error: NSError?, status: Int = 0) -> Bool {
        guard Self.isLocalTimeout(error, status: status), retries < 1 else { return false }
        retries += 1
        return true
    }
    mutating func reset() { retries = 0 }
}

// VideoDetailEntryWorkHandoff + VideoDetailEntryLoadPolicy. Keep the
// released phases for the navigation entry, including switches within it.
// A missing placement signal (wide layout) uses the two-frame path.
struct DetailEntryWork:Equatable,Sendable {
    enum Phase:Int,Sendable { case content,playback,comments,related }
    let stagger:Bool
    private(set) var phase:Phase
    private var elapsed = 0
    init(stagger:Bool) {
        self.stagger = stagger
        phase = stagger ? .content : .related
    }
    func playbackReady(reusing:Bool,settled:Bool) -> Bool {
        reusing || (settled && phase != .content)
    }
    var commentsReady:Bool { phase == .comments || phase == .related }
    var relatedReady:Bool { phase == .related }
    mutating func suspend() { elapsed = 0 }
    mutating func frame(visible:Bool,bodyPlaced:Bool?,playerPlaced:Bool?) -> Phase? {
        guard visible,!relatedReady else { suspend(); return nil }
        let next:Phase
        let neededFrames:Int
        switch phase {
        case .content:
            guard bodyPlaced != false else { suspend(); return nil }
            next = .playback
            neededFrames = bodyPlaced == true ? 1 : 2
        case .playback:
            guard playerPlaced != false else { suspend(); return nil }
            next = .comments
            neededFrames = 2
        case .comments:
            next = .related
            neededFrames = 2
        case .related:return nil
        }
        elapsed += 1
        guard elapsed >= neededFrames else { return nil }
        elapsed = 0
        phase = next
        return next
    }
    // VideoDetailEntryReveal. Manual starts reveal the player's own frame
    // directly. A failure never animates the old cover over the retry controls.
    static func fadeMS(automatic:Bool,reduced:Bool,failed:Bool) -> Int {
        automatic && !failed ? (reduced ? 100 : 150) : 0
    }
}

enum PlaybackHandoff: Equatable, Sendable {
    case keep, stop
    static func onDetailDisappear(fullScreen: Bool, pictureInPicture: Bool, handedOff: Bool) -> Self {
        fullScreen || pictureInPicture || handedOff ? .keep : .stop
    }
}

struct TrackSwitchGate<Value: Equatable> {
    struct Pending { let previous: Value; let target: Value; let position: Double; let autoplay: Bool; let id: UUID }
    private(set) var pending: Pending?
    private var canRestore = true
    mutating func begin(from: Value, to: Value, position: Double, autoplay: Bool) {
        let origin = pending?.previous ?? from
        if pending == nil { canRestore = true }
        pending = Pending(previous: origin, target: to, position: position.isFinite ? max(0, position) : 0,
                          autoplay: autoplay, id: UUID())
    }
    // A seek made while the replacement is preparing supersedes the
    // original switch point. Installing a new mirror is not a user seek.
    mutating func move(to position:Double,installing:Bool) {
        guard !installing,let old = pending,position.isFinite,position >= 0,position < Double(Int.max) else { return }
        pending = Pending(previous:old.previous,target:old.target,position:position,
                          autoplay:old.autoplay,id:old.id)
    }
    // The requested quality can stay the same while a temporary rate
    // selects a different DASH representation. Keep the original rollback
    // point and menu id. An older load cannot retarget a later tap.
    @discardableResult mutating func retarget(_ value:Value,for id:UUID) -> Bool {
        guard let old = pending,old.id == id else { return false }
        if old.target != value {
            pending = Pending(previous:old.previous,target:value,position:old.position,
                              autoplay:old.autoplay,id:old.id)
        }
        return true
    }
    // playurl can renew both signatures during an unconfirmed switch. A
    // missing old representation can still allow a commit, never a rollback
    // to the expired manifest, nor a retry of the new target as its own backup.
    @discardableResult mutating func reissue(previous:Value?,target:Value,for id:UUID) -> Bool {
        guard let old = pending,old.id == id else { return false }
        canRestore = previous != nil && previous != target
        pending = Pending(previous:previous ?? target,target:target,position:old.position,
                          autoplay:old.autoplay,id:old.id)
        return true
    }
    @discardableResult mutating func commit(ifReady ready: Bool, current: Value) -> Bool {
        guard ready, let pending, pending.target == current else { return false }
        self.pending = nil
        return true
    }
    mutating func rollback(for current: Value? = nil) -> Pending? {
        guard let pending, current == nil || current == pending.target else { return nil }
        self.pending = nil
        return canRestore ? pending : nil
    }
    mutating func reset() { pending = nil; canRestore = true }
}

enum PlaybackRemoteIntent {
    static func playIsNoop(requested: Bool, playing: Bool, buffering: Bool, interruption: Bool) -> Bool {
        requested && (playing || buffering) && !interruption
    }
    static func pauseIsNoop(requested: Bool, playing: Bool, buffering: Bool) -> Bool {
        !requested && !playing && !buffering
    }
}

// ProfileLayoutPolicy: both iPad panes share one background. SwiftUI
// provides the measured scroll offset already corrected for the pinned inset.
enum ProfileScroll {
    static func depth(rail:Double,feed:Double) -> Double {
        max(0,rail.isFinite ? rail : 0,feed.isFinite ? feed : 0)
    }
    static func parallax(offset:Double,height:Double) -> Double {
        guard height.isFinite,offset.isFinite,height > 0,offset > 0 else { return 0 }
        return -min(offset * 0.35,height * 0.45)
    }
}

enum FreeDragReturn {
    enum Claim: Equatable { case continueDrag, claim, yield }
    // VideoDetailPhoneInlineLayout only gives the detail pane on a portrait
    // phone to this recognizer. Layout and hit regions are frozen on touch-down.
    struct Region {
        let owner:String
        let host:CGRect
        let top:CGFloat
        let blocked:[CGRect]
        let atTop,discussion,rtl:Bool
        static func eligible(phone:Bool,size:CGSize,fullscreen:Bool,reduced:Bool,suppressed:Bool) -> Bool {
            phone && size.width.isFinite && size.height.isFinite && size.width > 1 && size.height >= size.width &&
                !fullscreen && !reduced && !suppressed
        }
        func accepts(_ p:CGPoint) -> Bool {
            guard host.contains(p),top >= host.minY,p.y > top else { return false }
            let leading = rtl ? host.maxX - p.x : p.x - host.minX
            return leading >= 24 && !blocked.contains { $0.contains(p) }
        }
        func claim(from down:CGPoint,to point:CGPoint) -> Claim {
            let dx = Double(point.x-down.x),dy = Double(point.y-down.y)
            return FreeDragReturn.claim(enabled:accepts(down),downY:Double(down.y),playerBottom:Double(top),
                totalDx:dx,totalDy:dy,touchSlop:10,childConsumed:false,
                allowHorizontalSwipe:true,allowPullDown:atTop && !discussion,
                postScrollUnconsumedX:0,postScrollUnconsumedY:0,density:1,allowBottomSwipeUp:true,
                hostHeight:Double(host.height),downLocalY:Double(down.y-host.minY))
        }
    }

    // The winning sample is the anchor. Neither the preview nor the final
    // commit may use the distance the child had before gesture arbitration.
    struct Track {
        let region:Region
        let down:CGPoint
        private(set) var anchor:CGPoint?
        private(set) var point:CGPoint
        private var samples:[(point:CGPoint,time:Double)] = []
        init?(region:Region,down:CGPoint,time:Double) {
            guard region.accepts(down),time.isFinite else { return nil }
            self.region = region
            self.down = down
            self.point = down
            samples = [(down,time)]
        }
        private mutating func observe(_ p:CGPoint,time:Double) -> Bool {
            guard p.x.isFinite,p.y.isFinite,time.isFinite,time >= (samples.last?.time ?? time) else { return false }
            samples.removeAll { time - $0.time > 0.10 }
            if time == samples.last?.time { samples.removeLast() }
            samples.append((p,time))
            return true
        }
        mutating func move(_ p:CGPoint,time:Double) -> Claim {
            guard observe(p,time:time) else { return .yield }
            point = p
            if anchor != nil { return .claim }
            let decision = region.claim(from:down,to:p)
            if decision == .claim { anchor = p }
            return decision
        }
        // Use the last moved point for displacement, but include lift time
        // when measuring velocity. Holding still before lift removes a fling.
        mutating func end(_ p:CGPoint,time:Double) -> Bool {
            anchor != nil && observe(p,time:time)
        }
        var delta:CGSize {
            guard let anchor else { return .zero }
            return CGSize(width:point.x-anchor.x,height:point.y-anchor.y)
        }
        var velocity:CGSize {
            guard let first = samples.first,let last = samples.last,last.time-first.time > 0.001 else { return .zero }
            let dt = CGFloat(last.time-first.time)
            return CGSize(width:(last.point.x-first.point.x)/dt,height:(last.point.y-first.point.y)/dt)
        }
        var shouldCommit:Bool {
            guard anchor != nil else { return false }
            return FreeDragReturn.shouldCommit(dx:Double(delta.width),dy:Double(delta.height),
                velocityX:Double(velocity.width),velocityY:Double(velocity.height),
                width:Double(region.host.width),height:Double(region.host.height),density:1)
        }
    }
    static let previewFraction = 0.44
    static let maxVelocity = 4800.0
    static let maxProgress = 0.999
    static let minScale = 0.60
    static let returnMs = 170

    // SharedContainerFreeDragPhysics. Values are in points relative to the
    // host's center, so SwiftUI can apply scale, tilt and translation just once.
    struct Pose:Equatable,Sendable {
        var x = 0.0
        var y = 0.0
        var scale = 1.0
        var tilt = 0.0
        var rounding = 0.0
    }
    static func follow(dx:Double,dy:Double,touchX:Double,touchY:Double,width:Double,height:Double,grab:Pose) -> Pose {
        guard width.isFinite,height.isFinite,width > 1,height > 1,dx.isFinite,dy.isFinite,
              grab.scale.isFinite,grab.scale > 0 else { return Pose() }
        let extent = referenceExtent(width:width,height:height)
        let d = hypot(dx,dy) / extent
        guard d.isFinite,d > 0 else { return grab }
        let t = min(1,d / maxProgress)
        let corner = t * (1 + t * (1 - t))
        let scale = grab.scale + (minScale - grab.scale) * corner
        let angle = grab.tilt + (1.2 * min(1,max(-1,dx / extent)) - grab.tilt) * corner
        let radians = (angle - grab.tilt) * .pi / 180
        let px = touchX.isFinite ? min(width,max(0,touchX)) - width / 2 : grab.x
        let py = touchY.isFinite ? min(height,max(0,touchY)) - height / 2 : grab.y
        let ax = (px - grab.x) * scale / grab.scale
        let ay = (py - grab.y) * scale / grab.scale
        return Pose(x:px + dx - (ax * cos(radians) - ay * sin(radians)),
                    y:py + dy - (ax * sin(radians) + ay * cos(radians)),
                    scale:scale,tilt:angle,rounding:grab.rounding + (1 - grab.rounding) * corner)
    }
    // The iOS detail has no shared host animation to query. Drive its open
    // fraction using the same 170 ms cubic transition as the 681 preview.
    static func returnFraction(_ fraction:Double) -> Double {
        guard fraction.isFinite,fraction > 0 else { return 0 }
        guard fraction < 1 else { return 1 }
        func curve(_ t:Double,_ a:Double,_ b:Double) -> Double {
            let u = 1 - t
            return 3*u*u*t*a + 3*u*t*t*b + t*t*t
        }
        var low = 0.0,high = 1.0
        for _ in 0..<22 {
            let t = (low + high) / 2
            if curve(t,0.28,0.48) < fraction { low = t } else { high = t }
        }
        return curve((low + high) / 2,0.33,1)
    }
    static func releaseVelocity(_ value:Double) -> Double {
        value.isFinite ? min(maxVelocity,max(-maxVelocity,value)) : 0
    }
    private static func smooth(_ value:Double) -> Double {
        let t = min(1,max(0,value))
        return t * t * (3 - 2 * t)
    }
    struct Motion:Equatable {
        private(set) var release:Double?
        private var pose = Pose()
        private var grab = Pose()
        private var vx = 0.0,vy = 0.0
        private var baseX = 0.0,baseY = 0.0
        private var depth = 0.0
        func sample(now:Double) -> Pose {
            guard let release else { return pose }
            guard now.isFinite,now > release else { return pose }
            let elapsed = now - release
            let progress = elapsed * 1000 / Double(FreeDragReturn.returnMs)
            if progress >= 1 { return Pose() }
            let remaining = 1 - FreeDragReturn.returnFraction(progress)
            let edge = min(0.08,depth * 0.25)
            let tail = edge > 0 ? FreeDragReturn.smooth(depth * remaining / edge) : 0
            let inertia = min(0.17,elapsed) * remaining * remaining * tail
            return Pose(x:pose.x * remaining + vx * inertia,
                        y:pose.y * remaining + vy * inertia,
                        scale:1 + (pose.scale - 1) * remaining,
                        tilt:pose.tilt * FreeDragReturn.smooth(remaining),
                        rounding:pose.rounding * remaining)
        }
        mutating func begin(now:Double,dx:Double,dy:Double) {
            grab = sample(now:now)
            baseX = grab == Pose() ? 0 : dx
            baseY = grab == Pose() ? 0 : dy
            release = nil
        }
        mutating func follow(dx:Double,dy:Double,touchX:Double,touchY:Double,width:Double,height:Double) {
            pose = FreeDragReturn.follow(dx:dx - baseX,dy:dy - baseY,touchX:touchX + baseX,touchY:touchY + baseY,
                                         width:width,height:height,grab:grab)
            let d = FreeDragReturn.progress(dx:dx - baseX,dy:dy - baseY,width:width,height:height)
            if d > 0 || grab == Pose() { depth = FreeDragReturn.previewFraction * d }
        }
        mutating func cancel(now:Double,velocityX:Double,velocityY:Double) {
            guard release == nil,pose != Pose() else { return }
            release = now
            vx = FreeDragReturn.releaseVelocity(velocityX)
            vy = FreeDragReturn.releaseVelocity(velocityY)
        }
    }
    static func referenceExtent(width: Double, height: Double) -> Double {
        max(1, min(width, height) * 0.80)
    }
    static func progress(dx: Double, dy: Double, width: Double, height: Double) -> Double {
        guard dx.isFinite, dy.isFinite, width > 1, height > 1 else { return 0 }
        let extent = referenceExtent(width: width, height: height)
        return min(maxProgress, max(0, hypot(dx, dy) / extent))
    }
    static func depthVelocity(dx: Double, dy: Double, vx: Double, vy: Double, extent: Double) -> Double {
        let distance = hypot(dx, dy)
        guard extent > 0, distance > 0, distance < extent * maxProgress else { return 0 }
        return max(0, (dx * vx + dy * vy) / (distance * extent))
    }
    static func shouldCommit(dx: Double, dy: Double, velocityX: Double, velocityY: Double,
                             width: Double, height: Double, density: Double = 3) -> Bool {
        guard dx.isFinite, dy.isFinite, width > 1, height > 1 else { return false }
        let d = max(0.5, density.isFinite ? density : 3)
        let short = min(width, height)
        let dist = hypot(dx, dy)
        let vx = velocityX.isFinite ? velocityX : 0
        let vy = velocityY.isFinite ? velocityY : 0
        let speed = hypot(vx, vy)
        let radial = dist > 1 ? (dx * vx + dy * vy) / dist : speed
        if radial < -520 * d && dist < short * 0.48 { return false }
        if speed >= 780 * d && radial >= 260 * d && dist >= 28 * d { return true }
        return dist >= short * 0.24
    }
    static func claim(enabled: Bool, downY: Double, playerBottom: Double, totalDx: Double, totalDy: Double,
                      touchSlop: Double, childConsumed: Bool, allowHorizontalSwipe: Bool,
                      allowPullDown: Bool, postScrollUnconsumedX: Double, postScrollUnconsumedY: Double,
                      density: Double, allowBottomSwipeUp:Bool = false,
                      hostHeight:Double = 0,downLocalY:Double? = nil) -> Claim {
        guard enabled,downY.isFinite,playerBottom.isFinite,touchSlop.isFinite,density.isFinite else { return .yield }
        if playerBottom > 0, downY <= playerBottom { return .yield }
        guard totalDx.isFinite, totalDy.isFinite else { return .yield }
        let slop = max(1, touchSlop)
        let ax = abs(totalDx), ay = abs(totalDy), dist = hypot(totalDx, totalDy)
        if dist < slop { return .continueDrag }
        let horizontal = ax >= ay * 1.1
        let downward = totalDy > 0 && ay >= ax * 1.1
        let upward = totalDy < 0 && ay >= ax * 1.1
        if upward {
            let y = downLocalY ?? downY
            let edge = 64 * max(1,density)
            guard allowBottomSwipeUp,hostHeight.isFinite,hostHeight > 0,y.isFinite,y >= 0,y <= hostHeight,
                  y >= hostHeight - edge else { return .yield }
            return .claim
        }
        if !childConsumed {
            if horizontal && allowHorizontalSwipe { return .claim }
            if downward && allowPullDown { return .claim }
            return dist > slop * 2 ? .yield : .continueDrag
        }
        let boundary = 6 * max(1, density)
        if horizontal && allowHorizontalSwipe && abs(postScrollUnconsumedX) >= boundary && postScrollUnconsumedX * totalDx > 0 { return .claim }
        if downward && allowPullDown && postScrollUnconsumedY >= boundary { return .claim }
        if abs(postScrollUnconsumedX) < 0.5 && abs(postScrollUnconsumedY) < 0.5 && dist > slop * 1.6 { return .yield }
        return .continueDrag
    }
}

enum PlayerZoomInput {
    static func allowsPinch(ready: Bool, audioOnly: Bool, live: Bool, pictureInPicture: Bool, hasError: Bool) -> Bool {
        ready && !audioOnly && !live && !pictureInPicture && !hasError
    }
    static func allowsPan(scale: Double, pinching: Bool, controlsVisible: Bool, chapterPosition: Int,
                          startX: Double, startY: Double, width: Double, height: Double) -> Bool {
        guard scale > 1.01, !pinching, width > 0, height > 0 else { return false }
        guard controlsVisible else { return true }
        if chapterPosition == 2, startY < 72 { return false }
        if startY > height - 76 { return false }
        return startX >= 0 && startX <= width
    }
}

struct InlineCollapseState: Sendable {
    private(set) var offsetPx: Double
    private(set) var restoreRequested: Bool
    private(set) var layoutReconciled = false
    var autoPaused = false
    private var boundCid = 0
    private var lastRange = 0.0
    private var lastWidth = 0.0
    private var lastHeight = 0.0
    private var lastExpanded = 0.0
    private var pendingFraction: Double?
    private var lastEnabled: Bool?
    init(offsetPx: Double = 0, restoreRequested: Bool = false) {
        self.offsetPx = offsetPx; self.restoreRequested = restoreRequested
    }
    var progress: Double {
        guard lastRange > 0 else { return offsetPx < 0 ? 1 : 0 }
        return min(1, max(0, -offsetPx / lastRange))
    }
    mutating func bindMedia(_ cid: Int) {
        guard cid > 0 else { return }
        if boundCid != 0 && boundCid != cid { reset() }
        boundCid = cid
    }
    mutating func updateOffset(_ value: Double) { offsetPx = value.isFinite ? min(0, value) : 0 }
    mutating func reset() { autoPaused = false; pendingFraction = nil; offsetPx = 0; restoreRequested = false; layoutReconciled = false }
    mutating func reconcileLayout(collapseEnabled:Bool,collapseRangePx:Double,widthPx:Double = 0,
                                  heightPx:Double = 0,expandedHeightPx:Double = 0) {
        let range = collapseRangePx.isFinite ? max(0,collapseRangePx) : 0
        let expanded = expandedHeightPx.isFinite && expandedHeightPx > 0 ? expandedHeightPx : lastExpanded
        if lastEnabled == collapseEnabled,lastRange == range,lastWidth == widthPx,
           lastHeight == heightPx,lastExpanded == expanded { return }
        lastEnabled = collapseEnabled
        let windowChanged = lastWidth > 0 && widthPx > 0 && (widthPx != lastWidth || heightPx != lastHeight)
        let resized = lastExpanded > 0 && lastExpanded != expanded
        if !collapseEnabled { pendingFraction = nil }
        else if windowChanged || resized || pendingFraction != nil || (range == 0 && lastRange > 0) {
            let fraction = pendingFraction ?? (lastRange > 0 ? min(1,max(0,-offsetPx / lastRange)) : 0)
            pendingFraction = range == 0 ? fraction : nil
            offsetPx = -fraction * range
            layoutReconciled = false
            restoreRequested = false
        }
        lastRange = range
        lastWidth = widthPx
        lastHeight = heightPx
        lastExpanded = expanded
        if offsetPx >= 0 { return }
        if !collapseEnabled { restore(); return }
        if offsetPx < -range { offsetPx = -range; layoutReconciled = true }
    }
    mutating func restore() { pendingFraction = nil; offsetPx = 0; restoreRequested = true; layoutReconciled = false }
    mutating func consume(_ delta: Double) -> Double {
        guard delta.isFinite, delta != 0, lastEnabled == true else { return 0 }
        restoreRequested = false; layoutReconciled = false
        let next = min(0, max(-lastRange, offsetPx + delta))
        let consumed = next - offsetPx
        offsetPx = next
        return consumed
    }
    static func preScroll(currentOffsetPx: Double, deltaPx: Double, minOffsetPx: Double, enabled: Bool, fullscreen: Bool) -> Double {
        guard enabled, !fullscreen, deltaPx < 0, currentOffsetPx > minOffsetPx else { return 0 }
        return max(deltaPx, minOffsetPx - currentOffsetPx)
    }
    static func postScroll(currentOffsetPx: Double, deltaPx: Double, minOffsetPx: Double, enabled: Bool, fullscreen: Bool) -> Double {
        guard enabled, !fullscreen, deltaPx > 0, currentOffsetPx < 0 else { return 0 }
        return min(deltaPx, -currentOffsetPx)
    }
}

struct TabletVideoLayoutPolicy: Equatable, Sendable {
    let primaryRatio: Double
    let playerMaxWidthDp: Int
    let infoMaxWidthDp: Int
    let useTabletopLayout: Bool
    static func resolve(widthDp: Int, heightDp: Int = Int.max, tabletop: Bool = false) -> Self {
        if widthDp >= 1600 { return Self(primaryRatio: 0.66, playerMaxWidthDp: 1240, infoMaxWidthDp: 1160, useTabletopLayout: tabletop) }
        if !tabletop, heightDp > 0, heightDp < 480 { return Self(primaryRatio: 0.56, playerMaxWidthDp: 1080, infoMaxWidthDp: 1000, useTabletopLayout: false) }
        return Self(primaryRatio: tabletop ? 0.55 : 0.72, playerMaxWidthDp: 1080, infoMaxWidthDp: 1000, useTabletopLayout: tabletop)
    }
    static func theaterPlayerSize(availableWidthDp: Double, screenHeightDp: Int, theater: Bool,
                                  tabletop: Bool, maxWidthDp: Int) -> (width: Double, height: Double) {
        let safeWidth = max(1, availableWidthDp)
        if !theater {
            if !tabletop, screenHeightDp > 0, screenHeightDp < 480 {
                let cap = max(180, Double(screenHeightDp) * 0.68)
                let width = min(safeWidth, Double(maxWidthDp), cap * 16 / 9)
                return (width, width * 9 / 16)
            }
            let width = min(safeWidth, Double(maxWidthDp))
            return (width, width * 9 / 16)
        }
        let cap = max(240, Double(screenHeightDp) * 0.68)
        let width = min(safeWidth, cap * 16 / 9)
        return (width, width * 9 / 16)
    }
    static func shouldDockTabletopControls(tabletop: Bool, lowerHeightDp: Int, companionPane: Bool) -> Bool {
        tabletop && !companionPane && lowerHeightDp >= 180 + 79
    }
}

enum VideoStatusBarBackdrop {
    static let blurRadius = 24.0
    static let scrimAlpha = 0.34
    static func shouldRenderBlur(hasFrame: Bool, hasCover: Bool, collapseProgress: Double,
                                 reduceTransparency: Bool, increasedContrast: Bool) -> Bool {
        guard !reduceTransparency, !increasedContrast, collapseProgress < 1 else { return false }
        return hasFrame || hasCover
    }
    static func fallbackOpacity(reduceTransparency: Bool, increasedContrast: Bool) -> Double {
        reduceTransparency || increasedContrast ? 1.0 : 0.78
    }
    static func topStripHeight(containerHeight: Double, viewportHeight: Double, fill: Bool) -> Double {
        guard !fill, containerHeight > 0, viewportHeight > 0 else { return 0 }
        let leftover = max(0, containerHeight - viewportHeight)
        return leftover <= 1 ? 0 : (leftover / 2).rounded(.down)
    }
}

// 677 DanmakuSegmentWindowPolicy.
enum DanmakuSegmentWindow {
    static let segmentDurationMs = 360_000
    static func index(positionMs: Double) -> Int {
        guard positionMs.isFinite,positionMs > 0 else { return 1 }
        guard let step = Int(exactly:floor(positionMs / Double(segmentDurationMs))),step < Int.max else { return Int.max }
        return step + 1
    }
    static func window(positionMs: Double, totalSegments: Int) -> [Int] {
        let total = max(1, totalSegments)
        let anchor = min(total, max(1, index(positionMs: positionMs)))
        return (anchor > 1 ? [anchor-1] : []) + [anchor] + (anchor < total ? [anchor+1] : [])
    }
    static func shouldReplace(active: [Int], positionMs: Double, totalSegments: Int) -> Bool {
        Set(active) != Set(window(positionMs: positionMs, totalSegments: totalSegments))
    }
    static func shouldRequest(active: [Int], pending: [Int], inFlight: Bool, positionMs: Double, totalSegments: Int,
                              hasMissing: Bool = false, sourceChanged: Bool = false) -> Bool {
        let requested = Set(window(positionMs: positionMs, totalSegments: totalSegments))
        if Set(active) == requested && !hasMissing && !sourceChanged { return false }
        return !inFlight || Set(pending) != requested
    }
    static func shouldCancelPending(pending: [Int], positionMs: Double, totalSegments: Int) -> Bool {
        !pending.isEmpty && Set(pending) != Set(window(positionMs: positionMs, totalSegments: totalSegments))
    }
}

struct DanmakuMergeItem: Equatable, Sendable {
    let id: String
    let timeMs: Int
    let text: String
    let userID: String
    let likes: Int
    init(id: String = UUID().uuidString, timeMs: Int, text: String, userID: String = "", likes: Int = 0) {
        self.id = id; self.timeMs = timeMs; self.text = text; self.userID = userID; self.likes = likes
    }
}
struct DanmakuMergedItem: Equatable, Sendable {
    let id: String; let timeMs: Int; let text: String; let originalText: String; let userID: String; let likes: Int; let count: Int
}
enum DanmakuMergerPolicy {
    static func deduplicate(_ items: [DanmakuMergeItem]) -> [DanmakuMergeItem] {
        var seen = Set<String>(); return items.filter { $0.id.isEmpty || seen.insert($0.id).inserted }
    }
    static func merge(_ source: [DanmakuMergeItem], intervalMs: Int = 15_000, countThreshold: Int = 2,
                      suppressThreshold: Int = 0, mergeIntoSingle: Bool = true) -> [DanmakuMergedItem] {
        guard !source.isEmpty else { return [] }
        let threshold = max(2, countThreshold), suppress = max(0, suppressThreshold)
        var groups: [String: [DanmakuMergeItem]] = [:]
        var order: [String] = []
        for item in source { if groups[item.text] == nil { order.append(item.text) }; groups[item.text, default: []].append(item) }
        var output: [DanmakuMergedItem] = []
        func settle(_ batch: [DanmakuMergeItem]) {
            guard !batch.isEmpty, !(suppress > 0 && batch.count >= suppress) else { return }
            if batch.count == 1 || !mergeIntoSingle {
                for item in batch { output.append(DanmakuMergedItem(id:item.id,timeMs:item.timeMs,text:item.text,originalText:item.text,userID:item.userID,likes:item.likes,count:1)) }
                return
            }
            let base = batch[0], count = batch.count
            let text = count >= threshold ? base.text + " x\(count)" : base.text
            output.append(DanmakuMergedItem(id:base.id,timeMs:base.timeMs,text:text,originalText:base.text,userID:base.userID,likes:batch.reduce(0){ $0 + min(Int.max - $0,max(0,$1.likes)) },count:count))
        }
        for text in order {
            let items = groups[text] ?? []
            if items.count == 1,let item = items.first {
                output.append(DanmakuMergedItem(id:item.id,timeMs:item.timeMs,text:item.text,originalText:item.text,userID:item.userID,likes:item.likes,count:1))
                continue
            }
            var batch: [DanmakuMergeItem] = []
            for item in items {
                if let first = batch.first, item.timeMs - first.timeMs > intervalMs { settle(batch); batch = [item] }
                else { batch.append(item) }
            }
            settle(batch)
        }
        return output.sorted { $0.timeMs < $1.timeMs }
    }
}

enum DanmakuEasing: Equatable, Sendable { case linear, quadraticEaseOut }
struct AdvancedDanmaku: Equatable, Sendable {
    let content: String; let startTimeMs: Int; let durationMs: Int; let startX: Double; let startY: Double
    let alphaStart: Double; let alphaEnd: Double; let rotateZ: Double; let rotateY: Double
    let endX: Double; let endY: Double; let translationDurationMs: Int; let translationDelayMs: Int
    let noStroke: Bool; let easing: DanmakuEasing; let path: [(x: Double, y: Double)]
    static func == (lhs: AdvancedDanmaku, rhs: AdvancedDanmaku) -> Bool {
        lhs.content == rhs.content && lhs.startTimeMs == rhs.startTimeMs && lhs.durationMs == rhs.durationMs &&
        lhs.startX == rhs.startX && lhs.startY == rhs.startY && lhs.alphaStart == rhs.alphaStart && lhs.alphaEnd == rhs.alphaEnd &&
        lhs.rotateZ == rhs.rotateZ && lhs.rotateY == rhs.rotateY && lhs.endX == rhs.endX && lhs.endY == rhs.endY &&
        lhs.translationDurationMs == rhs.translationDurationMs && lhs.translationDelayMs == rhs.translationDelayMs &&
        lhs.noStroke == rhs.noStroke && lhs.easing == rhs.easing && lhs.path.count == rhs.path.count &&
        zip(lhs.path, rhs.path).allSatisfy { $0.x == $1.x && $0.y == $1.y }
    }
    func position(at elapsedMs:Int) -> (x:Double,y:Double) {
        let linear = translationProgress(elapsedMs:elapsedMs)
        let progress = easing == .quadraticEaseOut ? linear * (2 - linear) : linear
        if !path.isEmpty { return pathPoint(at:progress) }
        return (startX + (endX - startX) * progress,startY + (endY - startY) * progress)
    }
    func translationProgress(elapsedMs: Int) -> Double {
        guard elapsedMs > translationDelayMs, translationDurationMs > 0 else { return elapsedMs <= translationDelayMs ? 0 : 1 }
        return min(1, max(0, Double(elapsedMs - translationDelayMs) / Double(translationDurationMs)))
    }
    func alpha(at elapsedMs: Int) -> Double {
        guard durationMs > 0 else { return alphaEnd }
        let p = min(1, max(0, Double(elapsedMs) / Double(durationMs)))
        return alphaStart + (alphaEnd - alphaStart) * p
    }
    func pathPoint(at progress: Double) -> (x: Double, y: Double) {
        guard let first = path.first else { return (startX, startY) }
        guard path.count > 1 else { return first }
        let p = min(1, max(0, progress.isFinite ? progress : 0))
        var lengths: [Double] = []
        var total = 0.0
        for i in 1..<path.count {
            let dx = (path[i].x - path[i-1].x) * AdvancedDanmakuParser.referenceWidth
            let dy = (path[i].y - path[i-1].y) * AdvancedDanmakuParser.referenceHeight
            let length = hypot(dx,dy)
            lengths.append(length)
            total += length
        }
        guard total > 0 else { return first }
        var remaining = p * total
        for i in 0..<lengths.count {
            if remaining <= lengths[i] || i == lengths.count - 1 {
                let t = lengths[i] > 0 ? min(1, remaining / lengths[i]) : 1
                return (path[i].x + (path[i+1].x - path[i].x) * t, path[i].y + (path[i+1].y - path[i].y) * t)
            }
            remaining -= lengths[i]
        }
        return path.last ?? first
    }
}
enum AdvancedDanmakuParser {
    static let referenceWidth = 672.0, referenceHeight = 438.0
    private static func coord(_ value: Double, width: Double) -> Double {
        guard value.isFinite else { return 0 }
        let normalized = value.rounded(.towardZero) == value ? value / width : value
        return min(1, max(0, normalized))
    }
    static func parse(_ text: String, startTimeMs: Int) -> AdvancedDanmaku? {
        guard text.utf8.count <= 65_536,let data = text.data(using:.utf8),
              let row = (try? JSONSerialization.jsonObject(with:data)) as? [Any],row.count >= 5,
              let content = row[4] as? String,!content.isEmpty else { return nil }
        func number(_ index:Int) -> Double? {
            guard row.indices.contains(index) else { return nil }
            if let numeric = row[index] as? NSNumber {
                guard CFGetTypeID(numeric) != CFBooleanGetTypeID(),numeric.doubleValue.isFinite else { return nil }
                return numeric.doubleValue
            }
            let value = Double((row[index] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines))
            guard let value,value.isFinite else { return nil }
            return value
        }
        let duration = number(3) ?? 1
        let td = number(9) ?? duration
        let delay = number(10) ?? 0
        guard duration > 0,td >= 0,delay >= 0,
              let durationMS = Int(exactly:(duration * 1000).rounded(.towardZero)),durationMS > 0,
              let tdMS = Int(exactly:(td * 1000).rounded(.towardZero)),
              let delayMS = Int(exactly:delay.rounded(.towardZero)) else { return nil }
        let startX = coord(number(0) ?? 0,width:referenceWidth)
        let startY = coord(number(1) ?? 0,width:referenceHeight)
        let parts = (row[2] as? String ?? "").components(separatedBy:"-")
            .map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
        var alphaStart = 1.0,alphaEnd = 1.0
        if parts.count == 2,let a = Double(parts[0]),let b = Double(parts[1]),a.isFinite,b.isFinite {
            alphaStart = min(1,max(0,a)); alphaEnd = min(1,max(0,b))
        }
        let rz = number(5) ?? 0,ry = number(6) ?? 0
        let endX = number(7).map { coord($0,width:referenceWidth) } ?? startX
        let endY = number(8).map { coord($0,width:referenceHeight) } ?? startY
        func flag(_ index:Int) -> String? {
            guard row.indices.contains(index) else { return nil }
            if let n = row[index] as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
                return n.stringValue
            }
            return row[index] as? String
        }
        let noStroke = flag(11) == "true"
        let easing:DanmakuEasing = flag(13) == "0" ? .quadraticEaseOut : .linear
        var path: [(x: Double, y: Double)] = []
        if row.count > 14, let pathData = row[14] as? String, !pathData.isEmpty { path = parsePath(pathData) }
        if let first = path.first,Float(first.x) != Float(startX) || Float(first.y) != Float(startY) {
            path.insert((startX,startY),at:0)
        }
        return AdvancedDanmaku(content: content, startTimeMs: startTimeMs, durationMs: durationMS,
            startX: startX, startY: startY, alphaStart: alphaStart, alphaEnd: alphaEnd, rotateZ: rz, rotateY: ry,
            endX: endX, endY: endY, translationDurationMs: tdMS,
            translationDelayMs: delayMS, noStroke: noStroke, easing: easing, path: path)
    }
    // DanmakuParser.parseBasPath: even fractional path coordinates are pixels.
    // Keep the raw cursor outside the viewport until each relative move is applied.
    private static let pathToken = try? NSRegularExpression(pattern:#"[MLml]|-?\d+(?:\.\d+)?"#)
    private static func parsePath(_ source:String) -> [(x:Double,y:Double)] {
        guard let pathToken else { return [] }
        let text = source as NSString
        var points:[(x:Double,y:Double)] = []
        var relative = false
        var x = 0.0,y = 0.0
        var params:[Double] = []
        func flush() {
            for i in stride(from:0,to:params.count-1,by:2) {
                x = (relative ? x : 0) + params[i]
                y = (relative ? y : 0) + params[i+1]
                points.append((min(1,max(0,x/referenceWidth)),min(1,max(0,y/referenceHeight))))
            }
            params.removeAll(keepingCapacity:true)
        }
        for match in pathToken.matches(in:source,range:NSRange(location:0,length:text.length)) {
            let token = text.substring(with:match.range)
            switch token {
            case "M","L","m","l":
                flush()
                relative = token == "m" || token == "l"
            default:
                guard let value = Double(token),value.isFinite,abs(value) <= 100_000 else { return points }
                params.append(value)
            }
        }
        flush()
        return points
    }
}

// C01 VideoInfoDisplayPolicy / VideoActionFeedbackPolicy.
struct VideoFeedbackPlacement: Equatable, Sendable { enum Anchor: Equatable, Sendable { case bottomCenter, bottomTrailing }; let anchor: Anchor; let bottomInset: Double; let sideInset: Double }
// VideoDetailResponse, VideoPlaybackViewModel and VideoInfoSection. When the
// session or CID changes, neither pending nor already visible tags may follow it.
struct DetailTagRequest:Hashable,Sendable {
    let bv:String
    let cid:Int
    let session:HistoryScope
    init?(_ media:Media,scope:HistoryScope,online:Bool) {
        guard online,media.kind == .video,media.episode == 0,!media.bv.isEmpty else { return nil }
        bv = media.bv
        cid = max(0,media.cid)
        session = scope
    }
    var fields:[String:String] {
        var query = ["bvid":bv]
        if cid > 0 { query["cid"] = String(cid) }
        return query
    }
}

struct DetailTag:Identifiable,Equatable,Sendable {
    let title:String
    let music:String
    let link:URL?
    let isBGM:Bool
    var cover:String = ""
    var id:String { isBGM ? "bgm:" + music.or(link?.absoluteString ?? title) : "tag:" + title }
    var track:Wire { Wire(["music_title":title,"music_id":music,"jump_url":link?.absoluteString ?? "","cover":cover]) }

    static func parse(_ rows:[Wire]) -> [DetailTag] {
        var seen = Set<String>()
        return rows.compactMap { row -> DetailTag? in
            let title = row["tag_name"].text.trimmed
            guard !title.isEmpty else { return nil }
            let bgm = row["tag_type"].text == "bgm"
            let address = row["jump_url"].text.trimmed
            let song = bgm ? row["music_id"].text.trimmed.or(DetailMusicPolicy.musicID(in:address)) : ""
            let tag = DetailTag(title:title,music:song,link:bgm ? address.biliLink : nil,isBGM:bgm,
                                cover:bgm ? row["cover"].text.trimmed : "")
            guard !bgm || !tag.music.isEmpty || tag.link != nil,seen.insert(tag.id).inserted else { return nil }
            return tag
        }
    }

    static func visible(_ tags:[DetailTag],loaded:DetailTagRequest?,current:DetailTagRequest?,showBGM:Bool) -> [DetailTag] {
        guard let current,loaded == current else { return [] }
        return tags.filter { !$0.isBGM || showBGM }
    }
}

// In-app routes for VideoInfoSection. Preserve unsupported part selectors on the website.
enum DescriptionDestination: Hashable {
    case video(Media,Int?), profile(Media), topic(String), users(String)
    init?(_ link:URL) {
        guard let url = link.absoluteString.biliLink,let host = url.host?.lowercased(),
              let components = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return nil }
        let parts = url.path.split(separator:"/").map(String.init)
        let query = components.queryItems ?? []
        func value(_ name:String) -> String? { query.first { $0.name == name }?.value }
        switch host {
        case "bilibili.com","www.bilibili.com","m.bilibili.com":
            guard parts.count == 2,parts[0] == "video",parts[1].uppercased().hasPrefix("BV"),
                  value("p") == nil || value("p") == "1" else { return nil }
            let id = "BV" + String(parts[1].dropFirst(2))
            guard let item = Media(Wire(["bvid":id,"title":id])) else { return nil }
            let at = value("t").flatMap { Int($0) }.flatMap { (0...604800).contains($0) ? $0 : nil }
            self = .video(item,at)
        case "space.bilibili.com":
            guard parts.count == 1,let mid = Int(parts[0]),let author = Media.author(mid,"UP 主") else { return nil }
            self = .profile(author)
        case "search.bilibili.com":
            guard let key = value("keyword")?.trimmed,!key.isEmpty else { return nil }
            if parts == ["all"] { self = .topic(key) }
            else if parts == ["upuser"] { self = .users(key) }
            else { return nil }
        default: return nil
        }
    }
}

// VideoOwnerLiveBadge. The cache holds only the public status and room
// number. Keep the page's BV/CID separate from the per-creator request key.
enum CreatorBroadcast:Equatable,Sendable {
    case off,live(Int?)
    struct Owner:Hashable,Sendable {
        let mid:Int
        let scope:HistoryScope
    }
    struct Visit:Equatable,Sendable {
        let owner:Owner
        let media:String
        init?(_ item:Media,scope:HistoryScope,online:Bool,permitted:Bool) {
            guard online,permitted,item.kind == .video,item.episode == 0,item.episodeRestriction == nil,
                  item.cid > 0,CacheJob.validBV(item.bv),item.mid > 0 else { return nil }
            owner = Owner(mid:item.mid,scope:scope)
            media = item.key
        }
    }
    struct Display:Equatable {
        let visit:Visit
        let status:CreatorBroadcast
        func room(for current:Visit?,author:String) -> Media? {
            guard current == visit,case .live(let id?) = status,id > 0 else { return nil }
            let name = String(author.prefix(80))
            let fields:[String:Any] = ["roomid":id,"mid":visit.owner.mid,"uname":name,
                                       "title":name.isEmpty ? "直播间" : name + "的直播间"]
            return Media(Wire(fields),kind:.live)
        }
    }
    // ApiClient.buildSpaceAggregateParams for a guest. No access key or device
    // registration, even when the playback session has an account.
    static func fields(mid:Int,time:Int) throws -> [String:String] {
        guard mid > 0,time > 0 else { throw CancellationError() }
        return Passport.hd(["build":"8430300","version":"8.43.0","c_locale":"zh_CN",
            "channel":"master","mobi_app":"android","platform":"android","s_locale":"zh_CN",
            "statistics":#"{"appId":1,"platform":3,"version":"8.43.0","abtest":""}"#,
            "ts":String(time),"vmid":String(mid)])
    }
    // BilibiliNavigationTargetParser: use only a numeric room from a recognized
    // first-party route. Never expose or open the response URL.
    private static func roomNumber(_ raw:String) -> Int? {
        guard !raw.isEmpty,raw.utf8.count <= 2048,
              let url = URLComponents(string:raw.hasPrefix("//") ? "https:" + raw : raw),
              let scheme = url.scheme?.lowercased(),let host = url.host?.lowercased(),
              url.user == nil,url.password == nil,url.port == nil,
              ((scheme == "https" || scheme == "http") && host == "live.bilibili.com") ||
                  (scheme == "bilibili" && host == "live"),
              let first = url.percentEncodedPath.split(separator:"/").first,
              first.utf8.allSatisfy({ (48...57).contains($0) }),let id = Int(first),id > 0 else { return nil }
        return id
    }
    static func read(_ root:Wire,mid:Int) throws -> Self {
        let data = root["data"]
        guard mid > 0,root["code"].actionCount.intValue == 0,data.valueMap != nil,
              !data["card"]["mid"].exists || data["card"]["mid"].actionCount.intValue == mid else {
            throw Failure("无法确认 UP 主直播状态")
        }
        let live = data["live"]
        guard live.exists else { return .off }
        guard live.valueMap != nil,let status = live["liveStatus"].actionCount.intValue else {
            throw Failure("直播状态不完整")
        }
        guard status == 1 else { return .off }
        if let id = live["roomid"].actionCount.intValue,id > 0 { return .live(id) }
        return .live(roomNumber(live["url"].text))
    }
}

// VideoCatalogRepository.creatorLiveRoomCache. The Service actor serializes
// acquisition and release. One disappearing page must not cancel another.
struct CreatorBroadcastCache {
    typealias Owner = CreatorBroadcast.Owner
    private struct Row {
        let owner:Owner
        let value:CreatorBroadcast
        let since:TimeInterval
    }
    private struct Flight {
        let id = UUID()
        let job:Task<CreatorBroadcast,Error>
        var readers = Set<UUID>()
        var delivered = false
    }
    struct Lease:Sendable {
        let owner:Owner
        let flight,reader:UUID
        let job:Task<CreatorBroadcast,Error>
    }
    private var rows:[Row] = []
    private var requests:[Owner:Flight] = [:]
    mutating func cached(_ owner:Owner,now:TimeInterval) -> CreatorBroadcast? {
        rows.removeAll { !now.isFinite || now < $0.since || now-$0.since >= 30 }
        guard let index = rows.firstIndex(where:{ $0.owner == owner }) else { return nil }
        let hit = rows.remove(at:index)
        rows.append(hit)
        return hit.value
    }
    mutating func acquire(_ owner:Owner,make:() -> Task<CreatorBroadcast,Error>) -> Lease {
        var flight = requests[owner] ?? Flight(job:make())
        let reader = UUID()
        flight.readers.insert(reader)
        requests[owner] = flight
        return Lease(owner:owner,flight:flight.id,reader:reader,job:flight.job)
    }
    mutating func commit(_ status:CreatorBroadcast,lease:Lease,now:TimeInterval) throws {
        guard now.isFinite,var current = requests[lease.owner],current.id == lease.flight,
              current.readers.contains(lease.reader),!current.job.isCancelled else { throw CancellationError() }
        guard !current.delivered else { return }
        current.delivered = true
        requests[lease.owner] = current
        rows.removeAll { $0.owner == lease.owner }
        rows.append(Row(owner:lease.owner,value:status,since:now))
        if rows.count > 32 { rows.removeFirst(rows.count-32) }
    }
    mutating func release(_ lease:Lease) {
        guard var current = requests[lease.owner],current.id == lease.flight,
              current.readers.remove(lease.reader) != nil else { return }
        if current.readers.isEmpty {
            requests[lease.owner] = nil
            current.job.cancel()
        } else { requests[lease.owner] = current }
    }
    mutating func clear() {
        for flight in requests.values { flight.job.cancel() }
        requests.removeAll()
        rows.removeAll()
    }
}

// VideoCatalogRepository.getCreatorCardStats + OwnerDecoratedAvatar.
// A verified role takes the avatar corner. The owner's separate live-room
// button stays next to the name, so it never replaces or covers this mark.
struct CreatorAppearance:Equatable,Sendable {
    enum Mark:String,Sendable {
        case personal = "个人认证",organization = "机构认证",vip = "大会员"
    }
    let owner:Int
    let mark:Mark?
    let annual:Bool
    let pendant:URL?
    var description:String {
        var words:[String] = []
        if let mark,mark != .vip || !annual { words.append(mark.rawValue) }
        if annual { words.append("年度大会员") }
        return words.joined(separator:"，")
    }
    // Card imagery is public. Keep protocol-relative Bilibili CDN paths
    // working while rejecting credentials, custom ports and look-alike hosts.
    static func image(_ path:String) -> URL? {
        guard path.utf8.count <= 2048,let url = path.trimmed.secureURL,
              let host = url.host?.lowercased(),url.port == nil || url.port == 443,
              url.fragment == nil,url.path.count > 1,
              ["hdslb.com","biliimg.com","bilibili.com"].contains(where:{ host == $0 || host.hasSuffix("."+$0) })
        else { return nil }
        return url
    }
    static func card(_ data:Wire,owner:Int) -> Self? {
        Self(data["card"],owner:owner,card:true)
    }
    static func staff(_ row:Wire,owner:Int) -> Self? {
        Self(row,owner:owner,card:false)
    }
    static func current(_ card:Self?,fallback:Self?,owner:Int) -> Self? {
        if let card,card.owner == owner { return card }
        return fallback?.owner == owner ? fallback : nil
    }
    private init?(_ row:Wire,owner:Int,card:Bool) {
        guard owner > 0,row["mid"].actionCount.intValue == owner else { return nil }
        self.owner = owner
        let active = (row["vip"]["status"].actionCount.intValue ?? 0) > 0
        annual = active && row["vip"]["type"].actionCount.intValue == 2
        let type = row[card ? "Official" : "official"]["type"].actionCount
        // Wire.int defaults to zero. Here zero is an actual personal
        // verification, so never coerce an absent or malformed role to zero.
        if type.intValue == 0 { mark = .personal }
        else if type.intValue == 1 { mark = .organization }
        else if active,type.kind == .missing || type.kind == .negative { mark = .vip }
        else { mark = nil }
        pendant = card ? Self.image(row["pendant"]["image"].text) : nil
    }
}

enum VideoInfoPolicy {
    static func initialExpanded(hasDescription: Bool, hasTags: Bool, defaultExpanded: Bool) -> Bool { defaultExpanded && (hasDescription || hasTags) }
    static func ownerStats(followers: Int?, videos: Int?, format: (Int) -> String = { String($0) }) -> [String] {
        var rows: [String] = []
        if let followers, followers >= 0 { rows.append(format(followers) + "粉丝") }
        if let videos, videos >= 0 { rows.append(format(videos) + "视频") }
        return rows
    }
    static func cardLabels(_ data:Wire,owner:Int) -> [String] {
        guard owner > 0,!data["card"]["mid"].exists || data["card"]["mid"].int == owner else { return [] }
        return ownerStats(followers:data["follower"].actionCount.intValue,
                          videos:data["archive_count"].actionCount.intValue,format:Format.count)
    }
    // VideoInfoSection gives URLs precedence over inline IDs, topics and @mentions.
    // Keep unsupported schemes as plain text and never turn their path into a BV link.
    private static let matchers:[NSRegularExpression] = [
        #"(?i)(?:https?|ftp|file)://[-a-zA-Z0-9+&@#/%?=~_|!:,.;]*[-a-zA-Z0-9+&@#/%=~_|]"#,
        #"(?i)(?<![A-Za-z0-9])BV[a-zA-Z0-9]{10}(?![A-Za-z0-9])"#,
        #"#[^#\s，。,.!?！？；;:：、]+#?"#,
        #"@[^\s@,，。:：;；!！?？/\\]{1,32}"#
    ].compactMap { try? NSRegularExpression(pattern:$0) }

    static func linkedDescription(_ text:String) -> AttributedString {
        let range = NSRange(text.startIndex...,in:text)
        var matches:[(NSRange,URL?)] = []
        var claimed = IndexSet()
        for (kind,regex) in matchers.enumerated() {
            for match in regex.matches(in:text,range:range) {
                let span = match.range.location..<NSMaxRange(match.range)
                guard !claimed.intersects(integersIn:span),let part = Range(match.range,in:text) else { continue }
                let word = String(text[part])
                let url:URL?
                switch kind {
                case 0: url = word.secureURL
                case 1: url = URL(string:"https://www.bilibili.com/video/BV" + String(word.dropFirst(2)))
                default:
                    let key = kind == 2 ? word.trimmingCharacters(in:CharacterSet(charactersIn:"#")) : String(word.dropFirst())
                    guard !key.isEmpty else { continue }
                    var link = URLComponents()
                    link.scheme = "https"; link.host = "search.bilibili.com"
                    link.path = kind == 2 ? "/all" : "/upuser"
                    link.queryItems = [URLQueryItem(name:"keyword",value:key)]
                    url = link.url
                }
                claimed.insert(integersIn:span)
                matches.append((match.range,url))
            }
        }
        var result = AttributedString()
        var from = text.startIndex
        for (span,url) in matches.sorted(by:{ $0.0.location < $1.0.location }) {
            guard let range = Range(span,in:text) else { continue }
            result.append(AttributedString(String(text[from..<range.lowerBound])))
            var label = AttributedString(String(text[range]))
            label.link = url
            result.append(label)
            from = range.upperBound
        }
        result.append(AttributedString(String(text[from...])))
        return result
    }
    static func richDescription(_ segments:[Wire],fallback:String) -> AttributedString {
        var result = AttributedString()
        for segment in segments {
            let raw = segment["raw_text"].text
            let id = segment["biz_id"].int
            if segment["type"].int == 2,id > 0,!raw.trimmed.isEmpty {
                var user = AttributedString("@" + raw)
                user.link = URL(string:"https://space.bilibili.com/\(id)")
                result.append(user)
            } else { result.append(linkedDescription(raw)) }
        }
        return String(result.characters).trimmed.isEmpty ? linkedDescription(fallback) : result
    }
    static func descriptionTargets(_ text:String) -> [String] {
        linkedDescription(text).runs.compactMap { $0.link?.absoluteString }
    }
    static func feedbackPlacement(fullscreen: Bool, landscape: Bool, bottomInset: Double) -> VideoFeedbackPlacement {
        fullscreen && landscape ? VideoFeedbackPlacement(anchor:.bottomTrailing,bottomInset:bottomInset,sideInset:bottomInset) : VideoFeedbackPlacement(anchor:.bottomCenter,bottomInset:bottomInset,sideInset:0)
    }
    static func likeBurst(bottomInset: Double) -> VideoFeedbackPlacement { VideoFeedbackPlacement(anchor:.bottomTrailing,bottomInset:bottomInset + 64,sideInset:16) }
}
final class CommentScrollMemory {
    final class Session {
        var index = 0
        var offset = 0.0
        let aid:Int
        let sort:Int
        let layout = CommentLayoutPolicy()
        init(aid:Int,sort:Int) { self.aid = aid; self.sort = sort }
    }
    private var current: Session?
    func open(aid:Int, sort:Int) -> Session {
        if let current,current.aid == aid,current.sort == sort { return current }
        let next = Session(aid:aid,sort:sort)
        current = next
        return next
    }
    func save(_ session:Session,index:Int,offset:Double) {
        guard current === session else { return }
        session.index = max(0,index)
        session.offset = offset.isFinite ? max(0,offset) : 0
    }
    func clear() { current = nil }
}
enum CommentReplyPolicy {
    static func targets(replyID: Int?, replyRoot: Int?) -> (root: Int, parent: Int) {
        guard let replyID, replyID > 0 else { return (0, 0) }
        let root = replyRoot ?? 0
        return root > 0 ? (root, replyID) : (replyID, replyID)
    }
    static func message(_ text: String, replyName: String?, replyRoot: Int?) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (replyName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let root = replyRoot, root > 0, !name.isEmpty { return " 回复 @\(name) : \(body)" }
        return body
    }
    static func shouldRecover(code: Int, offsetPresent: Bool, oid: Int, type: Int, root: Int, target: Int) -> Bool {
        code == 12006 && !offsetPresent && oid > 0 && type > 0 && root > 0 && target > 0 && target != root
    }
}
enum RelatedVideoPolicy {
    static func filter(_ items: [Media], predicate: (Media) -> Bool) -> [Media] { items.filter(predicate) }
    static func dedupe(_ items:[Media]) -> [Media] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.key).inserted }
    }
    static func visible(_ rows:[Media],current:String,hiddenVideos:String,hiddenAuthors:String,
                        keywords:String,project:(Media) -> Media?) -> [Media] {
        let candidates = rows.filter { $0.kind == .video && !$0.bv.isEmpty && $0.bv != current }
        let filtered = HomeNotInterested.filter(candidates,bvids:HomeNotInterested.values(hiddenVideos),
            mids:HomeNotInterested.mids(hiddenAuthors),keywords:HomeNotInterested.values(keywords))
        return dedupe(filtered.compactMap(project))
    }
}

struct RelatedReturn:Sendable {
    let parent:Media
    let session:HistoryScope
    let position:Int
    let play:Bool
    let anchor:RelatedRowAnchor
    func accepts(_ current:HistoryScope) -> Bool { current == session }
    static func seek(_ position:Int,from:Media,to:Media) -> Int {
        from.key == to.key ? max(0,position) : 0
    }
}

// The link may disappear before the navigation has committed. Never pause in
// the button handler. Only the still current departure can produce a snapshot.
final class RelatedDeparture {
    private let gate = RelatedNavigationGate()
    private var pending:(() -> Void)?
    private var accepted:RelatedRowAnchor?
    private var sourceKey = ""
    private var account:HistoryScope?
    private var childKey = ""
    var scrollY = 0.0
    func select(_ item:Media,row:Int,parent:Media,session:HistoryScope) {
        sourceKey = parent.key
        account = session
        childKey = item.key
        let anchor = RelatedRowAnchor(bvid:item.bv,cid:item.cid,row:row,listIndex:row,offset:scrollY)
        pending = gate.prepare { [weak self] in self?.accepted = anchor }
    }
    func commit(_ item:Media,parent:Media,session:HistoryScope,seconds:Double,playing:Bool) -> RelatedReturn? {
        defer { cancel() }
        guard parent.key == sourceKey,item.key == childKey,account == session else { return nil }
        pending?()
        guard let anchor = accepted else { return nil }
        let at = seconds.isFinite ? Int(min(2_147_483_647,max(0,seconds))) : 0
        return RelatedReturn(parent:parent,session:session,position:at,play:playing,anchor:anchor)
    }
    func cancel() {
        gate.invalidate(); pending = nil; accepted = nil
        sourceKey = ""; childKey = ""; account = nil
    }
}
final class RelatedNavigationGate {
    private var token = UUID()
    func prepare(_ commit: @escaping () -> Void) -> () -> Void {
        let id = UUID(); token = id; var fired = false
        return { [weak self] in guard !fired, self?.token == id else { return }; fired = true; commit() }
    }
    func invalidate() { token = UUID() }
}
struct RelatedRowAnchor: Equatable, Sendable {
    let bvid: String; let cid: Int; let row: Int; let listIndex: Int; let offset: Double
    func indexAfterReorder(_ items:[Media],firstRowIndex:Int? = nil) -> Int? {
        guard row >= 0,listIndex >= 0,!bvid.isEmpty else { return nil }
        // RelatedVideoItem has a single column. Account for rows before the recommendations.
        let matching = items.indices.filter { items[$0].bv == bvid && items[$0].cid == cid }
        guard let closest = matching.min(by:{ abs($0 - row) < abs($1 - row) }) else { return nil }
        let first = firstRowIndex ?? (listIndex - row)
        guard first >= 0,first <= Int.max - closest else { return nil }
        return first + closest
    }
    var key:String { "\(bvid)#\(cid)" }
}

// F02/F03 pure download safety helpers.
struct ResumableDownloadPlan: Equatable, Sendable {
    let append: Bool; let rangeStartBytes: Int64; let initialDownloadedBytes: Int64; let totalBytes: Int64; let alreadyComplete: Bool
    static func resolve(existingBytes: Int64, totalBytes: Int64, acceptsRanges: Bool) -> Self {
        let existing = max(0, existingBytes), total = max(0, totalBytes)
        if total > 0, existing == total { return Self(append:false,rangeStartBytes:total,initialDownloadedBytes:total,totalBytes:total,alreadyComplete:true) }
        if acceptsRanges, existing > 0, total == 0 || existing < total { return Self(append:true,rangeStartBytes:existing,initialDownloadedBytes:existing,totalBytes:total,alreadyComplete:false) }
        return Self(append:false,rangeStartBytes:0,initialDownloadedBytes:0,totalBytes:total,alreadyComplete:false)
    }
}
enum DownloadAssetPolicy {
    static let parallelThreshold: Int64 = 8 * 1024 * 1024
    static func shouldUseParallelChunks(supportsRanges: Bool, totalBytes: Int64, maxChunks: Int = 4) -> Bool { supportsRanges && totalBytes >= parallelThreshold && maxChunks > 1 }
    static func chunkRanges(totalBytes: Int64, chunks: Int) -> [ClosedRange<Int64>] {
        guard totalBytes > 0, chunks > 0 else { return [] }
        let count = min(Int64(chunks), totalBytes)
        var result: [ClosedRange<Int64>] = []; var start: Int64 = 0
        for index in 0..<count { let remaining = totalBytes - start; let left = Int64(count - Int64(index)); let size = (remaining + left - 1) / left; result.append(start...(start + size - 1)); start += size }
        return result
    }
    static func shouldReuseCompleted(totalBytes: Int64, outputBytes: Int64) -> Bool { totalBytes > 0 && outputBytes == totalBytes }
    static func shouldDiscardCompleted(totalBytes: Int64, outputBytes: Int64) -> Bool { totalBytes > 0 && outputBytes > totalBytes }
    static func completedChunkBytes(received: Int64, expected: Int64) -> Int64 { (1...max(1, expected)).contains(received) ? received : 0 }
}

// G02/G03/G05 continuation policies.
enum LiveAudioPolicy {
    static func bindsVideoSurface(audioOnly: Bool) -> Bool { !audioOnly }
    static func rendersDanmaku(enabled: Bool, audioOnly: Bool) -> Bool { enabled && !audioOnly }
}
enum LiveForegroundPolicy {
    static func shouldRebindSurface(audioOnly: Bool, hasView: Bool, hasPlayer: Bool) -> Bool { !audioOnly && hasView && hasPlayer }
    static func shouldKick(requested: Bool, playing: Bool, readyOrBuffering: Bool, resumeIntent: Bool = true, suppressed: Bool = false) -> Bool { !suppressed && resumeIntent && requested && !playing && readyOrBuffering }
    static func shouldResume(wasActive: Bool, userPaused: Bool, sameRoom: Bool, ended: Bool) -> Bool { wasActive && !userPaused && sameRoom && !ended }
}
enum LiveDanmakuHealthAction: Equatable, Sendable { case keepAlive, reconnect }
struct LiveDanmakuHealth: Equatable, Sendable {
    var connectedAtMs: Int64 = -1; var lastServerFrameAtMs: Int64 = 0; var lastHeartbeatReplyAtMs: Int64 = 0
    var lastBusinessMessageAtMs: Int64 = 0; var disconnectedByUser = false
    static func connected(atMs: Int64) -> Self { var h = Self(); h.connectedAtMs = atMs; return h }
    func heartbeatReply(atMs: Int64) -> Self { guard !disconnectedByUser else { return self }; var n = self; n.lastServerFrameAtMs = atMs; n.lastHeartbeatReplyAtMs = atMs; return n }
    func businessMessage(atMs: Int64) -> Self { guard !disconnectedByUser else { return self }; var n = self; n.lastServerFrameAtMs = atMs; n.lastBusinessMessageAtMs = atMs; return n }
    func serverFrame(atMs: Int64) -> Self { guard !disconnectedByUser else { return self }; var n = self; n.lastServerFrameAtMs = atMs; return n }
    func disconnected() -> Self { var n = self; n.disconnectedByUser = true; return n }
    func action(atMs: Int64, timeoutMs: Int64 = 75_000) -> LiveDanmakuHealthAction {
        if disconnectedByUser || connectedAtMs < 0 { return .keepAlive }
        let observed = lastServerFrameAtMs > 0 ? lastServerFrameAtMs : connectedAtMs
        return atMs - observed > timeoutMs ? .reconnect : .keepAlive
    }
}
enum PortraitFeedPolicy {
    static let maxCachedMetadata = 160
    static func itemKey(bv: String, cid: Int, index: Int, previous: [String]) -> String {
        let base = cid > 0 ? "\(bv)#\(cid)" : bv
        guard !base.isEmpty else { return "page:\(index)" }
        return previous.contains(base) ? "\(base)#\(index)" : base
    }
    static func canPage(zoomScale: Double, commentOverlay: Bool = false, upPreview: Bool = false, sheetProgress: Double = 0) -> Bool { !PlayerZoom.zoomed(zoomScale) && !commentOverlay && !upPreview && sheetProgress <= 0.001 }
    static func shouldRestoreTemporaryRate(isCurrentPage: Bool, isLongPressing: Bool, locked: Bool) -> Bool { (isLongPressing || locked) && !isCurrentPage }
    static func trimMetadata(order: [String], maxSize: Int = maxCachedMetadata, keep: Set<String>) -> [String] {
        var keys = order
        while keys.count > maxSize, let index = keys.firstIndex(where: { !keep.contains($0) }) { keys.remove(at: index) }
        return keys
    }
}

// H01/H03/H05 continuation policies.
enum HomeFeedRequestPolicy {
    static func requestColumns(_ columns: Int) -> Int { min(4, max(1, columns)) }
    static func windowSizeType(columns: Int) -> Int { columns <= 2 ? 1 : columns == 3 ? 2 : 3 }
    enum Flush: Int { case initial = 5, refresh = 6, append = 8 }
    static func pull(flush: Flush) -> String { flush == .append ? "false" : "true" }
}
struct HomeFeedSourceCursors: Equatable, Sendable {
    private var values: [String: Int] = [:]
    func index(for source: String) -> Int { max(0, values[source] ?? 0) }
    mutating func advance(succeeded: [String], next: [String: Int]) { for source in succeeded { let candidate = next[source] ?? 0; values[source] = candidate > 0 ? candidate : index(for: source) + 1 } }
    var storage: [String: Int] { values }
    init(storage: [String: Int] = [:]) { for (k,v) in storage { values[k] = max(0, v) } }
}
enum DynamicReturnPolicy {
    static let defaultMinutes = 5; static let minuteOptions = [0,3,5,10,30]; static let defaultRedDotVisible = true
    static func normalizeMinutes(_ value: Int) -> Int { minuteOptions.contains(value) ? value : defaultMinutes }
    static func label(minutes: Int) -> String { let n = normalizeMinutes(minutes); return n == 0 ? "关闭" : "\(n) 分钟" }
    static func thresholdMs(minutes: Int) -> Int? { let n = normalizeMinutes(minutes); return n <= 0 ? nil : n * 60_000 }
    static func displayedUpdates(_ updates: Set<Int>, redDotVisible: Bool) -> Set<Int> { redDotVisible ? updates : [] }
    static func shouldCheckOnReturn(loaded: Bool, loggedIn: Bool, selectedUserID: Int?, refreshing: Bool, loading: Bool, leftAtMs: Int?, nowMs: Int, thresholdMs: Int?) -> Bool {
        guard loaded, loggedIn, selectedUserID == nil, !refreshing, !loading, let leftAtMs, let thresholdMs else { return false }
        return nowMs - leftAtMs >= thresholdMs
    }
    static func shouldAutoRefresh(updateCount: Int, active: Bool, selectedUserID: Int?, refreshing: Bool, loading: Bool, sameAccount: Bool) -> Bool {
        sameAccount && active && selectedUserID == nil && !refreshing && !loading && updateCount > 0
    }
}
struct HomeCoverReturnEntry: Equatable, Sendable {
    let bvid: String; let url: String; let cacheKey: String; let width: Int; let height: Int
    var estimatedDecodeBytes: Int? { guard width > 0, height > 0, width < Int.max / 4, height < Int.max / 4 else { return nil }; let (pixels, o1) = width.multipliedReportingOverflow(by: height); guard !o1 else { return nil }; let (bytes, o2) = pixels.multipliedReportingOverflow(by: 4); return o2 ? nil : bytes }
}
enum HomeCoverReturnPolicy {
    static let maxDecodeBytes = 16 * 1024 * 1024; static let maxCount = 24; static let maxRegistered = 64; static let parallelism = 2
    static func candidates(visible: [HomeCoverReturnEntry], sourceBvid: String?, maxCount: Int = maxCount, maxDecodeBytes: Int = maxDecodeBytes, clicked: HomeCoverReturnEntry? = nil) -> [HomeCoverReturnEntry] {
        guard maxCount > 0, maxDecodeBytes > 0 else { return [] }
        let source = (sourceBvid ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var keys = Set<String>(); var used = 0; var result: [HomeCoverReturnEntry] = []
        func add(_ e: HomeCoverReturnEntry) { guard result.count < maxCount, !e.url.isEmpty, !e.cacheKey.isEmpty, !keys.contains(e.cacheKey), let bytes = e.estimatedDecodeBytes, bytes <= maxDecodeBytes - used else { return }; keys.insert(e.cacheKey); used += bytes; result.append(e) }
        if let clicked, !source.isEmpty, clicked.bvid == source { add(clicked) }
        if result.isEmpty, let first = visible.first(where: { !source.isEmpty && $0.bvid == source }) { add(first) }
        for entry in visible { add(entry) }
        return result
    }
}
enum DockDragPolicy {
    enum StartDecision: Equatable { case wait, start, cancel }
    static func normalizedVelocity(_ velocity: Double, range: ClosedRange<Double>) -> Double { velocity / max(1, range.upperBound - range.lowerBound) }
    static func dragStartDecision(dx: Double, dy: Double, touchSlop: Double, verticalAxisOnly: Bool, cancelOnCrossAxis: Bool = true) -> StartDecision {
        let slop = max(0, touchSlop); let primary = verticalAxisOnly ? abs(dy) : abs(dx); let cross = verticalAxisOnly ? abs(dx) : abs(dy)
        if max(primary, cross) <= slop { return .wait }
        if cancelOnCrossAxis && cross > primary { return .cancel }
        return .start
    }
    static func accumulateScroll(previous: Double, delta: Double) -> Double { previous * delta < 0 ? delta : previous + delta }
    static func compactIntent(accumulatedPx: Double, thresholdPx: Double) -> Bool? { accumulatedPx >= thresholdPx ? true : (accumulatedPx <= -thresholdPx ? false : nil) }
    static func shouldUseScrollCompact(enabled: Bool, hasAudio: Bool, retainingAudio: Bool, searchMergeEnabled: Bool = false) -> Bool { enabled && !hasAudio && !retainingAudio && !searchMergeEnabled }
    static func compactExtent(expanded: Double, button: Double, progress: Double) -> Double { max(1, (expanded + (button - expanded) * min(1.03, max(-0.03, progress))).rounded()) }
    static func shouldClip(progress: Double) -> Bool { progress > 0 }
}

// C05/E05 playlist transport and snapshot policy.
enum PlaylistMode: String, Codable, Sendable { case sequential = "SEQUENTIAL", shuffle = "SHUFFLE", repeatOne = "REPEAT_ONE", repeatAll = "REPEAT_ALL" }
struct PlaylistTransport: Codable, Equatable, Sendable { let playlistMode: PlaylistMode; let shuffleEnabled: Bool }
struct PlaylistTransportSelection: Equatable, Sendable { let revision: Int; let transport: PlaylistTransport }
struct PlaylistTransportPreferences: Sendable {
    private var nextRevision = 0; private var savedRevision = 0
    private(set) var saved = PlaylistTransport(playlistMode: .sequential, shuffleEnabled: false)
    mutating func request(_ transport: PlaylistTransport) -> PlaylistTransportSelection { nextRevision += 1; return PlaylistTransportSelection(revision: nextRevision, transport: transport) }
    @discardableResult mutating func commit(_ selection: PlaylistTransportSelection, remember: Bool) -> Bool { guard remember, selection.revision > savedRevision else { return false }; savedRevision = selection.revision; saved = selection.transport; return true }
    mutating func restore(_ transport: PlaylistTransport) { nextRevision += 1; savedRevision = nextRevision; saved = transport }
}
enum ExternalPlaylistSource: String, Codable, Sendable { case none, watchLater, space, favorite, unknown }
struct PlaylistSnapshot: Codable, Equatable, Sendable {
    var items: [Media]; var currentIndex: Int; var savedTransport: PlaylistTransport; var isExternal: Bool
    var source: ExternalPlaylistSource; var nextOverrideIndex: Int?; var userEdited: Bool
    // Older snapshots have no traversal cursor. Seed the first round at currentIndex.
    var traversal:VideoTraversal? = nil
}
enum PlaylistPolicy {
    static func resolveRestoredTransport(storedMode: PlaylistMode, storedShuffle: Bool) -> PlaylistTransport {
        storedMode == .shuffle ? PlaylistTransport(playlistMode: .repeatAll, shuffleEnabled: true) : PlaylistTransport(playlistMode: storedMode, shuffleEnabled: storedShuffle)
    }
    static func resolveStartIndex(count: Int, requested: Int) -> Int { count <= 0 ? -1 : min(count - 1, max(0, requested)) }
    static func validNextOverride(_ index: Int?, current: Int, count: Int) -> Int? { guard let index, count > 0, index >= 0, index < count, index != current else { return nil }; return index }
    static func shouldApplyCollection(audio: Bool, keepExternal: Bool) -> Bool { audio && !keepExternal }
    static func shouldYieldSpace(audio: Bool, source: ExternalPlaylistSource, pageCount: Int, playableSeasonCount: Int) -> Bool { audio && source == .space && (pageCount > 1 || playableSeasonCount > 1) }
}
