// GPL-3.0 · PortraitBottomContainer, ThinWigglyProgressBar,
// VideoProgressScrubbingPolicy, PortraitProgressSyncPolicy and SeekPreviewBubble.
import SwiftUI
import AVFoundation
import UIKit

private struct PortraitShotOwner:Equatable {
    let page:PortraitPageOwner
    let offline:Bool
    let duration:Double
    let output:UUID
}

private struct PortraitTrackOwner:Equatable {
    let media:PortraitShotOwner
    let revision:UInt
    let frame:PortraitProgressPolicy.TrackFrame
    let local:Bool
    var output:UUID { media.output }
    var width:Double { frame.width }
    var duration:Double { media.duration }
    func follows(_ old:Self) -> Bool {
        PortraitProgressPolicy.followsResize(sameMedia:media == old.media,oldSeek:old.revision,newSeek:revision,
            oldOutput:old.output,newOutput:output,oldLocal:old.local,newLocal:local)
    }
}

// Capture the owner on touch-down, before the pan recognizer decides its
// direction. A tap that ends after a page change cannot seek its replacement.
private struct PortraitTrackInput:UIViewRepresentable {
    enum Event {
        case tap(Double)
        case begin(UUID,Double)
        case move(UUID,Double,Double)
        case finish(UUID,Double)
        case cancel(UUID)
        var contact:UUID? {
            switch self {
            case .tap:return nil
            case .begin(let id,_),.move(let id,_,_),.finish(let id,_),.cancel(let id):return id
            }
        }
    }
    let owner:PortraitTrackOwner
    let receive:(Event) -> Void
    func makeUIView(context:Context) -> Zone { Zone(frame:.zero) }
    func updateUIView(_ view:Zone,context:Context) {
        if owner != view.owner { view.invalidate() }
        view.owner = owner
        view.receive = receive
    }
    static func dismantleUIView(_ view:Zone,coordinator:()) {
        view.invalidate()
        view.receive = nil
    }

    final class Zone:UIView,UIGestureRecognizerDelegate {
        var owner:PortraitTrackOwner?
        var receive:((Event) -> Void)?
        private var touched:PortraitTrackOwner?
        private var start:CGFloat = 0
        private var moved = false
        private var contact:UUID?
        override init(frame:CGRect) {
            super.init(frame:frame)
            isAccessibilityElement = false
            backgroundColor = .clear
            let pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
            let tap = UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
            tap.delegate = self
            tap.require(toFail:pan)
            addGestureRecognizer(tap)
        }
        required init?(coder:NSCoder) { return nil }
        func invalidate() {
            if let contact,let receive {
                // updateUIView can invalidate a recognizer during a view
                // transaction. Deliver only its original finger's cancel.
                Task { @MainActor in receive(.cancel(contact)) }
            }
            contact = nil
            touched = nil
            moved = false
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
            guard let owner else { return false }
            touched = owner
            start = touch.location(in:self).x
            return true
        }
        override func gestureRecognizerShouldBegin(_ recognizer:UIGestureRecognizer) -> Bool {
            guard touched != nil,touched == owner,window != nil else { return false }
            if let pan = recognizer as? UIPanGestureRecognizer {
                let v = pan.velocity(in:self)
                return abs(v.x) > abs(v.y)
            }
            return true
        }
        @objc private func tapped(_ gesture:UITapGestureRecognizer) {
            guard touched != nil,touched == owner,!moved,gesture.state == .ended,window != nil else { return }
            receive?(.tap(gesture.location(in:self).x))
            invalidate()
        }
        @objc private func drag(_ gesture:UIPanGestureRecognizer) {
            guard touched != nil,touched == owner else { return }
            let x = gesture.location(in:self).x
            switch gesture.state {
            case .began:
                moved = true
                let id = UUID()
                contact = id
                receive?(.begin(id,start))
                receive?(.move(id,x,gesture.velocity(in:self).x))
            case .changed:
                if let contact { receive?(.move(contact,x,gesture.velocity(in:self).x)) }
            case .ended:
                if let id = contact {
                    contact = nil
                    receive?(.finish(id,x))
                }
                invalidate()
            case .cancelled,.failed:
                if let id = contact {
                    contact = nil
                    receive?(.cancel(id))
                }
                invalidate()
            default: break
            }
        }
    }
}

private struct PortraitTrackPreview:View {
    struct Swipe {
        let viewport:CGSize
        let position:CGPoint?
        let delta:String
    }
    let engine:Transport
    let frame:PlayerShots.Frame?
    let aspect:Double?
    let size:PortraitProgressPolicy.Preview?
    let text:String
    let chapter:String?
    let layout:PortraitProgressPolicy.Layout
    let trackWidth,center,top:Double
    let tilt:Double
    var swipe:Swipe? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheets:[URL:UIImage] = [:]
    private var picture:CGImage? {
        guard size != nil,let frame,let image = sheets[frame.url]?.cgImage,
              let crop = frame.sourceRect(sheetWidth:image.width,sheetHeight:image.height,aspect:aspect) else { return nil }
        return image.cropping(to:crop)
    }
    var body:some View {
        let plan = PlayerShots.SheetPlan(size == nil ? [] : (frame.map { [$0] } ?? []))
        let image = picture
        let compact = image != nil && size != nil
        let width = min(trackWidth,compact ? (size?.width ?? 0) : layout.font*(swipe == nil ? 9.5 : 13))
        let x = swipe.map { value in
            compact ? Double(value.position?.x ?? 0) : max(0,(Double(value.viewport.width)-width)/2)
        } ?? PortraitProgressPolicy.left(x:center,width:trackWidth,bubble:width)
        let extra = !compact && chapter != nil ? layout.font : 0
        let y = swipe.map { value in
            compact ? Double(value.position?.y ?? 0) : max(0,(Double(value.viewport.height)-layout.font*4)/2)
        } ?? max(0,top+(compact ? (size?.offset ?? layout.bubbleY) : layout.bubbleY-extra))
        ZStack(alignment:.bottom) {
            if let image,let size {
                Image(decorative:image,scale:1).resizable().scaledToFill()
                    .frame(width:width,height:size.height).clipped()
            }
            VStack(spacing:2) {
                if let chapter {
                    Text(verbatim:chapter).font(.system(size:layout.font*0.72,weight:.medium))
                        .lineLimit(1).truncationMode(.tail)
                }
                Text(verbatim:text)
                    .font(.system(size:compact ? layout.font*0.72 : layout.font,weight:.semibold,design:.rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                if !compact,let swipe {
                    Text(verbatim:swipe.delta)
                        .font(.system(size:layout.font*0.8,weight:.medium,design:.rounded))
                        .monospacedDigit().lineLimit(1)
                }
            }
            .padding(.horizontal,compact ? 4 : layout.paddingX).padding(.vertical,layout.paddingY)
            .frame(width:width).foregroundStyle(.white)
            .background(.black.opacity(compact ? 0.68 : 0.82))
        }
        .clipShape(.rect(cornerRadius:layout.bubbleCorner))
        .rotationEffect(.degrees(reduceMotion ? 0 : tilt),anchor:.bottom)
        .animation(reduceMotion ? nil : .spring(duration:0.22,bounce:0.15),value:tilt)
        .offset(x:x,y:y)
        .allowsHitTesting(false).accessibilityHidden(true)
        .modifier(ShotSpriteLoader(engine:engine,plan:plan,sheets:$sheets))
    }
}

// PbpProgressPolicy and VideoProgressBar. Keep the curve independent of
// playback ticks, buffering updates and the moving seek thumb.
private struct PortraitHeatRidge:View,Equatable {
    let heat:ProgressHeat
    let duration:Double
    let thickness:Double

    nonisolated static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.duration == rhs.duration && lhs.thickness == rhs.thickness &&
            lhs.heat.step == rhs.heat.step && lhs.heat.points == rhs.heat.points
    }
    var body:some View {
        Canvas { context,size in
            let width = Double(size.width)
            let samples = heat.trace(width:width,duration:duration)
            guard samples.count > 1,size.height > 0 else { return }
            let center = Double(size.height)/2
            let height = min(18,Double(size.height)*0.42)
            var area = Path()
            var ridge = Path()
            var peaks = Path()
            var previous:CGPoint?
            var wasHot = false
            area.move(to:CGPoint(x:0,y:center))
            for sample in samples {
                let strength = sample.hot ? 1.14 : (sample.intensity < 0.3 ? 0.78 : 1.0)
                let fraction = PortraitProgressPolicy.fraction(sample.position,duration:duration)
                let point = CGPoint(x:width*fraction,y:center-height*min(1,sample.intensity*strength))
                area.addLine(to:point)
                if let previous {
                    ridge.addLine(to:point)
                    if wasHot || sample.hot {
                        peaks.move(to:previous)
                        peaks.addLine(to:point)
                    }
                } else { ridge.move(to:point) }
                previous = point
                wasHot = sample.hot
            }
            area.addLine(to:CGPoint(x:width,y:center))
            area.closeSubpath()
            let tint = Color.accentColor
            let ramp = Gradient(colors:[tint.opacity(0.18),tint.opacity(0.03)])
            context.fill(area,with:.linearGradient(ramp,startPoint:CGPoint(x:0,y:center-height),
                                                    endPoint:CGPoint(x:0,y:center)))
            context.stroke(ridge,with:.color(tint.opacity(0.14)),
                           style:StrokeStyle(lineWidth:thickness*2.8,lineCap:.round,lineJoin:.round))
            context.stroke(ridge,with:.color(tint.opacity(0.46)),
                           style:StrokeStyle(lineWidth:thickness*0.9,lineCap:.round,lineJoin:.round))
            context.stroke(peaks,with:.color(tint.opacity(0.68)),
                           style:StrokeStyle(lineWidth:thickness*1.25,lineCap:.round))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PortraitProgressBar:View {
    private typealias Policy = PortraitProgressPolicy
    let engine:Transport
    let row:Media
    let enabled:Bool
    let page:PortraitPageOwner?
    let currentPage:@MainActor () -> PortraitPageOwner?
    let heat:ProgressHeat?
    let swipeTarget:Double?
    @Binding var interaction:PortraitProgressPolicy.Scrub
    private var scrubbing:Bool { interaction.active != nil }
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("playerRelativeDrag") private var relative = false
    @AppStorage("playerShowShots") private var showShots = true
    @AppStorage("chapterPosition") private var chapterPosition = 1
    @AppStorage("playerGlass") private var glass = true
    @AppStorage("reduceMotion") private var steady = false
    @AppStorage(OfficialVibration.master) private var haptics = true
    @State private var drag:Policy.Drag?
    @State private var owner:PortraitTrackOwner?
    @State private var rendered:PortraitTrackOwner?
    @State private var claim:UUID?
    @State private var finger:UUID?
    @State private var bulletScrub:TimelineBulletScrub?
    private struct Swipe {
        let id = UUID()
        let owner:PortraitTrackOwner
        let start:Double
    }
    @State private var swipe:Swipe?
    @State private var shots:PlayerShots?
    @State private var loadedKey:PortraitShotOwner?
    @State private var tilt:Double = 0
    @State private var movement:UInt = 0
    private struct Committed {
        let ticket = UUID()
        let owner:PortraitTrackOwner
        let position:Policy.Pending
        let earlierEnd:UUID?
        func finished(_ event:UUID?) -> Bool { event != nil && event != earlierEnd }
    }
    @State private var pending:Committed?
    @State private var impact = UIImpactFeedbackGenerator(style:.light)

    private var visible:Bool {
        guard enabled,phase == .active,!library.privacy.locked,library.activeVideo === engine,
              engine.ready,!engine.live,!engine.audioOnly,!engine.busy,!engine.controlsLocked,
              !engine.inFullScreen,!engine.inPictureInPicture,!engine.requestingPicture,
              !engine.dlna.active,!engine.player.isExternalPlaybackActive,engine.error == nil,
              engine.surfaceSeekable,engine.duration < Double(Int.max),let source = engine.source,
              source.kind == .video,!engine.storySwitching,engine.storyPrompt == nil else { return false }
        return Policy.accepts(snapshot:row.bv,snapshotCID:row.cid,current:source.bv,currentCID:source.cid)
    }
    private func identity(_ frame:Policy.TrackFrame) -> PortraitTrackOwner? {
        guard visible,let page,let item = engine.player.currentItem,let source = engine.source,
              engine.portraitPager,page.slot == row.key,page.key == source.key,
              page.scope == library.historyScope,page.loan == engine.portraitLoan?.id,
              page.item == ObjectIdentifier(item),page.pair == engine.logPair,
              page.captions == engine.subtitles.identity else { return nil }
        let media = PortraitShotOwner(page:page,offline:engine.offline,duration:engine.duration,
                                      output:engine.outputRevision)
        return PortraitTrackOwner(media:media,revision:engine.seekRevision,frame:frame,
                                  local:!engine.usingProjection && engine.dlna.sessionID == nil)
    }
    private func current(_ snapshot:PortraitTrackOwner) -> Bool {
        // Resolve the parent's settled page again at delivery time. The old
        // view may still exist while the pager is between two parts.
        rendered == snapshot && currentPage() == snapshot.media.page && identity(snapshot.frame) == snapshot
    }
    private func time(for snapshot:PortraitTrackOwner) -> Double {
        if let drag,let claim,interaction.active == claim,owner == snapshot { return drag.target }
        if let swipeTarget,swipe?.owner == snapshot { return Policy.clamped(swipeTarget,duration:snapshot.duration) }
        if let pending,pending.owner == snapshot,
           pending.position.holds(clock:engine.clock,now:ProcessInfo.processInfo.systemUptime,
                                  ended:pending.finished(engine.portraitEnd)) {
            return pending.position.target
        }
        return Policy.clamped(engine.clock,duration:snapshot.duration)
    }
    private func clearDrag() {
        bulletScrub?.end()
        bulletScrub = nil
        finger = nil
        if let claim { interaction.end(claim) }
        claim = nil
        drag = nil
        owner = nil
        tilt = 0
    }
    private func clearPending() { pending = nil }
    private func commit(_ value:Double,for snapshot:PortraitTrackOwner) {
        guard current(snapshot),value.isFinite else { return }
        let target = Policy.clamped(value,duration:snapshot.duration)
        let origin = Policy.clamped(engine.portraitTransferTime,duration:snapshot.duration)
        let earlierEnd = engine.portraitEnd
        engine.surfaceSeek(target,session:nil)
        if engine.seekRevision != snapshot.revision,let next = identity(snapshot.frame),
           next.media == snapshot.media,next.output == snapshot.output,next.local == snapshot.local {
            pending = Committed(owner:next,position:.init(origin:origin,target:target,
                started:ProcessInfo.processInfo.systemUptime),earlierEnd:earlierEnd)
        }
    }
    private func step(_ x:Double,speed:Double) {
        if let strength = drag?.move(x:x,now:ProcessInfo.processInfo.systemUptime),haptics {
            impact.impactOccurred(intensity:strength)
        }
        if !steady && !reduceMotion {
            tilt = Policy.tilt(velocity:speed)
            movement &+= 1
        }
    }
    private func handle(_ event:PortraitTrackInput.Event,for snapshot:PortraitTrackOwner) {
        if case .cancel(let id) = event {
            if id == finger { clearDrag() }
            return
        }
        guard current(snapshot) else {
            if let id = event.contact,id == finger { clearDrag() }
            return
        }
        switch event {
        case .tap(let x):
            guard !scrubbing,let value = Policy.target(x:x,width:snapshot.width,duration:snapshot.duration) else { return }
            if haptics { impact.impactOccurred() }
            commit(value,for:snapshot)
        case .begin(let id,let x):
            guard !scrubbing,let next = Policy.Drag(origin:time(for:snapshot),x:x,width:snapshot.width,duration:snapshot.duration,
                                                   relative:relative,now:ProcessInfo.processInfo.systemUptime),
                  let ticket = interaction.begin() else { return }
            bulletScrub?.end()
            bulletScrub = snapshot.local ? TimelineBulletScrub(engine) : nil
            finger = id
            claim = ticket
            owner = snapshot
            drag = next
            if haptics { impact.impactOccurred() }
        case .move(let id,let x,let velocity):
            guard id == finger else { return }
            guard let claim,interaction.active == claim,owner == snapshot,
                  !snapshot.local || bulletScrub?.accepts(engine) == true else { clearDrag(); return }
            step(x,speed:velocity)
        case .finish(let id,let x):
            guard id == finger else { return }
            defer { if id == finger { clearDrag() } }
            guard let claim,interaction.active == claim,owner == snapshot else { return }
            step(x,speed:0)
            if let target = drag?.target,!snapshot.local || bulletScrub?.accepts(engine) == true {
                commit(target,for:snapshot)
            }
        case .cancel: break
        }
    }
    // Both gestures use the same manifest for a resolved page. Each new
    // finger gets its own ticket, including a quick swipe away and back.
    private func canPreview(_ snapshot:PortraitTrackOwner) -> Bool {
        let view = snapshot.frame.viewport
        guard showShots,!library.showLogin,!engine.offline,!snapshot.media.offline else { return false }
        return Policy.preview(width:view.width,height:view.height,aspect:engine.videoPresentationAspect ?? 16.0/9) != nil
    }
    private var shotTicket:UUID? {
        guard let snapshot = swipe?.owner ?? owner,canPreview(snapshot) else { return nil }
        return swipe?.id ?? claim
    }
    private func ownsShots(_ snapshot:PortraitTrackOwner,_ ticket:UUID) -> Bool {
        guard !Task.isCancelled,canPreview(snapshot),current(snapshot),
              engine.source?.bv == snapshot.media.page.bv,
              engine.source?.cid == snapshot.media.page.cid else { return false }
        if let swipe,swipe.id == ticket {
            return swipe.owner == snapshot && engine.dragPreview != nil && !scrubbing
        }
        return ticket == claim && ticket == interaction.active && owner == snapshot
    }
    private func loadShots(for snapshot:PortraitTrackOwner?,claim ticket:UUID?) async {
        guard let snapshot,let ticket,loadedKey != snapshot.media,ownsShots(snapshot,ticket) else { return }
        let page = snapshot.media.page
        guard page.bv.hasPrefix("BV"),page.cid > 0 else { return }
        let fields = ["bvid":page.bv,"cid":String(page.cid),"index":"1"]
        guard let data = try? await Service.shared.scopedRequest(.getVideoshot,fields,scope:page.scope),
              ownsShots(snapshot,ticket),let next = PlayerShots(data,duration:snapshot.duration) else { return }
        shots = next
        loadedKey = snapshot.media
    }
    private func previewFrame(_ snapshot:PortraitTrackOwner?,at target:Double) -> PlayerShots.Frame? {
        guard let snapshot,loadedKey == snapshot.media,canPreview(snapshot) else { return nil }
        return shots?.frame(at:target)
    }
    private func preview(_ value:Policy.Drag,at x:Double,top:Double,size:CGSize,layout:Policy.Layout) -> some View {
        let frame = previewFrame(owner,at:value.target)
        let natural = frame.map { Double($0.width)/Double($0.height) } ?? 16.0/9
        let aspect = engine.videoPresentationAspect ?? natural
        let metrics = Policy.preview(width:size.width,height:size.height,aspect:aspect)
        let delta = Int((value.target-value.origin).rounded())
        let text = Format.clock(Int(value.target)) + "  " + (delta > 0 ? "+" : "") + String(delta) + " 秒"
        let chapter = Policy.previewChapter(engine.chapters,at:value.target)
        return PortraitTrackPreview(engine:engine,frame:frame,aspect:aspect,size:metrics,text:text,chapter:chapter,layout:layout,
                                    trackWidth:value.width,center:x,top:top,tilt:tilt)
    }
    private func swipePreview(_ gesture:Swipe,target:Double,layout:Policy.Layout) -> some View {
        let viewport = gesture.owner.frame.viewport
        let duration = gesture.owner.duration
        let value = Policy.clamped(target,duration:duration)
        let frame = previewFrame(gesture.owner,at:value)
        let natural = frame.map { Double($0.width)/Double($0.height) } ?? 16.0/9
        let aspect = engine.videoPresentationAspect ?? natural
        let metrics = Policy.preview(width:viewport.width,height:viewport.height,aspect:aspect)
        let position = metrics.flatMap { Policy.swipeOrigin(target:value,duration:duration,viewport:viewport,bubble:$0) }
        let delta = value-gesture.start
        let change = (delta < 0 ? "−" : "+") + Format.clock(Int(abs(delta)))
        let text = Format.clock(Int(value)) + " / " + Format.clock(Int(duration))
        let chapter = Policy.previewChapter(engine.chapters,at:value)
        return PortraitTrackPreview(engine:engine,frame:frame,aspect:aspect,size:metrics,text:text,chapter:chapter,layout:layout,
            trackWidth:viewport.width,center:viewport.width/2,top:0,tilt:0,
            swipe:.init(viewport:viewport,position:position,delta:change))
    }
    private func track(_ snapshot:PortraitTrackOwner,layout:Policy.Layout) -> some View {
        let width = snapshot.width
        let dragging = (owner == snapshot && drag != nil && claim != nil && claim == interaction.active) ||
            (swipe?.owner == snapshot && swipeTarget != nil)
        let time = self.time(for:snapshot)
        let bar = dragging ? layout.dragging : layout.idle
        let x = width * Policy.fraction(time,duration:snapshot.duration)
        let buffer = width * Policy.fraction(engine.bufferedTo,duration:snapshot.duration)
        let thumb = min(layout.thumb,width)
        let shape = RoundedRectangle(cornerRadius:layout.corner)
        let marks = chapterPosition == 0 ? [] : Policy.chapterMarks(engine.chapters,duration:snapshot.duration)
        let chapter = ChapterBar.current(at:time,chapters:engine.chapters)?.text
        let spoken = Format.clock(Int(time))+" / "+Format.clock(Int(snapshot.duration))+(chapter.map { "，"+$0 } ?? "")
        return ZStack(alignment:.leading) {
            if let heat {
                PortraitHeatRidge(heat:heat,duration:snapshot.duration,thickness:bar)
                    .equatable().frame(width:width,height:layout.touchHeight)
            }
            shape.fill(.white.opacity(0.3)).frame(width:width,height:bar)
            shape.fill(.white.opacity(0.55)).frame(width:buffer,height:bar)
            shape.fill(.white.opacity(0.9)).frame(width:x,height:bar)
            if !marks.isEmpty {
                Canvas { context,size in
                    for mark in marks {
                        let rect = CGRect(x:size.width*mark-1,y:0,width:2,height:size.height)
                        context.fill(Path(rect),with:.color(.black.opacity(0.75)))
                    }
                }
                .frame(width:width,height:bar)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            if dragging {
                Circle().fill(.white.opacity(glass ? 0.85 : 1))
                    .frame(width:thumb,height:thumb)
                    .shadow(color:.black.opacity(0.35),radius:2)
                    .offset(x:min(width-thumb,max(0,x-thumb/2)))
            }
            if swipeTarget == nil {
                PortraitTrackInput(owner:snapshot) { event in handle(event,for:snapshot) }
                    .frame(width:width,height:layout.touchHeight)
            }
        }
        .frame(width:width,height:layout.touchHeight)
        .animation(steady || reduceMotion ? nil : .easeOut(duration:0.14),value:drag != nil)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("竖屏播放进度")
        .accessibilityValue(Text(verbatim:spoken))
        .accessibilityAdjustableAction { direction in
            guard !scrubbing,swipeTarget == nil else { return }
            commit(time + (direction == .increment ? 10 : -10),for:snapshot)
        }
        .accessibilityIdentifier("pai-portrait-progress")
    }
    var body:some View {
        GeometryReader { geo in
            let style = Policy.layout(width:geo.size.width)
            let frame = Policy.TrackFrame(viewport:geo.size,leading:geo.safeAreaInsets.leading,
                                          trailing:geo.safeAreaInsets.trailing,bottom:geo.safeAreaInsets.bottom)
            let snapshot = frame.flatMap { identity($0) }
            ZStack(alignment:.topLeading) {
                if let snapshot {
                    let bounds = snapshot.frame
                    track(snapshot,layout:style).offset(x:bounds.left,y:bounds.top)
                    if let swipe,let swipeTarget,swipe.owner == snapshot {
                        swipePreview(swipe,target:swipeTarget,layout:style).id(swipe.id)
                    } else if let drag,let claim,interaction.active == claim,owner == snapshot {
                        preview(drag,at:bounds.width*Policy.fraction(drag.target,duration:snapshot.duration),
                                top:bounds.top,size:bounds.viewport,layout:style)
                            .id(claim).offset(x:bounds.left)
                    }
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .onChange(of:snapshot,initial:true) { _,next in
                rendered = next
                if owner != nil,owner != next { clearDrag() }
                // A full-screen gesture already has a time target. Keep its
                // original delta across a resize and give the new dimensions
                // a fresh loader ticket. Never rebase the bar's finger X.
                if let old = swipe,old.owner != next {
                    if let next,next.follows(old.owner),swipeTarget != nil {
                        swipe = Swipe(owner:next,start:old.start)
                    } else { swipe = nil }
                }
                if let old = pending,old.owner != next {
                    if let next,next.follows(old.owner) {
                        pending = Committed(owner:next,position:old.position,earlierEnd:old.earlierEnd)
                    } else { clearPending() }
                }
            }
            .onChange(of:swipeTarget != nil,initial:true) { _,active in
                guard active,let snapshot,!scrubbing else { swipe = nil; return }
                swipe = Swipe(owner:snapshot,start:Policy.clamped(engine.clock,duration:snapshot.duration))
            }
        }
        .allowsHitTesting(swipeTarget == nil)
        .task(id:shotTicket) { [snapshot = swipe?.owner ?? owner,ticket = shotTicket] in
            await loadShots(for:snapshot,claim:ticket)
        }
        .onChange(of:interaction.active) { _,next in
            if claim != nil,claim != next { clearDrag() }
        }
        .task(id:movement) {
            guard tilt != 0 else { return }
            do { try await Task.sleep(for:.milliseconds(85)) } catch { return }
            if !Task.isCancelled { tilt = 0 }
        }
        .task(id:claim) {
            // An interrupted UIKit pan can lose its final event. Release
            // only the original drag, including its bullet scrub and images.
            guard let expected = claim else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                guard claim == expected,interaction.active == expected,!Task.isCancelled,
                      let drag,let owner else { return }
                if !current(owner) || drag.stale(now:ProcessInfo.processInfo.systemUptime,
                        actual:engine.player.currentTime().seconds,
                        playing:engine.player.timeControlStatus == .playing) {
                    clearDrag()
                    return
                }
            }
        }
        .task(id:pending?.ticket) {
            guard let expected = pending else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
                guard pending?.ticket == expected.ticket,!Task.isCancelled else { return }
                let clock = engine.player.currentTime().seconds
                if !current(expected.owner) || !expected.position.holds(clock:clock,now:ProcessInfo.processInfo.systemUptime,
                      ended:expected.finished(engine.portraitEnd)) { break }
            }
            if pending?.ticket == expected.ticket,!Task.isCancelled { clearPending() }
        }
        .onChange(of:engine.source?.key) { clearDrag(); clearPending(); shots = nil; loadedKey = nil }
        .onChange(of:library.historyScope) { clearDrag(); clearPending(); shots = nil; loadedKey = nil }
        .onDisappear { rendered = nil; clearDrag(); clearPending(); swipe = nil; shots = nil; loadedKey = nil }
    }
}
