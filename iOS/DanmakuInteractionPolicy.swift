// GPL-3.0 · DanmakuManager.captureTap, DanmakuClickPolicy, DanmakuClickCapture and DanmakuContextMenu.
import Foundation

// DanmakuPlaybackSyncPolicy.shouldSuppressFollowupDanmakuHardResync.
// Compare the player's unshifted position, never the requested clock or a
// cursor adjusted for the viewer's danmaku delay.
struct DanmakuExplicitJump:Sendable {
    let revision:UInt
    private let seconds:Double
    private let began:TimeInterval
    private let playing:Bool

    init(revision:UInt,seconds:Double,now:TimeInterval,playing:Bool) {
        self.revision = revision
        self.seconds = seconds
        self.began = now
        self.playing = playing
    }

    // AVKit has no discontinuity reason. Only the first matching follow-up
    // can acknowledge a user seek. A second nearby native seek must wake
    // the overlay normally, even within the tolerance window.
    struct Listener:Equatable {
        private(set) var retired:UInt?
        mutating func invalidate(_ revision:UInt) { retired = revision }
        mutating func suppress(_ marker:DanmakuExplicitJump?,revision:UInt,seconds:Double,
                               now:TimeInterval,playing:Bool) -> Bool {
            guard let marker,marker.revision == revision,retired != revision else { return false }
            retired = revision
            guard playing,marker.playing,marker.began.isFinite,marker.began >= 0,
                  now.isFinite,now >= marker.began,now-marker.began <= 1.5,
                  marker.seconds.isFinite,marker.seconds >= 0,seconds.isFinite,seconds >= 0 else { return false }
            return abs(seconds-marker.seconds) <= 0.5
        }
    }
}

// Keep hit testing in canvas coordinates. A tap recognizer may spend several
// frames waiting for a second tap, so only touch-down reads the moving rows.
final class BulletHitMap:@unchecked Sendable {
    struct Hit:Sendable {
        let rect:CGRect
        let row:Bullet
        // The tappable fragment may be clipped at the scrolling boundary.
        // Freeze at the authored text center, never at the clipped midpoint.
        var textCenter:CGPoint? = nil
        var lane:Int? = nil
        var frozenAt:Double? = nil
        var center:CGPoint { textCenter ?? CGPoint(x:rect.midX,y:rect.midY) }
    }
    // BasDanmakuOverlay consumes a tap only when both ends hit the
    // same visible button. Keep an independent, unshifted media clock.
    struct Button:Sendable {
        let scene:UUID
        let node:Int
        let rect:CGRect
        let start,end:Double
        let milliseconds:Int?
        var label:CGRect? = nil
        var link:BasNavigation? = nil
        func contains(_ point:CGPoint,at time:Double) -> Bool {
            time >= start && time < end && rect.contains(point)
        }
        // A BAS element may move between DOWN and UP. Its destination
        // belongs to the scene and node, independent of the moving frame.
        func sameAction(as other:Self) -> Bool {
            scene == other.scene && node == other.node && start == other.start &&
                milliseconds == other.milliseconds && link == other.link
        }
        // A visible background alone must not activate a destination
        // whose label is covered by a caption. Use the clipped ink box.
        func exposed(in size:CGSize,under captions:CaptionPlacementPolicy.Hit?) -> Bool {
            guard let label else { return true }
            let visible = label.intersection(rect).intersection(CGRect(origin:.zero,size:size))
            guard !visible.isEmpty,visible.midX.isFinite,visible.midY.isFinite else { return false }
            return captions?.covers(CGPoint(x:visible.midX,y:visible.midY)) != true
        }
    }
    final class Press:Sendable {
        let origin:CGPoint
        fileprivate let target:Button
        fileprivate let owner:UUID
        fileprivate let revision:UUID
        fileprivate let size:CGSize
        fileprivate init(origin:CGPoint,target:Button,owner:UUID,revision:UUID,size:CGSize) {
            self.origin = origin
            self.target = target
            self.owner = owner
            self.revision = revision
            self.size = size
        }
        func accepts(_ point:CGPoint,captions:CaptionPlacementPolicy.Hit? = nil) -> Bool {
            DanmakuInteractionPolicy.acceptsAction(origin:origin,point:point,size:size,captions:captions) &&
                target.exposed(in:size,under:captions)
        }
    }
    private struct ButtonFrame {
        let rows:[Button]
        let media:Double
        let issued:UInt64
        let revision:UUID
        let size:CGSize
    }
    final class HotPress:Sendable {
        let item:HotDanmakuPolicy.Hit
        let origin:CGPoint
        fileprivate let owner,revision:UUID
        fileprivate let size:CGSize
        fileprivate init(item:HotDanmakuPolicy.Hit,origin:CGPoint,owner:UUID,revision:UUID,size:CGSize) {
            self.item = item
            self.origin = origin
            self.owner = owner
            self.revision = revision
            self.size = size
        }
        func accepts(_ point:CGPoint,captions:CaptionPlacementPolicy.Hit? = nil) -> Bool {
            DanmakuInteractionPolicy.acceptsAction(origin:origin,point:point,size:size,captions:captions)
        }
    }
    private struct HotFrame {
        let hits:[HotDanmakuPolicy.Hit]
        let media:Double
        let size:CGSize
        let revision:UUID
        let issued:UInt64
    }
    private var hotFrame:HotFrame?
    // Gesture recognizers own the press until cancellation/confirmation.
    // A transient replacement must retire it even if the original control
    // comes back while UIKit is waiting for a possible second tap.
    private weak var hotContact:HotPress?
    private weak var buttonContact:Press?
    private var buttonReleased = false
    func publishHot(_ items:[HotDanmakuPolicy.Hit],at media:Double,revision:UUID,
                    size:CGSize,owner:UUID,issued:UInt64) {
        lock.withLock {
            guard owner == self.owner,issued >= (hotFrame?.issued ?? 0) else { return }
            hotFrame = HotFrame(hits:items.count <= 6 && media.isFinite ? items : [],media:media,
                                size:size,revision:revision,issued:issued)
            if let press = hotContact,press.revision != revision || press.size != size ||
                hotLocked(press.origin,at:media,revision:revision,size:size) != press.item {
                hotContact = nil
            }
            if let press = buttonContact,issued >= (buttons?.issued ?? 0),
               hotLocked(press.origin,at:media,revision:revision,size:size) != nil {
                buttonContact = nil
            }
            if let target = selection,self.revision == revision,self.size == size,issued >= lastIssued,
               hotFrame?.hits.contains(where:{ $0.rect.contains(target.origin) || $0.rect.contains(target.ink) }) == true {
                selection = nil
            }
        }
    }
    private func hotLocked(_ point:CGPoint,at media:Double,revision:UUID,size:CGSize) -> HotDanmakuPolicy.Hit? {
        guard selection?.confirmed != true,let frame = hotFrame,frame.revision == revision,
              frame.size == size,CGRect(origin:.zero,size:size).contains(point),
              abs(frame.media-media) < 0.4,
              buttonSurfaceLocked(point,at:media,revision:revision,size:size) == nil else { return nil }
        return frame.hits.first { $0.rect.contains(point) }
    }
    func captureHot(_ point:CGPoint,at media:Double,revision:UUID,size:CGSize) -> HotPress? {
        lock.withLock {
            guard let owner,let item = hotLocked(point,at:media,revision:revision,size:size) else { return nil }
            // The drag recognizer also probes this exact DOWN to reserve it.
            if let press = hotContact,press.origin == point,press.item == item,
               press.revision == revision,press.size == size { return press }
            let press = HotPress(item:item,origin:point,owner:owner,revision:revision,size:size)
            hotContact = press
            return press
        }
    }
    func confirmHot(_ press:HotPress,_ point:CGPoint,at media:Double,revision:UUID,size:CGSize) -> Bool {
        lock.withLock {
            guard hotContact === press,owner == press.owner,press.revision == revision,press.size == size,
                  press.accepts(point),
                  let item = hotLocked(point,at:media,revision:revision,size:size) else { return false }
            return item == press.item
        }
    }
    private var buttons:ButtonFrame?
    func publishButtons(_ rows:[Button],media:Double,issued:UInt64,revision:UUID,size:CGSize,owner:UUID) {
        lock.withLock {
            guard self.owner == owner,issued >= (buttons?.issued ?? 0) else { return }
            // Match the canvas visit budget, including the cost of the fill.
            let safe:[Button] = rows.count <= 24 && media.isFinite ? rows : []
            buttons = ButtonFrame(rows:safe,media:media,issued:issued,revision:revision,size:size)
            if let press = hotContact,issued >= (hotFrame?.issued ?? 0),
               safe.contains(where:{ $0.contains(press.origin,at:media) }) { hotContact = nil }
            if let press = buttonContact {
                let top = safe.last { $0.contains(press.origin,at:media) }
                let gone = !buttonReleased && !safe.contains { $0.sameAction(as:press.target) }
                if gone || press.size != size || press.revision != revision ||
                    top?.sameAction(as:press.target) == false ||
                    (top == nil && hotLocked(press.origin,at:media,revision:revision,size:size) != nil) {
                    buttonContact = nil
                }
            }
            if let target = selection,self.revision == revision,self.size == size,issued >= lastIssued,
               safe.contains(where:{ $0.contains(target.origin,at:media) || $0.contains(target.ink,at:media) }) {
                selection = nil
            }
        }
    }
    private func buttonSurfaceLocked(_ point:CGPoint,at media:Double,revision:UUID,size:CGSize) -> Button? {
        guard selection?.confirmed != true,let frame = buttons,frame.revision == revision,frame.size == size,
              abs(frame.media-media) < 0.4,CGRect(origin:.zero,size:size).contains(point) else { return nil }
        return frame.rows.last(where:{ $0.contains(point,at:media) })
    }
    private func buttonLocked(_ point:CGPoint,at media:Double,revision:UUID,size:CGSize,
                              captions:CaptionPlacementPolicy.Hit?) -> Button? {
        // A non-navigating button can cover a seek button. Find the top
        // painted surface first, then check whether the label is visible.
        guard captions?.covers(point) != true,
              let hit = buttonSurfaceLocked(point,at:media,revision:revision,size:size),
              hit.exposed(in:size,under:captions),
              (hit.milliseconds != nil) != (hit.link != nil) else { return nil }
        return hit
    }
    func captureButton(_ point:CGPoint,at media:Double,revision:UUID,size:CGSize,
                       captions:CaptionPlacementPolicy.Hit? = nil) -> Press? {
        lock.withLock {
            guard let owner,let hit = buttonLocked(point,at:media,revision:revision,size:size,captions:captions) else { return nil }
            if let press = buttonContact,!buttonReleased,press.origin == point,press.target.sameAction(as:hit),
               press.revision == revision,press.size == size { return press }
            let press = Press(origin:point,target:hit,owner:owner,revision:revision,size:size)
            buttonContact = press
            buttonReleased = false
            return press
        }
    }
    enum Action:Equatable,Sendable {
        case seek(Double)
        case ask(BasNavigation)
    }
    func confirmButton(_ press:Press,point:CGPoint,at media:Double,revision:UUID,size:CGSize,duration:Double,
                       captions:CaptionPlacementPolicy.Hit? = nil) -> Action? {
        lock.withLock {
            guard buttonContact === press,press.owner == owner,press.revision == revision,press.size == size,
                  press.accepts(point,captions:captions),
                  let hit = buttonLocked(point,at:media,revision:revision,size:size,captions:captions),
                  hit.sameAction(as:press.target),duration.isFinite,duration > 0 else { return nil }
            if let link = hit.link { buttonReleased = true; return .ask(link) }
            guard let ms = hit.milliseconds,(0...86_400_000).contains(ms) else { return nil }
            let seconds = Double(ms)/1000
            guard seconds < duration else { return nil }
            buttonReleased = true
            return .seek(seconds)
        }
    }
    func currentButton(_ press:Press,revision:UUID,size:CGSize,media:Double? = nil,
                       captions:CaptionPlacementPolicy.Hit? = nil) -> Bool {
        lock.withLock {
            guard press.owner == owner,press.revision == revision,press.size == size,
                  buttons?.revision == revision,buttons?.size == size,selection?.confirmed != true,
                  press.accepts(press.origin,captions:captions) else { return false }
            // A released action can outlive the final animation frame while
            // UIKit waits for a second tap. Never pass it through a new target.
            guard let media else { return true }
            guard media.isFinite,buttonContact === press,buttonReleased else { return false }
            if let top = buttonSurfaceLocked(press.origin,at:media,revision:revision,size:size) {
                return top.sameAction(as:press.target) && top.exposed(in:size,under:captions)
            }
            return hotLocked(press.origin,at:media,revision:revision,size:size) == nil
        }
    }
    private struct Capture {
        let id = UUID()
        let hit:Hit
        let origin:CGPoint
        let ink:CGPoint
        var confirmed = false
        // A moving row stays frozen until release. Its original lane and
        // both ends of a near miss must still be visible in the new frame.
        func visible(lanes:Int?,mask:MaskDrawing.Placement?,captions:CaptionPlacementPolicy.Hit?) -> Bool {
            if let lane = hit.lane,let lanes,!(0..<max(0,lanes)).contains(lane) { return false }
            return captions?.covers(origin) != true && captions?.covers(ink) != true &&
                mask?.allows(origin) != false && (ink == origin || mask?.allows(ink) != false)
        }
    }
    private let lock = NSLock()
    private var hits:[Hit] = []
    private var visibility:MaskDrawing.Placement?
    private var captionCover:CaptionPlacementPolicy.Hit?
    private var laneCount:Int?
    private var revision:UUID?
    private var size:CGSize = .zero
    private var time = 0.0
    private var lastIssued:UInt64 = 0
    private var selection:Capture?

    // One canvas owns the map. A late frame or onDisappear from the prior
    // window must neither repopulate nor clear its successor's rectangles.
    private var owner:UUID?
    private var touchArea:CGRect = .zero
    private var density:CGFloat = 1
    private func resetLocked() {
        hits = []
        hotFrame = nil
        buttons = nil
        hotContact = nil
        buttonContact = nil
        buttonReleased = false
        visibility = nil
        captionCover = nil
        laneCount = nil
        revision = nil
        lastIssued = 0
        selection = nil
        owner = nil
        touchArea = .zero
    }
    func replaceWindow() -> UUID {
        lock.withLock {
            resetLocked()
            let token = UUID()
            owner = token
            return token
        }
    }
    func clear(owner:UUID? = nil) {
        lock.withLock {
            guard owner == nil || owner == self.owner else { return }
            resetLocked()
        }
    }
    func publish(_ drawn:[Hit],at time:Double,revision:UUID,size:CGSize,owner:UUID? = nil,
                 mask:MaskDrawing.Placement? = nil,issued:UInt64 = 0,area:CGRect? = nil,density:CGFloat = 1,
                 lanes:Int? = nil,captions:CaptionPlacementPolicy.Hit? = nil) {
        lock.withLock {
            // Canvas callbacks can complete in reverse order within the same
            // segment. Use draw order, not media time, so rewinds still work.
            guard self.owner == owner,issued >= lastIssued else { return }
            lastIssued = issued
            // AVKit can publish the destination frame before timeJumped.
            // Do not carry a frozen tap through a rewind, or let a missing
            // clock/viewport leave an old actionable row on the new frame.
            guard time.isFinite,size.width.isFinite,size.height.isFinite,size.width > 0,size.height > 0 else {
                hits.removeAll()
                selection = nil
                hotContact = nil
                buttonContact = nil
                hotFrame = nil
                buttons = nil
                self.revision = nil
                return
            }
            if self.time-time >= DanmakuInteractionPolicy.frameTolerance {
                selection = nil
                hotContact = nil
                buttonContact = nil
                if (hotFrame?.issued ?? 0) < issued { hotFrame = nil }
                if (buttons?.issued ?? 0) < issued { buttons = nil }
            }
            let canvas = CGRect(origin:.zero,size:size)
            let viewport = area.map { $0.intersection(canvas) } ?? canvas
            let allowed = DanmakuInteractionPolicy.shouldPerformHitTest(drawn.count)
            let scale = density.isFinite ? max(1,density) : 1
            if let press = hotContact,issued >= (hotFrame?.issued ?? 0),
               press.revision != revision || press.size != size || captions?.covers(press.origin) == true {
                hotContact = nil
            }
            if let press = buttonContact,issued >= (buttons?.issued ?? 0),
               press.revision != revision || press.size != size || !press.accepts(press.origin,captions:captions) {
                buttonContact = nil
            }
            if self.revision != revision || self.size != size || touchArea != viewport || !allowed ||
                self.density != scale || selection?.visible(lanes:lanes,mask:mask,captions:captions) == false {
                selection = nil
            }
            touchArea = viewport
            self.density = scale
            visibility = mask
            captionCover = captions
            laneCount = lanes
            self.hits = allowed ? drawn : []
            self.time = time
            self.revision = revision
            self.size = size
        }
    }
    func capture(_ point:CGPoint,at time:Double,revision:UUID,size:CGSize,overlayTime:Double? = nil) -> UUID? {
        lock.withLock {
            guard selection?.confirmed != true else { return nil }
            selection = nil
            // Standard rows can have a configured time offset. Their clock
            // must not be used to query the BAS or hot layer above them.
            func covered(_ point:CGPoint) -> Bool {
                guard let overlayTime else { return false }
                return !overlayTime.isFinite ||
                    buttonSurfaceLocked(point,at:overlayTime,revision:revision,size:size) != nil ||
                    hotLocked(point,at:overlayTime,revision:revision,size:size) != nil
            }
            guard self.revision == revision,self.size == size,abs(self.time-time) < DanmakuInteractionPolicy.frameTolerance,
                  touchArea.contains(point),!covered(point),visibility?.allows(point) != false,
                  captionCover?.covers(point) != true else { return nil }
            // Later rows paint above earlier rows. Preserve that order for
            // exact hits and ties, otherwise use the closest visible glyph box.
            var best:Hit?
            var ink = point
            var nearest = CGFloat.infinity
            for item in hits.reversed() {
                if let lane = item.lane,let laneCount,!(0..<max(0,laneCount)).contains(lane) { continue }
                let rect = item.rect.intersection(touchArea)
                let distance = DanmakuInteractionPolicy.distance(point,to:rect,density:density)
                guard distance < nearest else { continue }
                let edge = CGPoint(x:min(rect.maxX,max(rect.minX,point.x)),y:min(rect.maxY,max(rect.minY,point.y)))
                // RenderEngine.findHitItem ranks visible fragments. For a
                // slop hit, the nearest ink may be under an upper action even
                // when the finger is in clear space between two rows.
                guard edge == point || (!covered(edge) && visibility?.allows(edge) != false &&
                                        captionCover?.covers(edge) != true) else { continue }
                ink = edge
                best = Hit(rect:rect,row:item.row,textCenter:item.center,lane:item.lane,frozenAt:self.time)
                nearest = distance
                if distance == 0 { break }
            }
            guard let hit = best else { return nil }
            let target = Capture(hit:hit,origin:point,ink:ink)
            selection = target
            return target.id
        }
    }
    func confirm(_ id:UUID,revision:UUID,size:CGSize,media:Double? = nil,
                 captions:CaptionPlacementPolicy.Hit? = nil) -> Bullet? {
        lock.withLock {
            guard let target = selection,target.id == id,!target.confirmed else { return nil }
            guard self.revision == revision,self.size == size,
                  target.visible(lanes:laneCount,mask:visibility,captions:captions ?? captionCover)
            else { selection = nil; return nil }
            if let media {
                for point in [target.origin,target.ink] {
                    if buttonSurfaceLocked(point,at:media,revision:revision,size:size) != nil ||
                        hotLocked(point,at:media,revision:revision,size:size) != nil {
                        selection = nil
                        return nil
                    }
                }
            }
            selection?.confirmed = true
            return target.hit.row
        }
    }
    func confirmed(_ id:UUID,revision:UUID,size:CGSize) -> Hit? {
        lock.withLock {
            guard let selection,selection.confirmed,selection.id == id,
                  self.revision == revision,self.size == size else { return nil }
            return selection.hit
        }
    }
    func frozen(revision:UUID,size:CGSize,owner:UUID? = nil,area:CGRect? = nil,lanes:Int? = nil,
                mask:MaskDrawing.Placement? = nil,captions:CaptionPlacementPolicy.Hit? = nil) -> Hit? {
        lock.withLock {
            guard self.owner == owner,self.revision == revision,self.size == size,let selection else { return nil }
            if let area {
                guard area.intersection(CGRect(origin:.zero,size:size)) == touchArea,
                      selection.visible(lanes:lanes,mask:mask,captions:captions) else { return nil }
            }
            return selection.hit
        }
    }
    func release(_ id:UUID) {
        lock.withLock { if selection?.id == id { selection = nil } }
    }
}

enum DanmakuInteractionPolicy {
    static let frameTolerance = 0.4
    static func acceptsAction(origin:CGPoint,point:CGPoint,size:CGSize,
                              captions:CaptionPlacementPolicy.Hit?) -> Bool {
        guard size.width.isFinite,size.height.isFinite,size.width > 0,size.height > 0 else { return false }
        let bounds = CGRect(origin:.zero,size:size)
        return bounds.contains(origin) && bounds.contains(point) &&
            abs(point.x-origin.x) <= 8 && abs(point.y-origin.y) <= 8 &&
            captions?.covers(origin) != true && captions?.covers(point) != true
    }
    // PlayerGestureHandler.detectPlayerTapGestures and waitForPlayerTapRelease.
    // Strict slop applies only to captured text. A hot-bar or BAS button has
    // its own release rule. The system double-tap wait comes after lift.
    struct RowPress:Sendable {
        let point:CGPoint
        let began:TimeInterval
        let size:CGSize
        let seek:UInt
        func accepts(_ position:CGPoint,at time:TimeInterval,size:CGSize,seek:UInt) -> Bool {
            let dx = position.x-point.x,dy = position.y-point.y
            return self.seek == seek && self.size == size && time.isFinite && began.isFinite &&
                time >= began && time < began + 0.3 && dx*dx + dy*dy <= 4 &&
                CGRect(origin:.zero,size:size).contains(position)
        }
    }
    // 703 DanmakuClickPolicy bounds the synchronous scan of this frame.
    // Cached segments and the independently bounded BAS/hot layers do not count.
    static func shouldPerformHitTest(_ visibleItemCount:Int) -> Bool {
        (0...8_000).contains(visibleItemCount)
    }
    static func distance(_ point:CGPoint,to rect:CGRect,density:CGFloat) -> CGFloat {
        guard point.x.isFinite,point.y.isFinite,density.isFinite,density >= 1,
              !rect.isNull,!rect.isInfinite,rect.size.width > 0,rect.size.height > 0,
              rect.minX.isFinite,rect.minY.isFinite,rect.maxX.isFinite,rect.maxY.isFinite else { return .infinity }
        let dx = max(0,rect.minX-point.x,point.x-rect.maxX)
        let dy = max(0,rect.minY-point.y,point.y-rect.maxY)
        // Upstream thresholds are physical pixels. Layout and taps use points.
        guard dx <= min(20/density,max(6/density,rect.height*0.25)),
              dy <= min(24/density,max(6/density,rect.height*0.35)) else { return .infinity }
        return dx*dx+dy*dy
    }

    private static let timestamp = try? NSRegularExpression(
        pattern:#"(?<![\d:])(\d{1,2}):(\d{2})(?::(\d{2}))?(?![\d:])"#)

    static func jumpSeconds(_ text:String,duration:Double) -> Int? {
        guard duration.isFinite,duration > 0,
              let match = timestamp?.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
        func part(_ index:Int) -> Int? {
            guard let range = Range(match.range(at:index),in:text) else { return nil }
            return Int(text[range])
        }
        guard let first = part(1),let second = part(2),second < 60 else { return nil }
        var seconds = first * 60 + second
        if match.range(at:3).location != NSNotFound {
            guard let third = part(3),third < 60 else { return nil }
            seconds = seconds * 60 + third
        }
        return seconds > 0 && Double(seconds) < duration ? seconds : nil
    }

    // Text came from a public comment. Never interpret it as a regex, a user
    // rule or a comma-delimited list supplied by the viewer. Escape a literal
    // only when it cannot be represented by a single ordinary keyword.
    static func keyword(_ text:String) -> String? {
        let word = text.trimmed
        guard !word.isEmpty else { return nil }
        if !DanmakuRules.isRegexCandidate(word),!DanmakuRules.isUserCandidate(word),
           !word.hasPrefix("["),!word.hasPrefix("{"),DanmakuRules.parse(word) == [word] { return word }
        let escaped = NSRegularExpression.escapedPattern(for:word).unicodeScalars.map { scalar in
            CharacterSet.newlines.contains(scalar) ? "\\x{\(String(scalar.value,radix:16))}" : String(scalar)
        }.joined()
        return DanmakuRules.regexPrefix + escaped
    }

    static func sender(_ row:Bullet,mid:Int) -> String? {
        let hash = row.userID.trimmed
        guard !row.mine(mid),!hash.isEmpty,hash.rangeOfCharacter(from:.newlines) == nil else { return nil }
        let rule = DanmakuRules.appendUserHash("",userHash:hash)
        guard DanmakuRules.matches(content:"",rule:rule,userHash:hash) else { return nil }
        return rule
    }
}

// DanmakuTapAnchor, resolveDanmakuToolbarPosition and DanmakuToolbarBubbleShape (703).
// All inputs share one window coordinate space. The rectangle returned in
// frame is window-relative. The path points and body are local to that frame.
struct DanmakuToolbarPlacement:Equatable,Sendable {
    let frame,body:CGRect
    let radius:CGFloat
    let pointsUp:Bool
    let tip,left,right:CGPoint

    private static let gap:CGFloat = 6
    private static func valid(_ rect:CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite &&
            rect.size.width.isFinite && rect.size.height.isFinite &&
            rect.size.width > 0 && rect.size.height > 0 && rect.maxX.isFinite && rect.maxY.isFinite
    }
    private static func viewport(player:CGRect,safe:CGRect) -> CGRect? {
        guard valid(player),valid(safe) else { return nil }
        let visible = player.intersection(safe)
        guard valid(visible),visible.width >= 40 + 2 * gap,visible.height > 2 * gap else { return nil }
        return visible
    }
    static func maxWidth(player:CGRect,safe:CGRect) -> CGFloat {
        guard let visible = viewport(player:player,safe:safe) else { return 0 }
        return visible.width - 2 * gap
    }
    static func resolve(player:CGRect,safe:CGRect,row:CGRect,press:CGPoint,size:CGSize) -> Self? {
        guard let visible = viewport(player:player,safe:safe),valid(row),valid(row.intersection(visible)),
              press.x.isFinite,press.y.isFinite,valid(CGRect(origin:.zero,size:size)) else { return nil }
        let bounds = visible.insetBy(dx:gap,dy:gap)
        guard size.width <= bounds.width,size.height <= bounds.height else { return nil }
        let ink = row.intersection(visible)
        let anchor = min(ink.maxX,max(ink.minX,press.x))
        let x = min(bounds.maxX-size.width,max(bounds.minX,anchor-size.width/2))
        let below = ink.maxY + gap
        let above = ink.minY - size.height - gap
        let pointsUp = below <= bounds.maxY-size.height
        guard pointsUp || above >= bounds.minY else { return nil }
        let frame = CGRect(origin:CGPoint(x:x,y:pointsUp ? below : above),size:size)
        let arrow = min(gap,size.height/4)
        let body = CGRect(x:0,y:pointsUp ? arrow : 0,width:size.width,height:size.height-arrow)
        let radius = min(body.height/2,size.width/4)
        let half = min(arrow * 2/3,size.width/8)
        let clearance = radius + half
        let center = min(size.width-clearance,max(clearance,anchor-frame.minX))
        let edge = pointsUp ? body.minY : body.maxY
        return Self(frame:frame,body:body,radius:radius,pointsUp:pointsUp,
                    tip:CGPoint(x:center,y:pointsUp ? 0 : size.height),
                    left:CGPoint(x:center-half,y:edge),right:CGPoint(x:center+half,y:edge))
    }
}
