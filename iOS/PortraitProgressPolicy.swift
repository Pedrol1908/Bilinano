// GPL-3.0 · PortraitProgressBarLayoutPolicy, PortraitProgressSyncPolicy,
// VideoProgressScrubbingPolicy, SeekTickHapticPolicy and SeekPreviewBubble.
import Foundation

enum PortraitProgressPolicy {
    // PortraitVideoPager.portraitPageInViewport. The current slot can stay
    // committed long after its lazy page has left the visible scroll window.
    struct Viewport:Equatable,Sendable {
        let generation:UInt
        let slots:Set<String>
        func contains(_ slot:String,generation:UInt) -> Bool {
            self.generation == generation && !slot.isEmpty && slots.contains(slot)
        }
    }
    struct Overlay:Equatable,Sendable {
        let host:BulletHostState
        let controls,compactComments:Bool
        init(active:Bool,visible:Bool,ready:Bool,chrome:Bool,detail:Bool,other:Bool,comments:Bool) {
            // A partially visible committed page may continue playback.
            // A prepared neighbour must never borrow its subtitle timeline.
            host = BulletHostState(covered:!visible || !ready,background:!active)
            controls = chrome && !detail && !other && !comments
            compactComments = comments
        }
    }

    // PortraitSubtitleOverlay.resolvePortraitSubtitleBelongsToPage and
    // BottomControlBar.resolveSubtitlePanelTrackOptions. A CID-less feed
    // row must be resolved by the player before it can own a subtitle menu.
    enum Captions {
        static func belongs(bv:String,cid:Int,session:UUID,sourceBV:String,sourceCID:Int,
                            currentSession:UUID) -> Bool {
            cid > 0 && cid == sourceCID && !bv.trimmed.isEmpty && bv == sourceBV && session == currentSession
        }
        static func options(_ tracks:[CaptionTrack]) -> [CaptionTrack] {
            var seen = Set<String>()
            return tracks.filter { !$0.id.trimmed.isEmpty && !$0.label.trimmed.isEmpty && seen.insert($0.id).inserted }
        }
        // Resolve the actual row again when UIKit delivers the menu action.
        // Even a stable track ID can receive a replacement URL or local file.
        static func selection(_ selected:CaptionTrack,in tracks:[CaptionTrack]) -> CaptionTrack? {
            guard let current = options(tracks).first(where:{ $0.id == selected.id }),current == selected else { return nil }
            return current
        }
    }

    // VideoPlayerOverlay remembers showHeatmap by BV and CID. This local
    // preference never takes ownership of the shared PBP load or cache.
    struct HeatPart:Equatable,Sendable {
        let bv:String
        let cid:Int
        init?(bv:String,cid:Int,enabled:Bool,samples:Int) {
            // PortraitHeatRidge needs a line segment to draw.
            guard enabled,samples > 1,!bv.trimmed.isEmpty,cid > 0 else { return nil }
            self.bv = bv
            self.cid = cid
        }
    }

    // ChapterListPanel remains mounted while the same page is being laid
    // out again. Its buttons are inert until that page owns the viewport.
    enum ChapterAccess:Equatable,Sendable {
        case dismiss,aligning,ready
        init(samePage:Bool,sameOutput:Bool,original:[Chapter],current:[Chapter],aligned:Bool) {
            guard samePage,sameOutput,!original.isEmpty,original == current else {
                self = .dismiss
                return
            }
            self = aligned ? .ready : .aligning
        }
    }

    // A pending seek and a full-screen gesture both represent time in
    // the playing item. A bar drag instead represents an old finger X.
    static func followsResize(sameMedia:Bool,oldSeek:UInt,newSeek:UInt,oldOutput:UUID,
                              newOutput:UUID,oldLocal:Bool,newLocal:Bool) -> Bool {
        sameMedia && oldSeek == newSeek && oldOutput == newOutput && oldLocal == newLocal
    }

    // A horizontal progress gesture belongs to the actual bar rectangle.
    // A height-only resize or swapping the safe sides of a landscape phone
    // can move the target without changing its usable width.
    struct TrackFrame:Equatable,Sendable {
        let viewport:CGSize
        let left,top,width:Double
        init?(viewport:CGSize,leading:Double,trailing:Double,bottom:Double) {
            let w = Double(viewport.width),h = Double(viewport.height)
            guard w.isFinite,h.isFinite,w > 0,h > 0,
                  leading.isFinite,trailing.isFinite,bottom.isFinite else { return nil }
            let style = PortraitProgressPolicy.layout(width:w)
            let x = style.inset(leading)
            let length = w - x - style.inset(trailing)
            let y = h - max(style.bottomInset,bottom) - style.touchHeight
            guard length > 1,y >= 0 else { return nil }
            self.viewport = viewport
            left = x
            width = length
            top = y
        }
    }
    // Lazy cells can disappear in the same transaction that another cell
    // begins dragging. Only the initiating gesture can unlock page scrolling.
    struct Scrub:Equatable,Sendable {
        private(set) var active:UUID?
        mutating func begin() -> UUID? {
            guard active == nil else { return nil }
            let token = UUID()
            active = token
            return token
        }
        mutating func end(_ token:UUID) {
            if active == token { active = nil }
        }
        mutating func cancel() { active = nil }
    }

    struct Layout:Equatable,Sendable {
        let horizontal,bottom,touch,thumb,corner:Double
        let previewY,portraitY,landscapeY,bubbleY:Double
        let font,paddingX,paddingY,bubbleCorner:Double
        let idle = 2.0,dragging = 5.0
        var touchHeight:Double { max(44,touch * 0.9) }
        var bottomInset:Double { bottom * 0.9 }
        func inset(_ safe:Double) -> Double { max(20,horizontal,safe.isFinite ? safe : 0) }
    }
    static func layout(width:Double) -> Layout {
        let width = width.isFinite ? width : 0
        if width >= 1600 {
            return Layout(horizontal:16,bottom:16,touch:64,thumb:16,corner:6,previewY:-108,
                          portraitY:-304,landscapeY:-150,bubbleY:-52,font:22,paddingX:16,paddingY:8,bubbleCorner:10)
        }
        if width >= 840 {
            return Layout(horizontal:12,bottom:14,touch:56,thumb:14,corner:5,previewY:-104,
                          portraitY:-294,landscapeY:-144,bubbleY:-46,font:20,paddingX:14,paddingY:7,bubbleCorner:9)
        }
        if width >= 600 {
            return Layout(horizontal:10,bottom:13,touch:52,thumb:13,corner:5,previewY:-100,
                          portraitY:-282,landscapeY:-136,bubbleY:-43,font:19,paddingX:13,paddingY:6,bubbleCorner:8)
        }
        return Layout(horizontal:8,bottom:12,touch:48,thumb:12,corner:4,previewY:-96,
                      portraitY:-250,landscapeY:-124,bubbleY:-40,font:18,paddingX:12,paddingY:6,bubbleCorner:8)
    }

    struct Preview:Equatable,Sendable {
        let width,height,offset:Double
    }
    static func preview(width:Double,height:Double,aspect:Double) -> Preview? {
        guard width.isFinite,height.isFinite,width > 40,height-140 >= 120,aspect.isFinite,aspect > 0 else { return nil }
        let portrait = aspect < 1
        let scale = width >= 840 ? 1.2 : (width >= 600 ? 1.1 : 1)
        let w = min(width-32,((portrait ? 120.0 : 144.0)*scale).rounded())
        let low = ((portrait ? 144.0 : 72.0)*scale).rounded()
        let high = ((portrait ? 224.0 : 164.0)*scale).rounded()
        let h = min(height-140,high,max(low,(w/aspect).rounded()))
        let style = layout(width:width)
        let preferred = portrait ? style.portraitY : style.landscapeY
        let offset = height < 480 ? -(h+48) : min(preferred,-(h+16))
        return Preview(width:w,height:h,offset:offset)
    }
    static func left(x:Double,width:Double,bubble:Double) -> Double {
        guard width.isFinite,x.isFinite,bubble.isFinite,bubble > 0,width > bubble else { return 0 }
        return min(width-bubble,max(0,x-bubble/2)).rounded()
    }
    // PortraitVideoPager places whole-screen swipe previews above the home
    // indicator. Its anchor spans the entire viewport instead of the bar.
    static func swipeOrigin(target:Double,duration:Double,viewport:CGSize,bubble:Preview) -> CGPoint? {
        let width = Double(viewport.width),height = Double(viewport.height)
        guard width.isFinite,height.isFinite,target.isFinite,duration.isFinite,duration > 0,
              bubble.width.isFinite,bubble.width > 0,bubble.width <= width,
              bubble.height.isFinite,bubble.height > 0,bubble.height <= height else { return nil }
        let center = width*fraction(target,duration:duration)
        return CGPoint(x:left(x:center,width:width,bubble:bubble.width),
                       y:max(0,height-(height < 320 ? 64 : 120)-bubble.height))
    }
    // VideoProgressScrubbingPolicy.resolveActiveChapterLabelAtPosition.
    // Use the original chapter starts. Only the scrub bubble carries the
    // preceding label across a gap. The playing chapter still ends on time.
    static func previewChapter(_ chapters:[Chapter],at seconds:Double) -> String? {
        guard seconds.isFinite else { return nil }
        let time = max(0,seconds)
        var last:String?
        for chapter in chapters where chapter.seek <= time {
            last = chapter.text
            if chapter.end > chapter.seek,time <= chapter.end { break }
        }
        guard let title = last?.trimmed,!title.isEmpty else { return nil }
        return title
    }
    static func tilt(velocity:Double) -> Double {
        guard velocity.isFinite else { return 0 }
        return 3.5*(velocity/(abs(velocity)+900))
    }
    static func accepts(snapshot:String,snapshotCID:Int,current:String,currentCID:Int) -> Bool {
        !snapshot.trimmed.isEmpty && snapshot == current &&
            (snapshotCID <= 0 || currentCID <= 0 || snapshotCID == currentCID)
    }
    static func clamped(_ seconds:Double,duration:Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return duration.isFinite && duration > 0 ? min(duration,max(0,seconds)) : max(0,seconds)
    }
    static func fraction(_ seconds:Double,duration:Double) -> Double {
        guard duration.isFinite,duration > 0 else { return 0 }
        return clamped(seconds,duration:duration)/duration
    }
    // VideoProgressBar uses the original fromMs, not the overlap-clipped
    // ribbon boundary. Edge markers would obscure the start/end of the track.
    static func chapterMarks(_ chapters:[Chapter],duration:Double) -> [Double] {
        guard duration.isFinite,duration > 0 else { return [] }
        var seen = Set<Double>()
        return chapters.compactMap { chapter in
            let position = chapter.seek / duration
            guard (0.01...0.99).contains(position),seen.insert(position).inserted else { return nil }
            return position
        }
    }
    static func holding(_ pending:Double?,clock:Double) -> Bool {
        guard let pending,pending.isFinite,pending >= 0 else { return false }
        return !clock.isFinite || abs(pending-clock) > 0.5
    }
    // PlaybackSeekController.shouldHoldPendingSeekPosition. An AVPlayer
    // sample can cross the destination between ticks in either direction.
    // This lock changes the displayed slider only; it never orders a seek.
    struct Pending:Sendable {
        let origin,target,started:Double
        func holds(clock:Double,now:Double,ended:Bool) -> Bool {
            guard !ended,now.isFinite,started.isFinite,now >= started,now-started < 2,
                  origin.isFinite,origin >= 0,origin != target,
                  PortraitProgressPolicy.holding(target,clock:clock) else { return false }
            guard clock.isFinite,clock >= 0 else { return true }
            return target > origin ? clock < target : clock > target
        }
    }
    static func target(x:Double,width:Double,duration:Double) -> Double? {
        guard x.isFinite,width.isFinite,width > 0,duration.isFinite,duration > 0 else { return nil }
        let value = min(1,max(0,x/width))*duration
        return min(duration,(value*1000).rounded()/1000)
    }

    // PortraitProgressBar deliberately disables fine mode and chapter snap.
    // Only the horizontal displacement is used once the drag has begun.
    struct Drag:Equatable,Sendable {
        let origin,width,duration:Double
        let relative:Bool
        private(set) var target:Double
        private var lastMove:Double
        private var anchorX,anchorTime:Double
        private var pulse = TimelinePulse()
        init?(origin:Double,x:Double,width:Double,duration:Double,relative:Bool,now:Double) {
            guard origin.isFinite,now.isFinite,
                  let touch = PortraitProgressPolicy.target(x:x,width:width,duration:duration) else { return nil }
            let start = PortraitProgressPolicy.clamped(origin,duration:duration)
            self.origin = start
            self.width = width
            self.duration = duration
            self.relative = relative
            lastMove = now
            anchorX = x
            target = relative ? start : touch
            anchorTime = target
            _ = pulse.update(target:target,fine:false,snap:false,now:now)
        }
        // Use the same 24–150 ms curve as the ordinary and fullscreen bars.
        mutating func move(x:Double,now:Double) -> Double? {
            guard x.isFinite,now.isFinite else { return nil }
            lastMove = now
            if relative {
                let shift = ((x-anchorX)/width*duration*1000).rounded()/1000
                let proposed = anchorTime+shift
                target = min(duration,max(0,proposed))
                if proposed <= 0 || proposed >= duration {
                    anchorTime = target
                    anchorX = x
                }
            } else if let absolute = PortraitProgressPolicy.target(x:x,width:width,duration:duration) {
                target = absolute
            }
            return pulse.update(target:target,fine:false,snap:false,now:now)
        }
        func stale(now:Double,actual:Double,playing:Bool) -> Bool {
            PlaybackSeekPolicy.staleDrag(last:lastMove,now:now,actual:actual,slider:target,playing:playing)
        }
    }
}
