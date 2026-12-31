// GPL-3.0 · BiliPai portrait / expanded controls, chapter progress and Videoshot.
import SwiftUI
import AVKit
import UIKit
import Combine
import CoreText
import CoreImage.CIFilterBuiltins

private extension PlayerShots.Frame {
    func crop(_ image:CGImage,aspect:Double?) -> CGImage? {
        guard let rect = sourceRect(sheetWidth:image.width,sheetHeight:image.height,aspect:aspect) else { return nil }
        return image.cropping(to:rect)
    }
}

// SeekPreviewFilmstrip.rememberVideoshotSpriteSheetBitmaps. Keep direct
// and speculative work in separate SwiftUI tasks so switching a preference
// cannot restart the visible sheet. Both cancel with the preview view.
struct ShotSpriteLoader:ViewModifier {
    let engine:Transport
    let plan:PlayerShots.SheetPlan
    @Binding var sheets:[URL:UIImage]
    var delay:Duration = .milliseconds(80)
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("playerShowShots") private var enabled = true
    @AppStorage("coverPreload") private var preload = true
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(PlaybackQualityMode.saverKey) private var saver = 0
    @State private var pressure = false
    @State private var limited = ShotSpriteLoader.resourceLimited

    private struct Request:Equatable {
        let scope:HistoryScope
        let key:String
        let item:ObjectIdentifier
        let output:UUID
        let urls:[URL]
    }
    private struct Neighbours:Equatable {
        let direct:Request
        let urls:[URL]
    }
    private static var resourceLimited:Bool {
        let device = ProcessInfo.processInfo
        return device.isLowPowerModeEnabled || device.thermalState == .serious || device.thermalState == .critical
    }
    private var direct:Request? {
        guard !plan.visible.isEmpty,enabled,phase == .active,library.activeVideo === engine,
              !library.showLogin,!library.privacy.locked,engine.ready,!engine.offline,!engine.live,
              !engine.dlna.active,!engine.controlsLocked,!engine.storySwitching,
              !engine.inPictureInPicture,!engine.requestingPicture,
              let source = engine.source,let item = engine.player.currentItem else { return nil }
        return Request(scope:library.historyScope,key:source.key,item:ObjectIdentifier(item),
                       output:engine.outputRevision,urls:plan.visible)
    }
    private var warmAllowed:Bool {
        !engine.usingProjection && !engine.player.isExternalPlaybackActive && engine.dlna.sessionID == nil &&
        PlayerShots.SheetPlan.canWarm(shots:enabled,preload:preload,privateMode:privateMode,
            saver:saver,power:limited || Self.resourceLimited,pressure:pressure,buffering:engine.buffering || engine.busy)
    }
    private func loadVisible(_ job:Request?) async {
        guard let job,!Task.isCancelled,direct == job else { return }
        guard job.urls.contains(where:{ sheets[$0] == nil }) else { return }
        do { try await Task.sleep(for:delay) } catch { return }
        for url in job.urls where sheets[url] == nil {
            guard !Task.isCancelled,direct == job else { return }
            let image = await CardImages.shared.image(url,pixels:2048)
            guard !Task.isCancelled,direct == job else { return }
            if let image { sheets[url] = image }
        }
    }
    private func cost(_ image:UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return cg.height * cg.bytesPerRow
    }
    private func warm(_ work:Neighbours?) async {
        guard let work,!Task.isCancelled,warmAllowed else { return }
        // Only prime neighbours after scrolling has settled on these
        // visible sheets. A second drag can promote one without reloading.
        do { try await Task.sleep(for:.milliseconds(120)) } catch { return }
        for url in work.urls where sheets[url] == nil {
            guard !Task.isCancelled,direct == work.direct,warmAllowed,
                  sheets.count < PlayerShots.SheetPlan.limit else { return }
            let used = sheets.values.reduce(0) { $0 + cost($1) }
            guard used < PlayerShots.SheetPlan.warmBudget else { return }
            guard let image = await CardImages.shared.image(url,pixels:2048,spriteNeighbour:true) else { continue }
            guard !Task.isCancelled,direct == work.direct,warmAllowed else { return }
            guard PlayerShots.SheetPlan.fits(used:used,next:cost(image)) else { return }
            sheets[url] = image
        }
    }
    func body(content:Content) -> some View {
        let job = direct
        let extras = job != nil && !plan.adjacent.isEmpty && warmAllowed
        let keep = job == nil ? [] : plan.visible + (extras ? plan.adjacent : [])
        let ready = extras && plan.visible.allSatisfy({ sheets[$0] != nil })
        let waiting = ready ? job.map { Neighbours(direct:$0,urls:plan.adjacent) } : nil
        content
            .onChange(of:keep,initial:true) { _,urls in
                if sheets.keys.contains(where:{ !urls.contains($0) }) {
                    sheets = sheets.filter { urls.contains($0.key) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                pressure = true
            }
            .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange)) { _ in
                limited = Self.resourceLimited
            }
            .onReceive(NotificationCenter.default.publisher(for:ProcessInfo.thermalStateDidChangeNotification)) { _ in
                limited = Self.resourceLimited
            }
            .task(id:job) { await loadVisible(job) }
            .task(id:waiting,priority:.utility) { await warm(waiting) }
            .onDisappear { sheets.removeAll() }
    }
}

private struct ShotGlobalTrack:View {
    let track:PlayerShots.GlobalTrack
    let colors:[String:String]
    var body:some View {
        Canvas { context,size in
            let w = Double(size.width),h = Double(size.height)
            guard w > 0,h > 0 else { return }
            func span(_ start:Double,_ end:Double,_ tint:Color) {
                guard end > start else { return }
                let box = CGRect(x:w*start,y:0,width:w*(end-start),height:h)
                context.fill(Path(box),with:.color(tint))
            }
            span(0,1,.white.opacity(0.24))
            span(0,track.buffered,.white.opacity(0.42))
            span(0,track.target,.accentColor)
            for segment in track.segments {
                span(segment.start,segment.end,SponsorMarkerPaint.color(segment.category,colors))
            }
            if let loop = track.loop {
                span(loop.lowerBound,loop.upperBound,Color(pai:0x4FC3F7).opacity(0.9))
            }
            for mark in track.marks {
                let tick = CGRect(x:w*mark-0.75,y:0,width:1.5,height:h)
                context.fill(Path(tick),with:.color(.black.opacity(0.55)))
            }
            if let origin = track.originX(width:w) {
                let pin = CGRect(x:origin-1,y:0,width:2,height:h)
                context.fill(Path(roundedRect:pin,cornerRadius:1),with:.color(.white))
            }
        }.frame(height:3)
    }
}

private struct ShotRuler:View {
    let target,duration,unit,step:Double
    var body:some View {
        Canvas { context,size in
            let h = Double(size.height),baseline = h-6
            for tick in PlayerShots.ruler(target:target,duration:duration,width:size.width,unit:unit,step:step) {
                var line = Path()
                line.move(to:CGPoint(x:tick.x,y:baseline-h*(tick.major ? 0.34 : 0.18)))
                line.addLine(to:CGPoint(x:tick.x,y:baseline))
                context.stroke(line,with:.color(.white.opacity(tick.major ? 0.68 : 0.28)),
                               style:StrokeStyle(lineWidth:tick.major ? 1.5 : 1,lineCap:.round))
                if let seconds = tick.labelSecond {
                    let text = Text(verbatim:Format.clock(seconds))
                        .font(.system(size:10,weight:.medium,design:.monospaced))
                        .foregroundColor(.white.opacity(0.62))
                    context.draw(text,at:CGPoint(x:tick.x,y:6),anchor:.top)
                }
            }
        }
    }
}

private struct ShotFilmstrip: View {
    let engine:Transport
    let shots: PlayerShots?
    let duration,target,width,maxHeight: Double
    let aspect:Double?
    @State private var sheets: [URL:UIImage] = [:]

    var body:some View {
        let tiles = shots?.tiles(at:target,width:width,videoAspect:aspect) ?? []
        let dimensions = shots?.dimensions(width,videoAspect:aspect) ?? PlayerShots.dimensions(width,videoAspect:aspect)
        let h = min(maxHeight,dimensions.height)
        let center = width / 2
        let ordered = tiles.sorted { lhs,rhs in
            let left = lhs.left + lhs.width / 2 - center
            let right = rhs.left + rhs.width / 2 - center
            return abs(left) < abs(right)
        }
        let plan = PlayerShots.SheetPlan(ordered.map(\.frame))
        let fade = min(24,width*0.16)
        ZStack(alignment:.topLeading) {
            Color(pai:0x0B0B0F).opacity(0.9)
            if plan.visible.contains(where:{ sheets[$0]?.cgImage != nil }) {
                ForEach(tiles) { tile in
                    ZStack(alignment:.leading) {
                        Color(pai:0x1C1C23)
                        if let page = sheets[tile.frame.url]?.cgImage,let cell = tile.frame.crop(page,aspect:aspect) {
                            Image(decorative:cell,scale:1).resizable().scaledToFill()
                                .frame(width:dimensions.width,height:h).clipped()
                        }
                        Color.black.opacity(0.28).frame(width:0.75)
                    }
                    .frame(width:tile.width,height:h,alignment:.leading)
                    .clipped().offset(x:tile.left)
                }
            } else {
                ShotRuler(target:target,duration:duration,unit:dimensions.width,
                          step:shots?.sampleStep ?? PlayerShots.fallbackStep(duration:duration))
            }
            LinearGradient(colors:[.black.opacity(0.42),.clear],
                           startPoint:.leading,endPoint:.trailing)
                .frame(width:fade)
            LinearGradient(colors:[.clear,.black.opacity(0.42)],
                           startPoint:.leading,endPoint:.trailing)
                .frame(width:fade).offset(x:width-fade)
            Color.black.opacity(0.55).frame(width:3.5,height:h).offset(x:center-1.75)
            Color.white.frame(width:2,height:h).offset(x:center-1)
        }
        .frame(width:width,height:h)
        .clipped()
        .modifier(ShotSpriteLoader(engine:engine,plan:plan,sheets:$sheets,delay:.milliseconds(70)))
    }
}

// The whole card is passive. The original gesture view keeps the drag
// until release, including a slide back out of fine mode or cancellation.
private struct ShotPrecisionPreview:View {
    let engine:Transport
    let drag:TimelineDrag
    let layout:PlayerShots.Layout
    let request:PlayerShots.Owner?
    let shots:PlayerShots?
    let chapters:[Chapter]

    private var pill:some View {
        let delta = Int(exactly:(drag.time-engine.surfaceClock).rounded(.towardZero)) ?? 0
        let hint = drag.hint(allowFine:true,showGuide:false)
        return HStack(spacing:6) {
            Text(Format.clock(Int(drag.time))).font(.system(size:13,weight:.semibold))
            if delta != 0 {
                Text(verbatim:"\(delta > 0 ? "+" : "")\(delta) 秒").foregroundStyle(.white.opacity(0.72))
            }
            if let hint {
                Text(verbatim:"· " + hint).foregroundStyle(Color.accentColor)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .font(.system(size:11,weight:.medium)).monospacedDigit()
        .padding(.horizontal,12).frame(height:28)
        .background(Color(pai:0x141418).opacity(0.73),in:Capsule())
        .overlay {
            Capsule().stroke(hint == nil ? Color.white.opacity(0.16) : Color.accentColor.opacity(0.55),lineWidth:0.5)
        }
    }
    var body:some View {
        let duration = engine.surfaceDuration
        let sponsors = SponsorBlockSegments.tracks(engine.sponsorTracks,duration:duration,behaviors:engine.sponsorBehaviors)
        let track = PlayerShots.GlobalTrack(duration:duration,target:drag.time,buffered:engine.surfaceBuffered,
            origin:drag.origin,chapters:chapters,sponsors:sponsors,loop:engine.abLoop)
        let marker = SponsorSeekPreview.marker(at:drag.time,duration:duration,rows:engine.sponsorTracks)
        let title = marker.map(SponsorSeekPreview.label) ?? PortraitProgressPolicy.previewChapter(chapters,at:drag.time)
        VStack(spacing:0) {
            if marker != nil || !chapters.isEmpty {
                Text(verbatim:title ?? "").font(.system(size:11,weight:.medium))
                    .foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                    .padding(.horizontal,24).frame(height:18)
            }
            pill.padding(.bottom,7)
            VStack(spacing:0) {
                if let track { ShotGlobalTrack(track:track,colors:engine.sponsorColors) }
                ShotFilmstrip(engine:engine,shots:shots,duration:duration,target:drag.time,width:layout.width,
                              maxHeight:layout.height,aspect:engine.videoPresentationAspect)
                    .id(request)
            }
            .clipShape(.rect(cornerRadius:4))
        }
        .frame(width:layout.width)
        .background(CaptionRegionProbe(.film))
        .padding(.bottom,6)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

private struct ShotTile: View {
    let engine:Transport
    let frame: PlayerShots.Frame
    let aspect: Double?
    let layout:PlayerShots.Layout
    @State private var sheets:[URL:UIImage] = [:]
    private var tile: CGImage? {
        guard let image = sheets[frame.url]?.cgImage else { return nil }
        return frame.crop(image,aspect:aspect)
    }
    var body: some View {
        Group {
            if let tile {
                Image(decorative:tile,scale:1).resizable().scaledToFit()
                    .frame(width:layout.width,height:layout.height)
                    .clipShape(.rect(cornerRadius:8))
            } else { Color.clear.frame(width:0,height:0) }
        }
        .modifier(ShotSpriteLoader(engine:engine,plan:PlayerShots.SheetPlan([frame]),sheets:$sheets))
    }
}

// DanmakuManager.prepareForSeekScrub / cancelSeekScrub. Keep the original
// transport with the token so an outgoing view never ends a replacement.
@MainActor final class TimelineBulletScrub {
    private weak var owner:Transport?
    private let token:UUID
    init(_ engine:Transport) {
        owner = engine
        token = engine.beginBulletScrub()
    }
    func accepts(_ engine:Transport) -> Bool { owner === engine && engine.ownsBulletScrub(token) }
    func end() {
        let previous = owner
        owner = nil
        previous?.endBulletScrub(token)
    }
}

private struct PlayerTimeline: View {
    private typealias Viewport = PlayerSurfacePolicy.TimelineViewport
    let engine: Transport
    @Binding var drag: TimelineDrag?
    @Binding var dragOwner:UUID?
    @Binding var previewTilt:Double
    @Binding var offerFine: Bool
    @Binding var hover:Double?
    @AppStorage("playerFineScrub") private var fine = true
    @AppStorage("playerRelativeDrag") private var relative = false
    @AppStorage("playerSnap") private var snap = true
    @AppStorage(OfficialVibration.master) private var haptics = true
    @State private var pulse = TimelinePulse()
    @State private var impact = UIImpactFeedbackGenerator(style:.light)
    let visible: Bool
    let coveredByFilm:Bool
    let viewport:CGRect
    let covered:Bool
    let finished: () -> Void
    let onFineGuide: () -> Void
    @AppStorage("chapterPosition") private var position = 1
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var displayScale
    @GestureState private var dragging = false
    private struct Target:Equatable {
        let engine:ObjectIdentifier
        let key:String?
        let session:UUID?
        let local:Bool
        let item:ObjectIdentifier?
        let revision:UInt?
        let output:UUID
        let fullscreen:Bool
    }
    private struct Contact {
        let id = UUID()
        let target:Target
        let layout:Viewport
        let began:Date
        let point:CGPoint
        func matches(_ event:DragGesture.Value) -> Bool {
            event.startLocation == point && event.time >= began
        }
    }
    @State private var contact:Contact?
    @State private var scrub:TimelineBulletScrub?
    @State private var movedAt:TimeInterval = 0
    private var remote:Bool { engine.dlna.active }
    private var target:Target {
        let local = !remote && engine.dlna.sessionID == nil && !engine.usingProjection && !engine.player.isExternalPlaybackActive
        return Target(engine:ObjectIdentifier(engine),key:engine.source?.key,session:engine.dlna.sessionID,local:local,
            item:local ? engine.player.currentItem.map { ObjectIdentifier($0) } : nil,
            revision:local ? engine.seekRevision : nil,output:engine.outputRevision,
            fullscreen:engine.inFullScreen)
    }
    private func clear(_ id:UUID?,lift:Bool) {
        guard let id,contact?.id == id else { return }
        scrub?.end()
        scrub = nil
        pulse = TimelinePulse()
        if dragOwner == id {
            drag = nil
            hover = nil
            previewTilt = 0
            dragOwner = nil
        }
        // Keep the contact latched after cancellation. The same finger
        // cannot start seeking again when a new item appears underneath it.
        if lift { contact = nil }
    }
    private func valid(_ touch:Contact,layout:Viewport?,event:DragGesture.Value) -> Bool {
        contact?.id == touch.id && dragOwner == touch.id && drag != nil && touch.target == target &&
            touch.layout.accepts(layout,duration:engine.surfaceDuration) &&
            event.location.x.isFinite && event.location.y.isFinite && event.translation.height.isFinite &&
            canAdjust && (scrub?.accepts(engine) ?? true)
    }
    private var canAdjust:Bool {
        !covered && phase == .active && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.controlsLocked && !engine.storySwitching && engine.storyPrompt == nil &&
            PlayerSurfacePolicy.canAdjustTimeline(visible:visible,ready:engine.surfaceSeekable,duration:engine.surfaceDuration)
    }
    private var total: Double { max(1,engine.surfaceDuration) }
    private var time: Double { drag?.time ?? (remote ? nil : engine.dragPreview) ?? engine.surfaceClock }
    private var chapters: [Chapter] { remote || position == 0 ? [] : engine.chapters }
    private var markers: [SponsorSegment] {
        guard !remote else { return [] }
        return SponsorBlockSegments.tracks(engine.sponsorTracks,duration:total,behaviors:engine.sponsorBehaviors)
    }

    var body: some View {
        let fill = Color.accentColor
        let colors = engine.sponsorColors
        let buffer = engine.surfaceBuffered
        let heat = visible && !remote ? engine.heat : nil
        let adjustable = canAdjust
        let session = engine.dlna.sessionID
        let key = engine.source?.key
        let source = target
        GeometryReader { geo in
            let width = max(1,geo.size.width)
            let layout = Viewport(window:viewport,rail:geo.frame(in:.global),scale:displayScale,
                                  duration:engine.surfaceDuration)
            let bar = visible ? (dragging ? 7.0 : 4.0) : 2.0
            Canvas { context, size in
                let mid = size.height / 2
                func x(_ value:Double) -> Double { width * min(1,max(0,value / total)) }
                func line(_ start:Double,_ end:Double,_ color:Color) {
                    guard end > start else { return }
                    let box = CGRect(x:start,y:mid-bar/2,width:end-start,height:bar)
                    context.fill(Path(roundedRect:box,cornerRadius:bar/2),with:.color(color))
                }
                if let heat {
                    let samples = heat.trace(width:width,duration:total)
                    let baseline = mid-bar/2
                    var area = Path()
                    area.move(to:CGPoint(x:0,y:baseline))
                    for sample in samples {
                        let start = x(sample.position)
                        let top = max(0,baseline - 11*sample.intensity)
                        area.addLine(to:CGPoint(x:start,y:top))
                        if sample.hot {
                            let span = max(1,x(sample.position+Double(heat.step))-start)
                            let mark = CGRect(x:start,y:top,width:min(span,width-start),height:baseline-top)
                            context.fill(Path(mark),with:.color(.orange.opacity(0.6)))
                        }
                    }
                    area.addLine(to:CGPoint(x:width,y:baseline))
                    area.closeSubpath()
                    context.fill(area,with:.color(.white.opacity(0.36)))
                }
                line(0,width,.white.opacity(0.24))
                line(0,x(buffer),.white.opacity(0.32))
                line(0,x(time),fill)
                for chapter in chapters where chapter.start > 0 {
                    let cut = x(chapter.start)
                    line(cut - 1,cut + 1,.black.opacity(0.8))
                }
                for segment in markers {
                    let color = SponsorMarkerPaint.color(segment.category,colors)
                    let a = x(segment.start)
                    line(a,min(width,max(a + 2,x(segment.end))),color)
                }
                if !remote {
                    LoopTrack(engine.abLoop,duration:engine.surfaceDuration).paint(&context,width:width,mid:mid,thickness:bar,thin:!visible)
                }
                if visible {
                    let r = dragging ? 8.0 : 5.0
                    let knob = CGRect(x:x(time)-r,y:mid-r,width:2*r,height:2*r)
                    context.fill(Path(ellipseIn:knob),with:.color(.white))
                }
            }
            .opacity(coveredByFilm ? 0 : 1)
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace:.local) { event in
                switch event {
                case .active(let point):
                    guard visible,canAdjust,layout != nil,!remote,key == engine.source?.key else { hover = nil; return }
                    hover = FrameAnnotationPolicy.hover(pointer:true,
                        scrubbing:dragging || drag != nil || engine.dragPreview != nil || contact != nil,
                        x:point.x,width:width,duration:engine.surfaceDuration)
                case .ended: hover = nil
                @unknown default: hover = nil
                }
            }
            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.local)
                .updating($dragging) { _,state,_ in state = true }
                .onChanged { event in
                    if contact == nil {
                        guard canAdjust,key != nil,source == target,let layout,
                              let preview = TimelineDrag(origin:engine.surfaceClock,x:event.startLocation.x,width:width,
                                                         duration:engine.surfaceDuration,relative:relative) else { return }
                        let touch = Contact(target:source,layout:layout,began:event.time,point:event.startLocation)
                        contact = touch
                        dragOwner = touch.id
                        pulse = TimelinePulse()
                        drag = preview
                    }
                    guard let contact,contact.matches(event) else { return }
                    guard valid(contact,layout:layout,event:event) else { clear(contact.id,lift:false); return }
                    hover = nil
                    // A zero-distance tap, hover, remote TV seek or a VoiceOver
                    // adjustment must not put local danmaku into scrub mode.
                    if source.local,scrub == nil,event.translation != .zero {
                        scrub = TimelineBulletScrub(engine)
                    }
                    movedAt = ProcessInfo.processInfo.systemUptime
                    drag?.update(x:event.location.x,up:-event.translation.height,allowFine:fine,snap:snap && !remote,chapters:chapters,peaks:remote ? [] : engine.highlights)
                    if source.local {
                        previewTilt = PortraitProgressPolicy.tilt(velocity:event.velocity.width) * (drag?.fine == true ? 0.5 : 1)
                        if haptics,let current = drag,
                           let strength = pulse.update(target:current.time,fine:current.fine,
                               snap:current.cancelled || current.chapter != nil,now:movedAt) {
                            impact.impactOccurred(intensity:strength)
                        }
                    }
                    if fine, let current = drag, !current.fine, current.chapter == nil { onFineGuide() }
                }
                .onEnded { event in
                    guard let contact,contact.matches(event) else { return }
                    defer { clear(contact.id,lift:true) }
                    guard valid(contact,layout:layout,event:event) else { return }
                    drag?.update(x:event.location.x,up:-event.translation.height,allowFine:fine,snap:snap && !remote,chapters:chapters,peaks:remote ? [] : engine.highlights)
                    if let position = drag?.commit,scrub?.accepts(engine) ?? true {
                        engine.surfaceSeek(position,session:contact.target.session)
                        if !fine,drag?.shouldOfferFineScrubbingOnRelease == true { offerFine = true }
                    }
                    finished()
                })
            .onChange(of:layout) { previous,current in
                if let contact,!contact.layout.accepts(current,duration:engine.surfaceDuration) {
                    // Retire the preview and danmaku scrub immediately. A
                    // resize back to the original width cannot revive it.
                    clear(contact.id,lift:false)
                }
                if visible,hover != nil,previous?.accepts(current,duration:engine.surfaceDuration) != true {
                    hover = nil
                }
            }
        }
        .onChange(of:dragging) {
            if !dragging { clear(contact?.id,lift:true) }
        }
        .task(id:movedAt) {
            guard let id = contact?.id,id == dragOwner,previewTilt != 0 else { return }
            do { try await Task.sleep(for:.milliseconds(85)) } catch { return }
            if !Task.isCancelled,id == dragOwner { previewTilt = 0 }
        }
        .onChange(of:drag == nil ? nil : engine.surfaceClock) { _,actual in
            guard !remote,let actual,let preview = drag,let contact,dragOwner == contact.id,contact.target == source,
                  PlaybackSeekPolicy.staleDrag(last:movedAt,now:ProcessInfo.processInfo.systemUptime,
                      actual:actual,slider:preview.time,playing:engine.surfacePlaying && !engine.surfaceBuffering)
            else { return }
            clear(contact.id,lift:false)
        }
        // Invalidate the preview, but keep the initial target until lift.
        // A finger still down during disconnect must never seek the phone.
        .onChange(of:source) { _,next in
            if let contact,contact.target != next { clear(contact.id,lift:false) }
        }
        .onChange(of:dragOwner) { _,owner in
            if let contact,contact.id != owner { clear(contact.id,lift:false) }
        }
        .onChange(of:adjustable) { if !adjustable { clear(contact?.id,lift:false); hover = nil } }
        .onChange(of:engine.dragPreview != nil) { if engine.dragPreview != nil { hover = nil } }
        .onDisappear { clear(contact?.id,lift:true); if dragOwner == nil { hover = nil } }
        .frame(height:visible ? 30 : 2)
        .allowsHitTesting(adjustable)
        .disabled(!adjustable)
        .accessibilityElement()
        .accessibilityLabel(remote ? "电视播放进度" : "播放进度")
        .accessibilityValue(Text(Format.clock(Int(time)) + " / " + Format.clock(Int(total)) + (remote ? "" : LoopTrack.voice(engine.abLoop))))
        .accessibilityAdjustableAction { direction in
            guard canAdjust,source == target,session == engine.dlna.sessionID,key == engine.source?.key else { return }
            engine.surfaceSeek(time + (direction == .increment ? 10 : -10),session:session)
            finished()
        }
        .accessibilityHidden(!adjustable)
    }
}

private struct PlayerHeaderStatus:View {
    @State private var monitoring = false
    var body:some View {
        TimelineView(.periodic(from:.now,by:15)) { tick in
            let battery = monitoring ? UIDevice.current.batteryLevel : -1
            HStack(spacing:5) {
                Text(tick.date,format:.dateTime.hour().minute())
                if battery >= 0,battery <= 1 {
                    Text("\(Int((battery*100).rounded()))%").accessibilityLabel("电量 \(Int((battery*100).rounded()))%")
                }
            }.font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(width:88)
        .onAppear {
            if !monitoring { PlayerBatteryMonitor.monitorBattery(true); monitoring = true }
        }
        .onDisappear {
            if monitoring { PlayerBatteryMonitor.monitorBattery(false); monitoring = false }
        }
    }
}

// VideoPlayerMenuEntries / NearbyHandoffHost. Opening the picker does not
// authorize a transfer, enable discovery or change local playback.
@MainActor enum PlayerNearbyUI {
    static let icon = "iphone.radiowaves.left.and.right"
    static var count:Int {
        let session = NearbySession.shared
        return session.enabled ? session.online.count : 0
    }
    static var title:String { count > 0 ? "设备接力 · \(count) 台在线" : "设备接力" }
    static func available(_ engine:Transport,key:String?,library:Library) -> Bool {
        guard let key,engine.source?.key == key,engine.ready,!engine.busy,engine.error == nil,
              !engine.offline,!engine.usingProjection,!engine.player.isExternalPlaybackActive,
              !engine.controlsLocked,!engine.inPictureInPicture,!engine.requestingPicture,
              !engine.dlna.active,!engine.dlna.busy,!engine.storySwitching,engine.storyPrompt == nil,
              library.ready,!library.privacy.locked,!library.showLogin,
              !UserDefaults.standard.bool(forKey:"privateMode") else { return false }
        return engine.audioOnly ? library.listener === engine && library.activeVideo == nil &&
            !library.listeningOffline : library.activeVideo === engine
    }
}

struct PlayerHeaderActions {
    let reactions:VideoResponseState?
    let logged,busy,comments:Bool
    let share:(() -> Void)?
    let capture:(() -> Void)?
    let perform:(PlayerHeaderItem) -> Void
    let openChapters:() -> Void
    let openUploads:((Int) -> Void)?
    let followOwner:((Int,Bool?) -> Void)?
    let enhance:() -> Void
    let choose:(FullscreenMenu.Item) -> Void
    let playerExtension:(BpxPlayerActions,BpxPlayerActions.Choice) -> Void
    let configure:(Bool) -> Void
}

private struct MirrorMenu:View {
    let engine:Transport
    var body:some View {
        if engine.permitsFlip,let key = engine.source?.key {
            let flip = engine.videoFlip
            Menu {
                Button { engine.flipVideo(horizontal:true,for:key) } label: {
                    Label("水平翻转",systemImage:flip.horizontal ? "checkmark" : "arrow.left.and.right")
                }
                Button { engine.flipVideo(horizontal:false,for:key) } label: {
                    Label("垂直翻转",systemImage:flip.vertical ? "checkmark" : "arrow.up.and.down")
                }
                if flip.enabled || PlayerZoom.zoomed(engine.zoomScale) {
                    Button { engine.restoreVideoFrame(for:key) } label: {
                        Label("还原翻转与缩放",systemImage:"arrow.counterclockwise")
                    }
                }
            } label: { Label("画面翻转",systemImage:"arrow.left.and.right") }
            .disabled(!engine.ready || engine.busy || engine.controlsLocked)
        }
    }
}

private struct SurfaceQualityMenu:View {
    let engine:Transport
    let named:Bool
    let reveal:() -> Void
    @MainActor static func available(_ engine:Transport) -> Bool {
        !engine.qualityMenu.isEmpty && !engine.dlna.active && !engine.dlna.busy
    }
    var body:some View {
        if Self.available(engine) {
            let source = engine.source?.key
            let session = engine.dlna.sessionID
            let title = engine.qualityControlTitle
            let pair = engine.logPair
            Menu {
                if let pending = engine.pendingTier {
                    Button {
                        guard source == engine.source?.key,session == engine.dlna.sessionID,
                              !named || engine.inFullScreen else { return }
                        engine.stopFetchingTier(pending.id)
                        reveal()
                    } label: { Label("取消获取画质",systemImage:"xmark.circle") }
                }
                ForEach(engine.qualityMenu) { row in
                    Button {
                        guard source != nil,source == engine.source?.key,Self.available(engine),
                              session == engine.dlna.sessionID,!named || engine.inFullScreen else { return }
                        engine.selectQuality(row,pair:pair)
                        reveal()
                    } label: {
                        if engine.qualitySelected(row) { Label(engine.qualityActionTitle(row),systemImage:"checkmark") }
                        else { Text(engine.qualityActionTitle(row)) }
                    }.disabled(!row.selectable)
                }
            } label: {
                if named { Label("选择清晰度 · " + title,systemImage:"display") }
                else {
                    Text(title).font(.caption.bold()).lineLimit(1)
                        .minimumScaleFactor(0.7).frame(maxWidth:86,minHeight:34)
                }
            }.accessibilityLabel("选择清晰度").accessibilityValue(Text(title))
        }
    }
}

// VideoPlayerOverlay paints the scrims independently of the measured
// hit targets. They must not enlarge the subtitle or danmaku exclusion zone.
private struct PlayerOverlayFades:View {
    let metrics:PlayerOverlayMetrics
    let full:Bool
    private var upper:Gradient {
        if full { return Gradient(colors:[.black.opacity(0.75),.black.opacity(0.10),.clear]) }
        return Gradient(stops:[.init(color:.clear,location:0),
                               .init(color:.black.opacity(0.52),location:0.20),
                               .init(color:.clear,location:1)])
    }
    var body:some View {
        ZStack {
            LinearGradient(gradient:upper,startPoint:.top,endPoint:.bottom)
                .frame(height:CGFloat(metrics.top)).frame(maxHeight:.infinity,alignment:.top)
            LinearGradient(colors:[.clear,.black.opacity(0.10),.black.opacity(0.90)],
                           startPoint:.top,endPoint:.bottom)
                .frame(height:CGFloat(metrics.bottom)).frame(maxHeight:.infinity,alignment:.bottom)
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

// TopControlBar. Only a visible overflowing line owns a moving timeline.
private struct FullPlayerTitleLine:View {
    let title:String
    let visible:Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityVoiceOverEnabled) private var voice
    @Environment(\.layoutDirection) private var direction
    @AppStorage("reduceMotion") private var steady = false
    @State private var natural:CGFloat = 0
    @State private var available:CGFloat = 0
    private var moving:Bool {
        visible && !reduce && !steady && !voice && direction == .leftToRight &&
            available > 36 && natural > available+1 && natural < 16384 && title.utf8.count <= 2048
    }
    var body:some View {
        Text(title).lineLimit(1).truncationMode(.tail)
            .frame(maxWidth:.infinity,alignment:.leading)
            .opacity(moving ? 0 : 1)
            .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { available = $0 }
            .background(alignment:.leading) {
                if visible,!steady,!reduce,!voice,title.utf8.count <= 2048 {
                    Text(title).lineLimit(1).fixedSize().hidden().accessibilityHidden(true)
                        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { natural = $0 }
                }
            }
            .overlay(alignment:.leading) {
                if moving {
                    ScrollingPlayerTitle(title:title,width:natural)
                        .id(natural).accessibilityHidden(true)
                }
            }
            .clipped().font(.subheadline.weight(.medium))
            .accessibilityElement(children:.ignore).accessibilityLabel(Text(title))
            .allowsHitTesting(false)
    }
}

private struct ScrollingPlayerTitle:View {
    let title:String
    let width:CGFloat
    @State private var began = Date.now
    var body:some View {
        TimelineView(.animation(minimumInterval:1.0/30.0)) { tick in
            let dx = PlayerOverlayMetrics.titleTravel(elapsed:tick.date.timeIntervalSince(began),textWidth:Double(width))
            HStack(spacing:30) {
                Text(title)
                Text(title)
            }.lineLimit(1).fixedSize().offset(x:-CGFloat(dx))
        }.fixedSize()
    }
}

// Match the media key and account generation on both sides of every await.
// The inline counter is already suspended during fullscreen (PlaybackCounts).
private struct FullPlayerHeading:View {
    let engine:Transport
    let item:Media
    let active,landscape:Bool
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("showOnlineCount") private var enabled = false
    private var request:WatchingSession.Visit? {
        engine.audienceVisit(item,active:enabled && active && landscape && !type.isAccessibilitySize &&
            engine.inFullScreen && !engine.sponsorMuted)
    }
    var body:some View {
        let name = engine.sponsorMuted ? "片段静音" : item.title
        VStack(alignment:.leading,spacing:1) {
            FullPlayerTitleLine(title:name,visible:active && !library.privacy.locked)
                .id(name)
            if let text = engine.audienceText(request) {
                Label(text,systemImage:"eye").font(.caption2.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.white.opacity(0.92))
                    .accessibilityIdentifier("pai-full-viewers")
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .frame(height:40)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .modifier(WatchingVisibility(engine:engine,request:request))
        .allowsHitTesting(false)
    }
}

// TopControlBar.LandscapeTopBarAuthorCluster. Only the visible buttons
// intercept touches. Offline playback keeps the non-network badge.
private struct FullPlayerAuthor:View {
    let item:Media
    let engine:Transport
    let actions:PlayerHeaderActions
    let reveal:() -> Void
    @Environment(Library.self) private var library
    private func badge(_ name:String) -> some View {
        HStack(spacing:6) {
            if !engine.offline,let face = CreatorAppearance.image(item.avatar) {
                Cover(face.absoluteString,symbol:"person.fill").frame(width:26,height:26).clipShape(.circle)
            } else {
                Image(systemName:"person.crop.circle.fill").font(.system(size:24)).frame(width:26,height:26)
            }
            Text(name).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth:120,alignment:.leading)
        }.frame(minHeight:44).contentShape(Rectangle())
    }
    var body:some View {
        let name = item.name.trimmed
        if item.kind == .video,item.episode == 0,!name.isEmpty,!library.privacy.locked,
           library.activeVideo === engine,engine.source?.key == item.key {
            HStack(spacing:6) {
                if let open = actions.openUploads,item.mid > 0 {
                    Button { reveal(); open(item.mid) } label: { badge(name) }
                        .accessibilityLabel("查看 " + name + " 的投稿")
                        .accessibilityIdentifier("pai-landscape-owner")
                } else {
                    badge(name).accessibilityElement(children:.ignore).accessibilityLabel(Text("UP 主 "+name))
                        .accessibilityIdentifier("pai-landscape-owner").allowsHitTesting(false)
                }
                if let follow = actions.followOwner {
                    let state = actions.reactions?.follows
                    Button {
                        reveal()
                        follow(item.mid,state)
                    } label: {
                        Text(state == true ? "已关注" : "关注")
                            .font(.caption.bold()).lineLimit(1).padding(.horizontal,10).frame(height:28)
                            .background(state == true ? Color.white.opacity(0.16) : Color.accentColor,in:Capsule())
                            .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                    }
                    .disabled(actions.busy)
                    .accessibilityLabel((state == true ? "取消关注" : "关注") + name)
                    .accessibilityIdentifier("pai-landscape-owner-follow")
                }
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal:true,vertical:false)
            .padding(.horizontal,8)
            .background(.black.opacity(0.50),in:Capsule())
            .allowsHitTesting(actions.openUploads != nil || actions.followOwner != nil)
        }
    }
}

private struct NearbyOrderMenu:View {
    let engine:Transport
    let order:NearbyVideoOrder
    @Environment(\.scenePhase) private var phase
    var body:some View {
        let selected = engine.playbackCompletion
        let shuffled = order.shuffled
        Menu {
            Button {
                guard phase == .active,engine.nearbyVideoOrder == order else { return }
                engine.chooseNearbyShuffle()
            } label: {
                Label("随机播放",systemImage:shuffled ? "checkmark" : "shuffle")
            }.disabled(shuffled)
            ForEach(CompletionChoice.displayOrder,id:\.rawValue) { value in
                let active = !shuffled && selected == value
                Button {
                    guard phase == .active,engine.nearbyVideoOrder == order else { return }
                    engine.chooseCompletion(value)
                } label: {
                    Label(value.title,systemImage:active ? "checkmark" : value.symbol)
                }.disabled(active)
            }
        } label: {
            Label("本次接力 · " + (shuffled ? "随机" : selected.compact),
                  systemImage:shuffled ? "shuffle" : selected.symbol)
        }.accessibilityLabel("本次接力播放顺序")
            .accessibilityValue(shuffled ? "随机播放" : selected.title)
            .accessibilityHint("只修改当前接力列表，不影响其他视频")
            .accessibilityIdentifier("pai-nearby-playback-order")
    }
}

private struct FullPlayerHeader:View {
    @AppStorage(VideoNoteEntry.key) private var showVideoNotes = true
    let engine:Transport
    let item:Media
    let size:CGSize
    let hasPanel,mini,preferPicture,showing,metadataVisible:Bool
    @AppStorage(RelatedVisibility.key) private var relatedEnabled = true
    let ordered:FullscreenMenu.Layout
    let actions:PlayerHeaderActions
    let backLabel:String
    let exit,reveal,captions:() -> Void
    let nearby:() -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(Library.self) private var library
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("danmaku") private var bullets = true
    var options = PlayerHeaderOptions()
    var counts = FullscreenActionCountOptions()

    private var positionURL:URL? {
        guard !engine.offline,engine.ready,engine.source?.key == item.key else { return nil }
        return PlayerHeaderItem.positionURL(item,parts:engine.parts,second:engine.surfaceClock)
    }
    private var layout:PlayerHeaderItem.Layout {
        var items:Set<PlayerHeaderItem> = [.home,.sponsor,.style,.bullets,.cast]
        if item.link != nil { items.insert(.share) }
        if actions.comments { items.insert(.comment) }
        if hasPanel { items.insert(.related) }
        if mini { items.insert(.pip) }
        if item.kind == .video && engine.ready {
            items.formUnion([.audio,.summary])
            if item.aid > 0,item.episode == 0 {
                items.formUnion([.like,.dislike,.coin,.favorite])
                if item.cid > 0,item.episodeHidesBullets != true { items.insert(.send) }
            }
        }
        if positionURL != nil || canOfferNearby { items.insert(.handoff) }
        if engine.dlna.active {
            items.subtract([.audio,.sponsor,.pip,.send,.bullets,.style,.related])
        }
        // Preserve room for the title and count. Existing overflow actions
        // stay accessible from the same More menu.
        let reserve:CGFloat = size.width > size.height && size.width >= 520 && !engine.dlna.active ? 80 : 0
        return PlayerHeaderItem.layout(width:Double(size.width-reserve),portrait:size.height >= size.width,
            offline:engine.offline,ugc:item.episode == 0,available:items,visible:options.visible,
            preferred:ordered.preferred)
    }
    private var canOfferNearby:Bool {
        !privateMode && PlayerNearbyUI.available(engine,key:item.key,library:library)
    }
    private func label(_ slot:PlayerHeaderItem) -> (String,String) {
        switch slot {
        case .like where actions.reactions?.liked == true: return ("取消点赞","hand.thumbsup.fill")
        case .dislike where actions.reactions?.disliked == true: return ("取消点踩","hand.thumbsdown.fill")
        case .coin where (actions.reactions?.coins ?? 0) > 0: return ("已投币","centsign.circle.fill")
        case .favorite where actions.reactions?.favorite == true: return ("管理收藏","star.fill")
        case .pip: return (preferPicture ? "桌面画中画" : "应用内小窗","pip.enter")
        case .comment: return ("全屏评论","text.bubble")
        case .related where engine.externalDrawerSession != nil: return (engine.externalDrawerTitle,"list.bullet.rectangle")
        case .related where !engine.canShowDrawer: return ("章节","list.bullet.rectangle")
        case .related where !relatedEnabled: return ("章节和待播队列","list.bullet.rectangle")
        case .bullets: return bullets ? ("关闭弹幕","text.bubble.fill") : ("开启弹幕","text.bubble")
        default: return slot.presentation
        }
    }
    private func disabled(_ slot:PlayerHeaderItem) -> Bool {
        switch slot {
        case .like: return actions.busy || (actions.logged && actions.reactions?.liked == nil)
        case .dislike: return actions.busy || (actions.logged && actions.reactions?.disliked == nil)
        case .coin,.favorite: return actions.busy
        default: return false
        }
    }
    @ViewBuilder private func control(_ slot:PlayerHeaderItem) -> some View {
        let (title,icon) = label(slot)
        if slot == .share,let share = actions.share {
            Button { reveal(); share() } label: { Label(title,systemImage:icon) }
                .accessibilityLabel(title)
                .accessibilityIdentifier("pai-fullscreen-share")
        } else if slot == .handoff {
            if canOfferNearby {
                if let url = positionURL {
                    Menu {
                        Button("打开设备接力",systemImage:icon,action:nearby)
                        ShareLink(item:url) { Label("分享播放进度",systemImage:"link") }
                    } label: {
                        Label(PlayerNearbyUI.title,systemImage:icon)
                    }
                    .menuOrder(.fixed)
                    .accessibilityLabel(PlayerNearbyUI.title)
                    .accessibilityIdentifier("pai-fullscreen-nearby")
                } else {
                    Button(PlayerNearbyUI.title,systemImage:icon,action:nearby)
                        .accessibilityIdentifier("pai-fullscreen-nearby")
                }
            } else if let url = positionURL {
                ShareLink(item:url) { Label("分享播放进度",systemImage:"link") }
                    .accessibilityLabel("分享播放进度")
            }
        } else if slot == .share {
            if let url = item.link {
                ShareLink(item:url) { Label(title,systemImage:icon) }.accessibilityLabel(title)
            }
        } else {
            Button {
                reveal()
                actions.perform(slot)
            } label: { Label(title,systemImage:icon) }
                .disabled(disabled(slot))
                .accessibilityLabel(title)
                .accessibilityIdentifier(slot == .comment ? "pai-comments" : slot == .related ? "pai-drawer" : "pai-" + slot.rawValue)
        }
    }
    // Keep the same 40-point slot and hit area with or without a count.
    // Overflow entries continue to use the unadorned menu controls.
    @ViewBuilder private func headerControl(_ slot:PlayerHeaderItem) -> some View {
        let button = control(slot).labelStyle(.iconOnly).frame(width:40,height:40).contentShape(Rectangle())
        if let count = FullscreenActionCountPolicy(slot),counts.binding(count).wrappedValue,
           engine.source?.key == item.key,
           let value = count.value(item,reactions:actions.reactions,owner:library.account?.id,
                                   session:library.historyScope.session) {
            button.overlay(alignment:.topTrailing) {
                Text(verbatim:Format.stat(value))
                    .font(.system(size:10,weight:.semibold)).monospacedDigit()
                    .foregroundStyle(.white).shadow(color:.black.opacity(0.9),radius:2,y:0.5)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width:40,height:12,alignment:.trailing)
                    .offset(y:-2)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .accessibilityValue(Text(verbatim:count.title + " " + String(value)))
        } else {
            button
        }
    }
    private func quickButton(_ entry:FullscreenMenu.Item) -> some View {
        let icon = switch entry {
        case .pool: "text.bubble"
        case .download: "arrow.down.circle"
        case .cover: "photo"
        default: "waveform.path.ecg"
        }
        return Button {
            reveal()
            actions.choose(entry)
        } label: { Label(entry.title,systemImage:icon) }
            .accessibilityLabel(Text(entry.title))
            .accessibilityIdentifier("pai-quick-" + entry.rawValue)
    }
    @AppStorage(CompletionChoice.key) private var completionRaw = 0
    @ViewBuilder private var playbackOrderMenu:some View {
        if let order = engine.nearbyVideoOrder,engine.ready,!engine.usingProjection,!engine.dlna.active {
            NearbyOrderMenu(engine:engine,order:order)
        } else if engine.ready,!engine.live,!engine.audioOnly,!engine.usingProjection,!engine.dlna.active,
           let key = engine.source?.key {
            let selected = CompletionChoice(rawValue:completionRaw) ?? .automatic
            Menu {
                ForEach(CompletionChoice.displayOrder,id:\.rawValue) { value in
                    Button {
                        guard phase == .active,engine.source?.key == key,engine.inFullScreen,
                              !engine.controlsLocked,engine.storyPrompt == nil else { return }
                        engine.chooseCompletion(value)
                    } label: {
                        Label(value.title,systemImage:value == selected ? "checkmark" : value.symbol)
                    }.disabled(value == selected)
                }
            } label: {
                Label("播完后 · " + selected.compact,systemImage:selected.symbol)
            }.accessibilityLabel("播完后行为").accessibilityValue(selected.title)
            .accessibilityIdentifier("pai-playback-order")
        }
    }
    @ViewBuilder private var loopMenu:some View {
        if !engine.dlna.active,engine.ready,!engine.live,let key = engine.source?.key {
            let value = engine.abLoop
            let valid:() -> Bool = {
                !engine.dlna.active && engine.source?.key == key && engine.abLoop == value && engine.inFullScreen && engine.ready &&
                !engine.live && !engine.controlsLocked && engine.storyPrompt == nil && phase == .active &&
                engine.duration.isFinite && engine.clock.isFinite
            }
            Menu {
                Button("设置 A 点") { if valid() { engine.setLoopA() } }
                Button("设置 B 点") { if valid() { engine.setLoopB() } }
                if value.hasAnyPoint {
                    Button("关闭 AB 循环") { if valid() { engine.clearLoop() } }
                }
            } label: {
                Label("AB 区间循环 · " + AbLoopPolicy.summary(value),systemImage:"repeat")
            }.accessibilityIdentifier("pai-loop-menu")
        }
    }
    // VideoPlayerMenuEntries and PiliPlayerMenuSession. Capture the target
    // before presenting the menu, then re-read it on every tap.
    private var menuVisit:FullscreenMenu.Visit? {
        guard phase == .active,library.ready,!library.showLogin,!library.privacy.locked,
              library.activeVideo === engine,engine.seat.ownsDetail,engine.inFullScreen,
              engine.ready,engine.detailConfirmed,!engine.busy,!engine.live,!engine.audioOnly,
              !engine.controlsLocked,!engine.inPictureInPicture,!engine.requestingPicture,
              !engine.dlna.busy,!engine.dlna.active,!engine.usingProjection,!engine.player.isExternalPlaybackActive,
              !engine.storySwitching,engine.storyPrompt == nil,engine.error == nil,
              let video = engine.source,video.key == item.key,video.aid == item.aid else { return nil }
        return .init(video,scope:library.historyScope,seat:engine.seat.detail,pair:engine.logPair)
    }
    private func laterButton(_ visit:FullscreenMenu.Visit) -> some View {
        let later = library.later.contains { $0.id == item.id }
        let revision = library.laterRevision
        return Button {
            Task { @MainActor in
                guard menuVisit == visit,!privateMode,!library.changing.contains(item.id),
                      revision == library.laterRevision,
                      library.later.contains(where:{ $0.id == item.id }) == later else { return }
                reveal()
                guard library.account != nil else { library.showLogin = true; return }
                await library.setLater(item,add:!later)
                guard !Task.isCancelled,menuVisit == visit,!privateMode,
                      library.later.contains(where:{ $0.id == item.id }) != later else { return }
                engine.showFeedback(.message(later ? "已移出稍后再看" : "已加入稍后再看","checkmark.circle"))
            }
        } label: {
            Label(later ? "移出稍后再看" : "加入稍后再看",systemImage:later ? "clock.badge.checkmark" : "clock")
        }
        .disabled(library.changing.contains(item.id))
        .accessibilityIdentifier("pai-fullscreen-watch-later")
    }
    private func canSelectTrack(_ visit:FullscreenMenu.Visit) -> Bool {
        visit == menuVisit && !engine.compatible && !engine.checkingMP4 && !engine.changingLanguage
    }
    @ViewBuilder private func trackItem(_ entry:FullscreenMenu.Item,_ visit:FullscreenMenu.Visit) -> some View {
        switch entry {
        case .cdn:
            let rows = engine.cdnOptions
            if !rows.isEmpty || engine.canSetPlaybackCDN {
                Menu {
                    PlaybackCDNPreferenceMenu(engine:engine)
                    if let identity = rows.first?.identity {
                        Divider()
                        Button {
                            guard canSelectTrack(visit) else { return }
                            reveal()
                            engine.chooseNextCDN(identity)
                        } label: {
                            Label("切换到下一条线路",systemImage:"arrow.triangle.2.circlepath")
                        }
                        Divider()
                    }
                    ForEach(rows) { row in
                        Button {
                            guard canSelectTrack(visit),engine.cdnOptions.contains(row) else { return }
                            reveal()
                            engine.chooseCDN(row)
                        } label: {
                            if row.current { Label(row.title,systemImage:"checkmark") }
                            else if row == engine.pendingCDN { Label(row.title,systemImage:"clock") }
                            else { Text(verbatim:row.title) }
                        }
                    }
                } label: { Label(entry.title,systemImage:"network") }
                .accessibilityIdentifier("pai-fullscreen-cdn")
            }
        case .codec:
            if let menu = engine.trackMenu,engine.codecOptions.count > 1 {
                Menu {
                    ForEach(engine.codecOptions,id:\.rawValue) { codec in
                        Button {
                            guard canSelectTrack(visit),engine.codecOptions.contains(codec) else { return }
                            reveal()
                            engine.changeCodec(codec,menu:menu)
                        } label: {
                            if codec == engine.currentCodec { Label(codec.title,systemImage:"checkmark") }
                            else { Text(verbatim:codec.title) }
                        }.disabled(codec == engine.currentCodec)
                    }
                } label: { Label(entry.title + " · " + (engine.codecName ?? "自动"),systemImage:"film.stack") }
                .accessibilityIdentifier("pai-fullscreen-codec")
            }
        case .audioQuality:
            if let menu = engine.trackMenu,!engine.audioOptions.isEmpty {
                Menu {
                    PlaybackAudioChoices(engine:engine,menu:menu) {
                        guard canSelectTrack(visit),!engine.confirmingLanguage else { return false }
                        reveal()
                        return true
                    }
                } label: { Label(entry.title + " · " + (engine.audioName ?? "当前音轨"),systemImage:"waveform") }
                .disabled(engine.confirmingLanguage)
                .accessibilityIdentifier("pai-fullscreen-audio-quality")
            }
        default: EmptyView()
        }
    }
    @ViewBuilder private func videoItem(_ entry:FullscreenMenu.Item,_ visit:FullscreenMenu.Visit) -> some View {
        switch entry {
        case .watchLater:
            if visit.regular,!privateMode { laterButton(visit) }
        case .notes:
            if !engine.offline,VideoNoteEntry.available(aid:visit.aid,enabled:showVideoNotes,privateMode:privateMode) {
                Button {
                    guard menuVisit == visit,!privateMode,showVideoNotes,!engine.offline else { return }
                    reveal()
                    actions.choose(.notes)
                } label: { Label(entry.title,systemImage:"note.text") }
                .accessibilityIdentifier("pai-fullscreen-notes")
            }
        case .reload:
            if visit.reloadable,canSelectTrack(visit) {
                Button {
                    guard canSelectTrack(visit) else { return }
                    reveal()
                    engine.reloadFullscreenVideo(pair:visit.pair)
                } label: { Label(entry.title,systemImage:"arrow.clockwise") }
                .accessibilityIdentifier("pai-fullscreen-reload")
            }
        case .report:
            if let url = visit.reportURL,!privateMode {
                Button {
                    guard menuVisit == visit,!privateMode else { return }
                    reveal()
                    openURL(url)
                } label: { Label("举报视频 · 打开哔哩哔哩",systemImage:"exclamationmark.bubble") }
                .accessibilityIdentifier("pai-fullscreen-report")
            }
        default:
            if canSelectTrack(visit) { trackItem(entry,visit) }
        }
    }
    @ViewBuilder private func moreItem(_ entry:FullscreenMenu.Item,_ layout:PlayerHeaderItem.Layout) -> some View {
        switch entry {
        case .overflow:
            ForEach(layout.menu,id:\.self) { slot in
                if slot != .style || !ordered.menu.contains(.danmakuSettings) { control(slot) }
            }
        case .danmakuSettings:
            if !engine.dlna.active,item.episodeHidesBullets != true { control(.style) }
        case .watchLater,.notes,.reload,.report,.audioQuality,.codec,.cdn:
            if let visit = menuVisit { videoItem(entry,visit) }
        case .chapters:
            if !engine.dlna.active,!layout.row.contains(.related),!layout.menu.contains(.related),
               hasPanel {
                Button { reveal(); actions.perform(.related) } label: { Label(label(.related).0,systemImage:"list.bullet") }
            }
        case .volume:
            if !engine.dlna.active {
                Button { reveal(); engine.setUserMute(!engine.userMuted) } label: {
                    Label(engine.userMuted ? "取消静音" : "静音",systemImage:engine.userMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
            }
        case .captions:
            if !engine.dlna.active {
                Button(action:captions) { Label("字幕与语言",systemImage:"captions.bubble") }
                if let visit = menuVisit {
                    PlaybackVoiceMenu(engine:engine) {
                        guard menuVisit == visit else { return false }
                        reveal()
                        return true
                    }
                }
            }
        case .loop: loopMenu
        case .finishOrder: playbackOrderMenu
        case .clip:
            if !engine.dlna.active,let source = engine.clipSession {
                Button {
                    guard phase == .active,!engine.dlna.active,source == engine.clipSession else { return }
                    reveal()
                    actions.choose(.clip)
                } label: { Label(entry.title,systemImage:"scissors") }
                .accessibilityIdentifier("pai-clip-open")
            }
        case .info,.pool,.download,.cover: quickButton(entry)
        case .timer: if !engine.dlna.active { TimerAction(engine:engine) }
        case .enhancement:
            if !engine.dlna.active,item.kind == .video {
                Button(action:actions.enhance) { Label(entry.title,systemImage:"wand.and.stars") }
                    .accessibilityIdentifier("pai-enhance")
            }
        case .transform: if !engine.dlna.active { MirrorMenu(engine:engine) }
        case .chrome: PlayerChromeSettings()
        case .header: Button { actions.configure(false) } label: { Label("全屏顶部按钮",systemImage:"slider.horizontal.3") }
        case .quality: SurfaceQualityMenu(engine:engine,named:true,reveal:reveal)
        case .speed: if !engine.dlna.active { RateAction(engine:engine,named:true) }
        }
    }
    private func more(_ layout:PlayerHeaderItem.Layout) -> some View {
        Menu {
            ForEach(ordered.remaining(layout),id:\.self) { moreItem($0,layout) }
            if !privateMode,let visit = menuVisit,let menu = BpxPlayerActions(engine,library) {
                Menu("播放器扩展",systemImage:"puzzlepiece.extension") {
                    ForEach(menu.choices) { choice in
                        Button(choice.title,systemImage:choice.icon) {
                            guard phase == .active,!privateMode,visit == menuVisit else { return }
                            reveal()
                            actions.playerExtension(menu,choice)
                        }.accessibilityIdentifier("pai-fullscreen-player-extension-" + choice.id)
                    }
                }.accessibilityIdentifier("pai-fullscreen-player-extensions")
            }
            if let capture = actions.capture {
                Button("截取当前画面",systemImage:"camera.viewfinder",action:capture)
            }
            Button { actions.configure(true) } label: { Label("编辑更多菜单",systemImage:"list.bullet.indent") }
                .accessibilityIdentifier("pai-edit-more")
        } label: { Image(systemName:"ellipsis").frame(width:40,height:40) }
            .menuOrder(.fixed)
            .accessibilityLabel("更多播放操作")
            .accessibilityIdentifier("pai-top-more")
    }
    var body:some View {
        let layout = self.layout
        HStack(spacing:0) {
            Button(action:exit) { Image(systemName:"chevron.left").frame(width:40,height:40) }
                .accessibilityLabel(backLabel).accessibilityIdentifier("pai-back")
            if layout.clock,showing,phase == .active { PlayerHeaderStatus() }
            if engine.dlna.active {
                let session = engine.dlna.sessionID
                Button {
                    guard engine.dlna.sessionID == session else { return }
                    reveal()
                    actions.perform(.cast)
                } label: {
                    CastSurfaceStatus(engine:engine)
                }.accessibilityHint("打开电视遥控")
            } else {
                FullPlayerHeading(engine:engine,item:item,active:showing && metadataVisible && phase == .active,
                                  landscape:size.width > size.height)
            }
            Spacer(minLength:4)
            ForEach(layout.row,id:\.self) { slot in
                headerControl(slot)
            }
            if let shortcut = layout.shortcut {
                quickButton(shortcut).labelStyle(.iconOnly).frame(width:40,height:40).contentShape(Rectangle())
            }
            more(layout)
        }
        .font(.system(size:17,weight:.semibold))
        .padding(.horizontal,5)
    }
}

private struct CastSurfaceStatus:View {
    let engine:Transport
    var body:some View {
        HStack(spacing:4) {
            Image(systemName:"tv")
            Group {
                switch engine.dlna.contact {
                case .unreachable:Text("电视重连中")
                case .unconfirmed:Text("电视视频待确认")
                case .current,.legacy:
                    Text(engine.surfaceBuffering ? "电视缓冲中" : engine.surfacePlaying ? "正在投屏" : "投屏已暂停")
                }
            }.layoutPriority(1)
            if let name = engine.dlna.device?.name {
                Text(verbatim:name).foregroundStyle(.secondary)
            }
        }
        .font(.caption.weight(.semibold)).lineLimit(1)
        .accessibilityElement(children:.combine)
        .accessibilityIdentifier("pai-tv-surface-status")
    }
}

struct PlayerSurface: View {
    let engine: Transport
    let item: Media
    @Binding var expanded: Bool
    @Binding var portraitAction:Bool
    @Binding var drawerOpen:Bool
    @Environment(Library.self) private var library
    @AppStorage("privateMode") private var privateMode = false
    @State private var nearbyPresented = false
    @State private var portraitPanel:PortraitMenuPanel?
    @AppStorage(PortraitMenu.key) private var portraitOrder = ""
    @AppStorage("playerHeat") private var portraitHeat = false
    @AppStorage(SponsorBlockConfig.key) private var savedSponsor:Data?
    @State private var portraitSponsor = SponsorBlockConfig()
    @AppStorage("playerDrawerHint") private var hintEnabled = true
    @AppStorage(OfflinePlaylistGesturePolicy.key) private var swipeUpMore = true
    @AppStorage(RelatedVisibility.key) private var showRelated = true
    @AppStorage(PlayerHeaderItem.send.rawValue) private var showComposer = true
    @AppStorage("nextVideoPrompt") private var prompt = 2
    @State private var hintVisible = true
    private var hasPanel:Bool {
        expanded && !engine.dlna.active && (engine.externalDrawerSession != nil || !engine.chapters.isEmpty ||
            (engine.canShowDrawer && (!engine.upcoming.items.isEmpty || (showRelated && !engine.recommendations.isEmpty))))
    }
    let close: () -> Void
    let backLabel:String
    let mini:(() -> Void)?
    let preferPicture:Bool
    let captions: () -> Void
    let parts: () -> Void
    let sponsor: () -> Void
    let info: () -> Void
    let fullActions:PlayerHeaderActions
    let theaterOn:Bool
    let switchTheater:(() -> Void)?
    var openPortraitFeed:(() -> Void)? = nil
    var watchCovered = false
    var commands:CommandDanmakuOverlay? = nil
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var controlType
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("playerControlsTimeout") private var timeout = 0
    @AppStorage("playerShowShots") private var showShots = true
    @AppStorage("playerFilmstrip") private var filmstrip = true
    @AppStorage("chapterPosition") private var position = 1
    @AppStorage(ChapterBar.persistentKey) private var persistentChapters = false
    @AppStorage("danmaku") private var danmaku = true
    @AppStorage("hideCenterPlayback") private var hideCenter = true
    @AppStorage("bottomProgressBehavior") private var bottomProgress = PlayerSurfacePolicy.BottomProgress.hidden.rawValue
    @AppStorage("jumpSeconds") private var step = 10
    @AppStorage("doubleTapBackwardSeconds") private var backwardSeconds = 0
    @AppStorage("doubleTapForwardSeconds") private var forwardSeconds = 0
    @State private var visible = true
    @State private var revision = 0
    @State private var drag: TimelineDrag?
    @State private var timelineOwner:UUID?
    @State private var previewTilt:Double = 0
    @AppStorage("reduceMotion") private var steadyPreview = false
    @AppStorage("playerFineScrub") private var fine = true
    @State private var fineGuideVisible = false
    @State private var offerFine = false
    private struct ShotManifest {
        let owner:PlayerShots.Owner
        let shots:PlayerShots
    }
    @State private var manifest:ShotManifest?
    @AccessibilityFocusState private var focus: Bool
    @AppStorage("pinchZoomSnapAndBadgeEnabled") private var zoomBadge = true
    private var remote:Bool { engine.dlna.active }
    @State private var hover:Double?
    private var preview: Double? { drag?.time ?? (remote ? nil : engine.dragPreview ?? hover) }
    private var loading:Bool { remote ? engine.surfaceBuffering : engine.customLoadingMessage != nil }
    private var showing: Bool { visible || voiceOver || focus || !engine.surfacePlaying || loading || preview != nil }
    private var delay: Int? {
        PlayerSurfacePolicy.hideDelay(timeout,playing:engine.surfacePlaying && !engine.surfaceBuffering,
            accessible:voiceOver || focus,active:phase == .active && preview == nil)
    }
    private var backStep:Int { PlayerTap.seconds(backwardSeconds,legacy:step) }
    private var forwardStep:Int { PlayerTap.seconds(forwardSeconds,legacy:step) }
    private func reveal() { visible = true; revision &+= 1 }
    private func openNearby() {
        guard !nearbyPresented,!drawerOpen,!watchCovered,!privateMode,phase == .active,
              PlayerNearbyUI.available(engine,key:item.key,library:library) else { return }
        reveal()
        nearbyPresented = true
    }
    private func exit() {
        reveal()
        close()
    }
    private func button(_ symbol:String,_ label:String,_ action:@escaping () -> Void) -> some View {
        Button { reveal(); action() } label: {
            Image(systemName:symbol).font(.system(size:17,weight:.semibold)).frame(width:40,height:40)
        }.accessibilityLabel(label)
    }
    private func header(width:CGFloat) -> some View {
        let compact = width < 270 || controlType.isAccessibilitySize
        return HStack(spacing:0) {
            button("chevron.left",backLabel,exit)
                .accessibilityIdentifier("pai-back")
            if remote {
                CastSurfaceStatus(engine:engine)
            } else if engine.sponsorMuted {
                Label("片段静音",systemImage:"speaker.slash.fill").font(.caption).lineLimit(1)
            } else if expanded {
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
            } else if engine.offline {
                Label("离线",systemImage:"arrow.down.circle.fill").font(.caption.weight(.semibold))
            }
            Spacer(minLength:4)
            if let mini,!expanded,!remote {
                button("pip.enter",preferPicture ? "桌面画中画" : "应用内小窗",mini).accessibilityIdentifier("pai-mini")
                    #if DEBUG && targetEnvironment(simulator)
                    .accessibilityValue(engine.miniProof)
                    #endif
            }
            if !compact {
                if !remote {
                    button(engine.userMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                           engine.userMuted ? "取消静音" : "静音") { engine.setUserMute(!engine.userMuted) }
                    button("captions.bubble", "字幕与语言",captions)
                }
                if let share = fullActions.share {
                    button("square.and.arrow.up","分享视频",share)
                } else if let url = item.link {
                    ShareLink(item:url) { Image(systemName:"square.and.arrow.up").frame(width:40,height:40) }
                        .accessibilityLabel("分享视频")
                }
            }
            Menu {
                if compact,!remote {
                    Button(engine.userMuted ? "取消静音" : "静音") { engine.setUserMute(!engine.userMuted) }
                }
                portraitActions
                if !privateMode,PlayerNearbyUI.available(engine,key:item.key,library:library) {
                    Button(PlayerNearbyUI.title,systemImage:PlayerNearbyUI.icon,action:openNearby)
                        .accessibilityIdentifier("pai-inline-nearby")
                    if let order = engine.nearbyVideoOrder { NearbyOrderMenu(engine:engine,order:order) }
                }
                if !remote,item.kind == .video {
                    Button(action:fullActions.enhance) { Label("画质增强",systemImage:"wand.and.stars") }
                        .accessibilityIdentifier("pai-enhance")
                }
                if !remote {
                    MirrorMenu(engine:engine)
                    TimerAction(engine:engine)
                }
                PlayerChromeSettings()
                Button(action:info) { Label("播放信息与同步",systemImage:"waveform.path.ecg") }
                if !expanded {
                    if let openPortraitFeed {
                        Button(action:openPortraitFeed) {
                            Label("竖屏连播",systemImage:"rectangle.portrait.on.rectangle.portrait")
                        }.accessibilityIdentifier("pai-open-portrait-feed")
                    }
                    Button { portraitAction = true; expanded = true } label: { Label("竖屏全屏",systemImage:"iphone") }
                    Button("使用系统播放控件") { UserDefaults.standard.set(false,forKey:"paiSurface") }
                        .disabled(engine.inPictureInPicture || remote)
                }
                Divider()
                Button("编辑竖屏更多菜单",systemImage:"list.bullet.indent") {
                    guard !expanded,phase == .active,!library.privacy.locked,!watchCovered,!drawerOpen else { return }
                    reveal()
                    portraitPanel = .editor
                }.accessibilityIdentifier("pai-edit-portrait-menu")
            } label: { Image(systemName:"ellipsis").frame(width:40,height:40) }
                .menuOrder(.fixed)
                .accessibilityLabel("更多播放操作")
                .accessibilityIdentifier("pai-inline-more")
        }.padding(.horizontal,5)
    }
    private var portraitVisit:PortraitMenu.Visit? {
        guard !expanded,!engine.inFullScreen,!engine.inPictureInPicture,!engine.requestingPicture,
              !engine.controlsLocked,!engine.storySwitching,engine.storyPrompt == nil,
              !library.privacy.locked,!library.showLogin,library.activeVideo === engine,
              let seat = engine.seat.detail,engine.source?.key == item.key else { return nil }
        return .init(key:item.key,session:library.historyScope.session,seat:seat,
                     output:engine.outputRevision,pair:engine.logPair,receiver:engine.dlna.sessionID)
    }
    private var portraitAvailable:Set<PortraitMenu.Item> {
        guard portraitVisit != nil else { return [] }
        var items:Set<PortraitMenu.Item> = [.settings,.home]
        if fullActions.share != nil || item.link != nil { items.insert(.share) }
        if !engine.offline { items.insert(.cast) }
        if engine.ready,!engine.offline,item.kind == .video,item.episode == 0,!item.bv.isEmpty {
            if engine.detailConfirmed,item.cid > 0 { items.insert(.summary) }
            if item.aid > 0 { items.formUnion([.like,.dislike,.coin,.favorite]) }
        }
        guard !remote,!engine.usingProjection,!engine.player.isExternalPlaybackActive else { return items }
        items.insert(.subtitles)
        if engine.voiceOptions != nil { items.insert(.translation) }
        if mini != nil { items.insert(.pip) }
        if fullActions.capture != nil { items.insert(.screenshot) }
        if item.episodeHidesBullets != true {
            items.formUnion([.danmaku,.style])
            if engine.ready,!engine.offline,item.aid > 0,item.cid > 0,item.episode == 0 { items.insert(.send) }
        }
        if engine.hasEpisodePanel || engine.externalDrawerSession != nil { items.insert(.episodes) }
        if engine.menuEpisode(next:false) != nil { items.insert(.previous) }
        if engine.menuEpisode(next:true) != nil { items.insert(.next) }
        if engine.ready,!engine.live,!engine.audioOnly {
            if !engine.busy { items.insert(.aspect) }
            if !engine.chapters.isEmpty { items.insert(.chapters) }
            if !engine.heatKey.isEmpty { items.insert(.heatmap) }
            if item.kind == .video,item.episode == 0 { items.insert(.audio) }
            if engine.canShowDrawer,showRelated,!engine.recommendations.isEmpty { items.insert(.related) }
            if engine.draftTarget != nil {
                items.insert(portraitSponsor.enabled ? .contribute : .enable)
                if !engine.sponsorSegments.isEmpty { items.insert(.segments) }
            }
        }
        return items
    }
    private func acceptsPortrait(_ visit:PortraitMenu.Visit) -> Bool {
        phase == .active && !watchCovered && !nearbyPresented && !drawerOpen &&
            portraitPanel == nil && portraitVisit == visit && preview == nil
    }
    private func preparePortrait(_ slot:PortraitMenu.Item,_ visit:PortraitMenu.Visit) -> Bool {
        guard acceptsPortrait(visit),portraitAvailable.contains(slot),
              !(PortraitMenu.read(portraitOrder) ?? PortraitMenu()).hidden.contains(slot) else { return false }
        reveal()
        return true
    }
    @ViewBuilder private var portraitActions:some View {
        if let visit = portraitVisit {
            let menu = PortraitMenu.read(portraitOrder) ?? PortraitMenu()
            ForEach(menu.visible(portraitAvailable),id:\.self) { slot in
                portraitItem(slot,visit)
            }
            if !privateMode,let extensions = BpxPlayerActions(engine,library) {
                Menu("播放器扩展",systemImage:"puzzlepiece.extension") {
                    ForEach(extensions.choices) { choice in
                        Button(choice.title,systemImage:choice.icon) {
                            guard acceptsPortrait(visit),!privateMode else { return }
                            reveal()
                            fullActions.playerExtension(extensions,choice)
                        }.accessibilityIdentifier("pai-inline-player-extension-" + choice.id)
                    }
                }.accessibilityIdentifier("pai-inline-player-extensions")
            }
            Divider()
        }
    }
    private func portraitActionButton(_ slot:PortraitMenu.Item,_ visit:PortraitMenu.Visit,
                                      _ title:String,_ icon:String,action:@escaping () -> Void) -> some View {
        Button(title,systemImage:icon) {
            guard preparePortrait(slot,visit) else { return }
            action()
        }.accessibilityIdentifier("pai-portrait-more-" + slot.rawValue)
    }
    @ViewBuilder private func portraitItem(_ slot:PortraitMenu.Item,_ visit:PortraitMenu.Visit) -> some View {
        switch slot {
        case .settings:
            portraitActionButton(slot,visit,slot.title,"slider.horizontal.3") { portraitPanel = .settings }
        case .episodes:
            if engine.offline {
                portraitActionButton(slot,visit,"缓存播放列表","list.bullet.rectangle") {
                    if engine.cachedListVisit != nil { parts() }
                }
            } else if engine.externalDrawerSession != nil,engine.episodeGuide.hasParts {
                Menu(slot.title,systemImage:"list.number") {
                    portraitActionButton(slot,visit,"视频分 P","rectangle.stack") { parts() }
                    portraitActionButton(slot,visit,engine.externalDrawerTitle,"list.bullet") { fullActions.perform(.related) }
                }
            } else {
                let external = engine.externalDrawerSession
                portraitActionButton(slot,visit,slot.title,"list.number") {
                    guard external == engine.externalDrawerSession else { return }
                    if external != nil { fullActions.perform(.related) } else { parts() }
                }
            }
        case .previous,.next:
            let forward = slot == .next
            if let target = engine.menuEpisode(next:forward) {
                portraitActionButton(slot,visit,slot.title,forward ? "forward.end" : "backward.end") {
                    engine.stepMenuEpisode(next:forward,expected:target)
                }
            }
        case .subtitles:
            let state = engine.subtitles.primary == nil ? "关" : "开"
            portraitActionButton(slot,visit,"字幕与语言 · " + state,"captions.bubble",action:captions)
        case .translation:
            PlaybackVoiceMenu(engine:engine) { preparePortrait(slot,visit) }
        case .aspect:
            Menu(slot.title + " · " + engine.frameMode.title,systemImage:"aspectratio") {
                ForEach(FrameMode.menu,id:\.rawValue) { mode in
                    Button {
                        guard preparePortrait(slot,visit) else { return }
                        engine.selectFrame(mode,forNextFullscreen:true)
                    } label: {
                        if engine.frameMode == mode { Label(mode.title,systemImage:"checkmark") }
                        else { Text(mode.title) }
                    }
                }
            }
        case .chapters:
            portraitActionButton(slot,visit,slot.title,"list.bullet.rectangle",action:fullActions.openChapters)
        case .heatmap:
            let active = portraitHeat
            portraitActionButton(slot,visit,active ? "关闭高能进度条" : "开启高能进度条","chart.xyaxis.line") {
                if active == portraitHeat { portraitHeat.toggle() }
            }
        case .share:
            if let share = fullActions.share {
                portraitActionButton(slot,visit,"分享视频","square.and.arrow.up",action:share)
            } else if let url = item.link { ShareLink(item:url) { Label("分享视频",systemImage:"square.and.arrow.up") } }
        case .pip:
            if let mini {
                portraitActionButton(slot,visit,preferPicture ? "桌面画中画" : "应用内小窗","pip.enter",action:mini)
            }
        case .screenshot:
            if let capture = fullActions.capture {
                portraitActionButton(slot,visit,slot.title,"camera.viewfinder",action:capture)
            }
        case .contribute:
            portraitActionButton(slot,visit,slot.title,"plus.rectangle.on.rectangle",action:sponsor)
        case .enable:
            portraitActionButton(slot,visit,slot.title,"forward.end") { portraitPanel = .sponsor }
        case .segments:
            portraitSegments(visit)
        default:
            if let action = slot.header { portraitHeader(slot,visit,action) }
        }
    }
    private func portraitSegments(_ visit:PortraitMenu.Visit) -> some View {
        let target = engine.draftTarget
        let settings = portraitSponsor.applyingWhitelist(engine.sponsorWhitelisted)
        return Menu("片段信息 · \(engine.sponsorSegments.count)",systemImage:"list.bullet.rectangle") {
            ForEach(engine.sponsorSegments,id:\.identity) { row in
                let info = SponsorSegmentInfo(row:row,behavior:settings.behavior(row))
                Button {
                    guard preparePortrait(.segments,visit) else { return }
                    _ = engine.jumpToSponsor(row,for:target)
                } label: {
                    Label {
                        Text(info.title + " · " + (info.jump?.label ?? info.label))
                    } icon: {
                        Image(systemName:"circle.fill")
                            .foregroundStyle(SponsorMarkerPaint.color(row.category,settings.markerColors))
                    }
                    Text(info.range + " · " + info.detail(offline:engine.offline))
                }.disabled(info.jump == nil)
            }
            portraitActionButton(.segments,visit,"管理本集片段","slider.horizontal.3",action:sponsor)
        }
    }
    private func portraitHeader(_ slot:PortraitMenu.Item,_ visit:PortraitMenu.Visit,_ action:PlayerHeaderItem) -> some View {
        let reactions = fullActions.reactions
        var title = action.presentation.title
        var disabled = false
        switch action {
        case .bullets: title = danmaku ? "关闭弹幕" : "开启弹幕"
        case .like:
            title = reactions?.liked == true ? "取消点赞" : "点赞"
            disabled = fullActions.busy || (fullActions.logged && reactions?.liked == nil)
        case .dislike:
            title = reactions?.disliked == true ? "取消点踩" : "点踩"
            disabled = fullActions.busy || (fullActions.logged && reactions?.disliked == nil)
        case .coin:
            if (reactions?.coins ?? 0) > 0 { title = "已投币" }
            disabled = fullActions.busy
        case .favorite:
            if reactions?.favorite == true { title = "管理收藏" }
            disabled = fullActions.busy
        default: break
        }
        return portraitActionButton(slot,visit,title,action.presentation.icon) {
            fullActions.perform(action)
        }.disabled(disabled)
    }
    private func playButton(centered:Bool,diameter:CGFloat = 50) -> some View {
        let pause = engine.surfaceWillPause
        let session = engine.dlna.sessionID
        let key = engine.source?.key
        let side:CGFloat = centered ? diameter : 44
        return Button {
            guard phase == .active,key == engine.source?.key else { return }
            engine.surfaceToggle(session:session)
            reveal()
        } label: {
            Image(systemName:pause ? "pause.fill" : "play.fill")
                .font(centered ? .system(size:side*0.48,weight:.semibold) : .headline)
                .frame(width:side,height:side)
                .background {
                    if centered {
                        Circle().fill(.black.opacity(0.38))
                            .overlay { Circle().stroke(.white.opacity(0.18),lineWidth:1) }
                    }
                }
                .contentShape(Rectangle())
        }.accessibilityLabel(pause ? "暂停" : "播放").accessibilityIdentifier("pai-play")
            .disabled(remote && (engine.dlna.busy || engine.dlna.contact.suspended))
            .accessibilityFocused($focus).transition(.identity)
    }
    private func skipButton(forward:Bool) -> some View {
        let session = engine.dlna.sessionID
        let key = engine.source?.key
        let delta = forward ? forwardStep : -backStep
        let title = forward ? "快进 \(forwardStep) 秒" : "快退 \(backStep) 秒"
        return Button {
            guard phase == .active,key == engine.source?.key,engine.surfaceSeekable else { return }
            reveal()
            engine.surfaceSeek(engine.surfaceClock + Double(delta),session:session)
        } label: {
            Label(title,systemImage:forward ? "goforward" : "gobackward")
        }.accessibilityLabel(title).disabled(!engine.surfaceSeekable)
    }
    private func transportRow(centered:Bool,diameter:CGFloat = 50) -> some View {
        HStack(spacing:centered ? 32 : 0) {
            skipButton(forward:false).frame(width:40,height:40).contentShape(Rectangle())
                .background(.black.opacity(centered ? 0.36 : 0),in:.circle)
            playButton(centered:centered,diameter:diameter)
            skipButton(forward:true).frame(width:40,height:40).contentShape(Rectangle())
                .background(.black.opacity(centered ? 0.36 : 0),in:.circle)
        }.labelStyle(.iconOnly).font(.system(size:17,weight:.semibold))
    }
    @AppStorage(FullscreenMenu.key) private var savedMenu = ""
    private func fullMenu(_ bar:PlayerSurfacePolicy.BottomBar) -> FullscreenMenu.Layout {
        (FullscreenMenu.read(savedMenu) ?? FullscreenMenu()).layout(bar,available:SurfaceQualityMenu.available(engine),
            supported:FullscreenMenu.supported(item,ready:engine.ready,offline:engine.offline,pool:danmaku && engine.poolAvailable))
    }
    private func fullEntries(_ size:CGSize) -> FullscreenMenu.Layout {
        fullMenu(.init(.none,width:size.width,largeType:controlType >= .xxLarge))
    }
    private var quality:some View { SurfaceQualityMenu(engine:engine,named:false,reveal:reveal) }
    @ViewBuilder private var partAndBulletActions:some View {
        if engine.hasEpisodePanel {
            Button(engine.offline ? "缓存" : "选集",action:parts).font(.caption.bold()).frame(minHeight:34)
                .accessibilityLabel(engine.offline ? "缓存播放列表" : "选集")
        }
        if expanded,!remote {
            Button { danmaku.toggle(); reveal() } label: {
                Text("弹").font(.callout.bold()).opacity(danmaku ? 1 : 0.55)
            }.accessibilityLabel(danmaku ? "关闭弹幕" : "开启弹幕")
        }
    }
    private func bottom(_ placement:PlayerSurfacePolicy.PlayButton,width:CGFloat) -> some View {
        let theaterAction = !expanded && !remote ? switchTheater : nil
        let compactTheater = width < 335 || controlType >= .xxLarge
        let room = theaterAction != nil && !compactTheater ? max(0,width-50) : width
        let bar = PlayerSurfacePolicy.BottomBar(placement,width:room,largeType:controlType >= .xxLarge)
        let hasQuality = SurfaceQualityMenu.available(engine)
        let full = expanded ? fullMenu(bar) : nil
        let elapsed = Format.clock(Int(preview ?? engine.surfaceClock))
        let duration = remote && engine.surfaceDuration <= 0 ? "--:--" : Format.clock(Int(engine.surfaceDuration))
        let stamp = elapsed + " / " + duration
        return HStack(spacing:width < 480 ? 4 : 9) {
            if bar.inlineSkips { transportRow(centered:false) }
            else if placement == .bottom { playButton(centered:false) }
            Text(bar.shortClock ? elapsed : stamp)
                .accessibilityLabel(stamp)
                .font(.caption.weight(.medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.78)
                .layoutPriority(1).accessibilityIdentifier("pai-clock")
                #if DEBUG && targetEnvironment(simulator)
                .accessibilityValue(Text(engine.surfaceSeekState))
                #endif
            if expanded,showComposer,!remote,!engine.offline,engine.ready,!engine.usingProjection,
               item.kind == .video,item.episode == 0,item.aid > 0,item.cid > 0,item.episodeHidesBullets != true,
               !controlType.isAccessibilitySize,(width >= 720 || width < 480) {
                DanmakuControlSlot(width:width,logged:fullActions.logged) {
                    reveal()
                    fullActions.perform(.send)
                }
            } else { Spacer(minLength:0) }
            if (compactTheater && theaterAction != nil) || bar.menuSkips || (bar.menuRate && !expanded && !remote) ||
                (bar.menuActions && ((expanded && !remote) || engine.hasEpisodePanel || (!expanded && hasQuality))) {
                Menu {
                    if compactTheater,let theaterAction {
                        Button(theaterOn ? "退出影院模式" : "影院模式",systemImage:"rectangle.expand.vertical",action:theaterAction)
                    }
                    if bar.menuSkips {
                        skipButton(forward:false)
                        skipButton(forward:true)
                    }
                    if bar.menuActions {
                        if engine.hasEpisodePanel { Button(engine.offline ? "缓存播放列表" : "选集",action:parts) }
                        if expanded,!remote { Toggle("弹幕",isOn:$danmaku) }
                        if !expanded { quality }
                    }
                    if bar.menuRate,!expanded,!remote { RateAction(engine:engine) }
                } label: { Image(systemName:"slider.horizontal.3").frame(width:40,height:44) }
                    .accessibilityLabel(bar.menuActions ? "进度与播放选项" : "快退和快进")
                    .accessibilityIdentifier("pai-playback-options")
            }
            if !bar.menuActions { partAndBulletActions }
            if full?.bottomQuality ?? !bar.menuActions { quality }
            if !remote,full?.bottomSpeed ?? !bar.menuRate { RateAction(engine:engine).font(.footnote).fixedSize() }
            if !compactTheater,let theaterAction {
                button(theaterOn ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                       theaterOn ? "退出影院模式" : "影院模式",theaterAction)
                    .accessibilityIdentifier("pai-theater-toggle")
            }
            button(expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                   expanded ? "退出全屏" : "全屏播放") { if !expanded { portraitAction = false }; expanded.toggle() }
                .accessibilityIdentifier("pai-expand")
        }
    }
    private func bubble(_ target: Double, size: CGSize, layout:PlayerShots.Layout?, request:PlayerShots.Owner?) -> some View {
        let delta = Int((target - engine.surfaceClock).rounded())
        let chapter = remote ? nil : PortraitProgressPolicy.previewChapter(engine.chapters,at:target)
        let marker = remote ? nil : SponsorSeekPreview.marker(at:target,duration:engine.surfaceDuration,rows:engine.sponsorTracks)
        let shots = manifest?.owner == request ? manifest?.shots : nil
        let width = min(max(1,Double(size.width)-34),shots == nil ? 186 : layout?.width ?? 186)
        let anchored = !remote && (drag != nil || hover != nil)
        let shift = anchored ? PlayerShots.bubbleOffset(width:size.width,button:chapterButton(size.width),
            time:target,duration:engine.surfaceDuration,bubble:width+18) : 0
        let degrees = anchored && drag != nil && !steadyPreview && !reduceMotion ? previewTilt : 0
        return VStack(spacing:4) {
            if let shots,let layout,let request,let image = shots.frame(at:target) {
                ShotTile(engine:engine,frame:image,aspect:engine.videoPresentationAspect,layout:layout)
                    .id(request)
            }
            HStack(spacing:8) {
                Text(Format.clock(Int(target))).bold()
                Text("\(delta > 0 ? "+" : "")\(delta) 秒").foregroundStyle(.white.opacity(0.8))
            }.font(.subheadline.monospacedDigit())
            if let marker {
                Text(verbatim:SponsorSeekPreview.label(marker)).lineLimit(1).minimumScaleFactor(0.72)
                    .font(.caption.weight(.medium).monospacedDigit())
            } else if let hint = drag?.hint(allowFine:fine,showGuide:fineGuideVisible) {
                Text(hint).lineLimit(1).font(.caption.weight(.medium))
            } else if let chapter {
                Text(verbatim:chapter).lineLimit(1).font(.caption)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .frame(width:width).padding(9)
        .playerMaterial(RoundedRectangle(cornerRadius:18,style:.continuous))
        .rotationEffect(.degrees(degrees),anchor:.bottom)
        .animation(steadyPreview || reduceMotion ? nil : .spring(duration:0.22,bounce:0.15),value:degrees)
        .offset(x:shift)
        .allowsHitTesting(false)
    }
    private func canShowWatch(_ size:CGSize) -> Bool {
        guard !remote,!watchCovered,!drawerOpen,phase == .active,preview == nil,
              engine.lastSponsorSkip == nil,engine.jumpSuggestion == nil,engine.sponsorMarker == nil,
              engine.customLoadingMessage == nil,engine.feedback == nil,!engine.inPictureInPicture,
              item.key == engine.source?.key,size.width >= 170,size.height >= 100 else { return false }
        return prompt == 1 ? !showing : (!showing || size.height >= 160)
    }
    private func nextCard(_ offer:NextWatchPolicy.Offer,left:Int,size:CGSize) -> some View {
        let next = offer.target.item
        let upper = offer.visit.style == 1
        let compact = size.height < 280 || size.width < 360 || controlType.isAccessibilitySize
        let caption = upper ? "\(offer.target.kind.label) · 剩 \(left) 秒" : "下一条 · \(left) 秒"
        let bottom:CGFloat = position == 2 ? 50 : 72
        let width = min(max(0,size.width-24),compact ? 236 : 300)
        return HStack(spacing:0) {
            Button {
                engine.playWatch(offer,allowed:canShowWatch(size))
            } label: {
                HStack(spacing:8) {
                    if width >= 224 && (upper || expanded) && !controlType.isAccessibilitySize {
                        Cover(next.cover).frame(width:56,height:36).clipShape(.rect(cornerRadius:6))
                            .overlay { SponsorFeedBadge(bvid:next.bv,offline:engine.offline,inScroll:false) }
                    }
                    VStack(alignment:.leading,spacing:3) {
                        Text(caption).font(.caption2.bold()).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.85))
                        Text(next.title).font(.caption.bold())
                    }
                    .lineLimit(1)
                    .frame(maxWidth:.infinity,alignment:.leading)
                }
                .frame(minHeight:46).padding(.leading,10)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(caption + "，" + next.title)
            .accessibilityIdentifier("player-next-watch-play")
            Button { engine.closeWatch(offer) } label: {
                Image(systemName:"xmark").font(.caption.bold()).frame(width:46,height:46)
            }
            .accessibilityLabel("关闭片尾提示")
            .accessibilityIdentifier("player-next-watch-close")
        }
        .frame(width:width)
        .foregroundStyle(.white)
        .background(.black.opacity(0.82),in:.rect(cornerRadius:12))
        .padding(.trailing,expanded && size.height < 360 ? 64 : 12)
        .padding(.top,upper ? (compact ? 8 : 20) : 0)
        .padding(.bottom,upper ? 0 : (showing ? bottom : 12))
    }
    private func chapterButton(_ width:CGFloat) -> CGFloat {
        ChapterBar.buttonWidth(width:width,choice:position,hasChapters:!remote && !engine.chapters.isEmpty,
                               large:controlType >= .xxLarge)
    }
    private func timeline(_ active:Bool,viewport:CGRect,width:CGFloat = 0,coveredByFilm:Bool = false) -> some View {
        let slot = chapterButton(width)
        return HStack(spacing:6) {
            if active,slot > 0 {
                let title = ChapterBar.current(at:preview ?? engine.clock,chapters:engine.chapters)?.text ?? "章节"
                Button {
                    reveal()
                    fullActions.openChapters()
                } label: {
                    HStack(spacing:4) {
                        Image(systemName:"list.bullet.rectangle")
                        if slot > 40 { Text(title).font(.caption).lineLimit(1) }
                    }.frame(width:slot,height:32).contentShape(Rectangle())
                }
                .disabled(!engine.ready || preview != nil || drawerOpen)
                .accessibilityLabel("打开章节列表").accessibilityValue(Text(title))
                .accessibilityIdentifier("pai-timeline-chapters")
                .opacity(coveredByFilm ? 0 : 1)
                .accessibilityHidden(coveredByFilm)
            }
            PlayerTimeline(engine:engine,drag:$drag,dragOwner:$timelineOwner,previewTilt:$previewTilt,offerFine:$offerFine,hover:$hover,visible:active,
                           coveredByFilm:coveredByFilm,viewport:viewport,
                           covered:watchCovered || drawerOpen || nearbyPresented || portraitPanel != nil ||
                               library.showLogin || library.privacy.locked || engine.source?.key != item.key,
                           finished:reveal,onFineGuide:beginFineGuide)
        }.padding(.horizontal,active ? 13 : 0)
    }
    private func beginFineGuide() {
        guard fine,!fineGuideVisible,FineScrubGuide.claim() else { return }
        fineGuideVisible = true
    }
    private var canShowChapters:Bool {
        !remote && !engine.live && !engine.audioOnly && engine.ready && !engine.busy && !engine.requestingPicture &&
            !engine.player.isExternalPlaybackActive && !engine.usingProjection && !engine.storySwitching &&
            engine.source?.key == item.key && !engine.chapters.isEmpty && engine.duration.isFinite &&
            engine.duration > 0 && position != 0 && !watchCovered && !drawerOpen &&
            !controlType.isAccessibilitySize && phase == .active
    }
    private func chrome(_ placement:PlayerSurfacePolicy.PlayButton,viewport:CGRect,width:CGFloat,strip:Bool,coveredByFilm:Bool) -> some View {
        VStack(spacing:0) {
            VStack(spacing:-6) {
                if expanded { Color.clear.frame(height:40).allowsHitTesting(false) }
                else { header(width:width) }
                if position == 2 {
                    timeline(true,viewport:viewport,width:width,coveredByFilm:coveredByFilm)
                    if strip { ChapterStripe(engine:engine,segments:engine.chapters).padding(.top,6) }
                }
            }
            .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { height in
                engine.bulletChrome.top = height
            }
            Spacer(minLength:0)
            VStack(spacing:-6) {
                if position != 2 {
                    if strip { ChapterStripe(engine:engine,segments:engine.chapters).padding(.bottom,6) }
                    timeline(true,viewport:viewport,width:width,coveredByFilm:coveredByFilm)
                }
                bottom(placement,width:width).padding(.leading,placement == .bottom ? 3 : 13).padding(.trailing,3)
                    .opacity(coveredByFilm ? 0 : 1)
                    .allowsHitTesting(!coveredByFilm).accessibilityHidden(coveredByFilm)
            }
            .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { height in
                engine.bulletChrome.bottom = height
            }
        }
    }
    @ViewBuilder private func landscapeAuthor(_ size:CGSize,card:Bool) -> some View {
        let blocked = !expanded || !showing || phase != .active || !engine.inFullScreen || remote ||
            !engine.ready || engine.controlsLocked || engine.inPictureInPicture || loading || card ||
            watchCovered || drawerOpen || preview != nil || controlType.isAccessibilitySize ||
            engine.storyPrompt != nil || engine.feedback != nil || PlayerZoom.zoomed(engine.zoomScale)
        if let y = PlayerOverlayMetrics.authorY(width:Double(size.width),height:Double(size.height),
            topTimeline:position == 2,blocked:blocked) {
            FullPlayerAuthor(item:item,engine:engine,actions:fullActions,reveal:reveal)
                .padding(.top,max(CGFloat(y),CGFloat(engine.bulletChrome.top)+4)).padding(.leading,14)
        }
    }
    private func display(_ size:CGSize,viewport:CGRect,layout:PlayerShots.Layout?,request:PlayerShots.Owner?) -> some View {
        let precise = layout?.strip == true && drag != nil
        let metrics = PlayerOverlayMetrics(width:Double(size.width),height:Double(size.height),full:expanded,
            compact:!expanded || size.height < 320,videoPortrait:engine.verticalVideo)
        let sample = engine.watchSample(style:prompt,allowed:canShowWatch(size))
        let card = engine.nextWatch.visible(sample)
        let available = canShowChapters && preview == nil && size.width >= 180 && size.height >= 100
        let edge = ChapterBar.persistent(position,enabled:persistentChapters,chapters:available,
            full:expanded,landscape:size.width > size.height,controls:showing,locked:false,
            composing:watchCovered,occupied:card != nil || engine.feedback != nil || engine.weakOffer != nil ||
                PlayerZoom.zoomed(engine.zoomScale))
        let placement = PlayerSurfacePolicy.playButton(ready:remote || engine.ready,
            loading:loading,
            preview:preview != nil,feedback:!remote && engine.feedback != nil,expanded:expanded,hideCenter:hideCenter,
            width:Double(size.width),height:Double(size.height),nextCard:card != nil,largeType:controlType.isAccessibilitySize)
        return ZStack {
            if showing { PlayerOverlayFades(metrics:metrics,full:expanded) }
            // Polls use the whole video viewport. Keep all interactive
            // transport controls and both chapter strips above them.
            if !remote,!watchCovered,!drawerOpen,!nearbyPresented,!offerFine,preview == nil,
               phase == .active,let commands {
                commands.transition(.identity)
            }
            if showing {
                chrome(placement,viewport:viewport,width:size.width,strip:available && size.height >= 220 && size.width >= 232,
                       coveredByFilm:precise)
                    .animation(steadyPreview || reduceMotion ? nil : .easeOut(duration:0.13),value:precise)
                    .onDisappear { engine.bulletChrome = BulletChrome() }
                if precise,let layout,let drag {
                    ShotPrecisionPreview(engine:engine,drag:drag,layout:layout,request:request,
                        shots:manifest?.owner == request ? manifest?.shots : nil,
                        chapters:position == 0 ? [] : engine.chapters)
                } else if let preview {
                    bubble(preview,size:size,layout:layout,request:request).offset(y:position == 2 ? 12 : -12)
                }
                else if placement == .center {
                    transportRow(centered:true,diameter:CGFloat(metrics.diameter))
                        .offset(y:position == 2 ? 10 : -10)
                }
            } else if let edge,card == nil || prompt == 1 {
                ChapterStripe(engine:engine,segments:engine.chapters,persistent:edge) {
                    fullActions.openChapters()
                }
            } else if PlayerSurfacePolicy.BottomProgress.visible(bottomProgress,expanded:expanded,controls:showing) {
                VStack(spacing:0) {
                    Spacer(minLength:0)
                    timeline(false,viewport:viewport)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .onChange(of:sample,initial:true) { engine.observeWatch(sample) }
        .overlay(alignment:.topLeading) {
            if metrics.landscape { landscapeAuthor(size,card:card != nil) }
        }
        .overlay(alignment:.topTrailing) {
            if showing,phase == .active,!remote,!watchCovered,!drawerOpen,!nearbyPresented,
               !engine.controlsLocked,!controlType.isAccessibilitySize,!engine.requestingPicture,
               !engine.storySwitching,engine.storyPrompt == nil,engine.recoveryMessage == nil,
               engine.qualityFailure == nil,engine.playbackIssues.signal == nil,engine.weakOffer == nil,
               engine.feedback == nil,engine.error == nil,!PlayerZoom.zoomed(engine.zoomScale),
               card == nil,preview == nil,!expanded || metrics.landscape,size.height >= 182,
               size.width >= (expanded ? 590 : 305),engine.source?.key == item.key {
                PlaybackTransferReadout(engine:engine,compact:true)
                    .frame(maxWidth:expanded ? min(305,size.width-295) : size.width-24,alignment:expanded ? .trailing : .center)
                    .padding(.trailing,12)
                    .padding(.top,max(position == 2 ? 70 : 44,CGFloat(engine.bulletChrome.top)+4))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment:prompt == 1 ? .topTrailing : .bottomTrailing) {
            if let card,let left = sample.seconds {
                nextCard(card,left:left,size:size).transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:card != nil)
        .overlay(alignment:.bottom) {
            if hasPanel,showRelated,hintEnabled,showing,hintVisible,size.width > 650,
               engine.canShowDrawer,preview == nil,!drawerOpen {
                Button { drawerOpen = true } label: {
                    Label("更多推荐",systemImage:"chevron.up").font(.caption.weight(.semibold))
                        .padding(.horizontal,12).frame(height:30).background(.black.opacity(0.38),in:.capsule)
                }
                .simultaneousGesture(DragGesture(minimumDistance:8).onEnded { swipe in
                    if swipe.translation.height < -14 { drawerOpen = true }
                })
                .padding(.bottom,5)
            }
        }
        .task(id:showing && hasPanel && !drawerOpen) {
            hintVisible = true
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
            hintVisible = false
        }
        .overlay(alignment:.bottomTrailing) {
            if !remote,let next = engine.jumpSuggestion,preview == nil,engine.lastSponsorSkip == nil,
               !engine.inPictureInPicture,next.time > engine.clock {
                Button { if !remote { engine.acceptJump(next) } } label: {
                    Label(next.label,systemImage:"forward.end.fill").font(.caption.bold()).lineLimit(1)
                        .padding(.horizontal,13).frame(height:35).background(.black.opacity(0.78),in:.capsule)
                }.padding(.trailing,14).padding(.bottom,expanded ? 84 : 62)
            }
        }
    }
    @ViewBuilder private var restoreButton:some View {
        if !remote,PlayerZoom.zoomed(engine.zoomScale),preview == nil,!drawerOpen,!engine.controlsLocked,
           !engine.inPictureInPicture,engine.storyPrompt == nil,engine.ready {
            Button {
                if let key = engine.source?.key { engine.restoreVideoFrame(for:key) }
                reveal()
            } label: {
                Label(zoomBadge ? String(format:"%.1f× · 还原",engine.zoomScale) : "还原画面",
                      systemImage:"arrow.down.right.and.arrow.up.left")
                    .font(.caption.bold().monospacedDigit()).padding(.horizontal,12)
                    .frame(minHeight:36).background(.black.opacity(0.74),in:.capsule)
            }
            .accessibilityLabel("还原画面")
            .accessibilityValue(String(format:"%.2f",engine.zoomScale))
            .accessibilityIdentifier("pai-reset-zoom")
            .padding(.leading,14).padding(.top,showing ? (position == 2 ? 76 : 48) : 12)
        }
    }

    // VideoPlaybackViewModel.loadVideoshot. The consumer exists only while
    // the current gesture has room to display an image. One successful
    // manifest can serve hover, ordinary scrub and precise scrub.
    private var shotOwner:PlayerShots.Owner? {
        guard preview != nil,showShots,phase == .active,!watchCovered,!drawerOpen,
              !library.privacy.locked,!library.showLogin,library.activeVideo === engine,
              !remote,!engine.offline,!engine.live,!engine.audioOnly,engine.ready,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.controlsLocked,
              !engine.storySwitching,engine.storyPrompt == nil,engine.error == nil,
              let source = engine.source,let current = engine.player.currentItem else { return nil }
        return PlayerShots.Owner(shown:item,source:source,scope:library.historyScope,
            engine:ObjectIdentifier(engine),item:ObjectIdentifier(current),pair:engine.logPair,
            output:engine.outputRevision,duration:engine.duration)
    }
    private func loadShots(_ request:PlayerShots.Owner?) async {
        guard let request,!Task.isCancelled,manifest?.owner != request,shotOwner == request else { return }
        guard let data = try? await Service.shared.scopedRequest(.getVideoshot,request.fields,scope:request.scope),
              !Task.isCancelled,shotOwner == request,
              let next = PlayerShots(data,duration:request.duration) else { return }
        manifest = ShotManifest(owner:request,shots:next)
    }
    var body:some View {
        GeometryReader { geo in
            let strip = filmstrip && fine && drag?.fine == true && !remote && !watchCovered &&
                !drawerOpen && !engine.usingProjection && !engine.player.isExternalPlaybackActive &&
                engine.dlna.sessionID == nil && engine.source?.key == item.key && phase == .active
            let layout = preview == nil ? nil : PlayerShots.Layout(size:geo.size,strip:strip)
            let request = layout == nil ? nil : shotOwner
            display(geo.size,viewport:geo.frame(in:.global),layout:layout,request:request)
            .modifier(OfflinePlaylistGesture(engine:engine,key:item.key,size:geo.size,
                enabled:swipeUpMore && expanded && !showing && !drawerOpen && !watchCovered &&
                    !nearbyPresented && portraitPanel == nil && phase == .active && preview == nil &&
                    drag == nil && !remote && !voiceOver && engine.cachedListVisit != nil,open:parts))
            // Keep the system menu/share presenter attached across auto-hide.
            .overlay(alignment:.top) {
                if expanded {
                    FullPlayerHeader(engine:engine,item:item,size:geo.size,hasPanel:hasPanel,
                        mini:mini != nil,preferPicture:preferPicture,showing:showing,
                        metadataVisible:!watchCovered && !drawerOpen && preview == nil,
                        ordered:fullEntries(geo.size),actions:fullActions,
                        backLabel:backLabel,exit:exit,reveal:reveal,captions:captions,nearby:openNearby)
                        .opacity(showing ? 1 : 0).allowsHitTesting(showing).accessibilityHidden(!showing)
                }
            }
            .overlay(alignment:.topLeading) { restoreButton }
            .onChange(of:geo.size) { _,next in
                guard next.width > 1,next.height > 1 else { return }
                if !expanded && !engine.verticalVideo { engine.resetZoom() }
                else if PlayerZoom.zoomed(engine.zoomScale) {
                    engine.panZoom(dx:0,dy:0,width:Double(next.width),height:Double(next.height))
                }
            }
            .overlay {
                if preview == nil,remote,engine.surfaceBuffering {
                    ProgressView().tint(.white).accessibilityLabel("电视缓冲中").allowsHitTesting(false)
                } else if preview == nil,!remote {
                    PlayerFeedbackLayer(engine:engine)
                        .offset(y:showing && geo.size.height > 250 ? -57 : 0)
                }
            }
            .foregroundStyle(.white).tint(.white).buttonStyle(.plain)
            .shadow(color:.black.opacity(0.45),radius:2,y:1)
            .animation(reduceMotion ? nil : .easeOut(duration:0.16),value:showing)
            .onChange(of:engine.controlsPulse) {
                if visible && engine.surfacePlaying && !voiceOver { visible = false } else { reveal() }
            }
            .onChange(of:engine.feedback?.fingerAdjusting == true) { _,adjusting in
                guard adjusting,engine.surfacePlaying,!voiceOver,!focus,preview == nil else { return }
                visible = false
            }
            .onChange(of:engine.ready) { reveal() }
            .onChange(of:focus) { if focus { reveal() } }
            .onChange(of:engine.surfacePlaying) { reveal() }
            .onChange(of:phase) { if phase != .active { hover = nil } }
            .onChange(of:engine.dlna.sessionID) {
                hover = nil
                drag = nil
                fineGuideVisible = false
                offerFine = false
                reveal()
            }
            .onChange(of:expanded) {
                if !expanded && !engine.verticalVideo { engine.resetZoom() }
                reveal()
            }
            .onChange(of:preview != nil) {
                if preview == nil { reveal() }
            }
            .task(id:"\(revision)-\(delay ?? -1)") {
                guard let delay else { return }
                do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                if !Task.isCancelled { visible = false }
            }
            .task(id:fineGuideVisible) {
                guard fineGuideVisible else { return }
                do { try await Task.sleep(for:.seconds(FineScrubGuide.duration)) } catch { return }
                if !Task.isCancelled { fineGuideVisible = false }
            }
            .task(id:request) { await loadShots(request) }
        }
        .sheet(isPresented:$nearbyPresented,onDismiss:reveal) {
            NearbyPanel().environment(library)
        }
        .sheet(item:$portraitPanel,onDismiss:reveal) { panel in
            switch panel {
            case .editor: PortraitMenuEditor(available:portraitAvailable)
            case .settings:
                NavigationStack {
                    PlaybackGestures()
                        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { portraitPanel = nil } } }
                }
            case .sponsor:
                NavigationStack {
                    SponsorBlockSettings()
                        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { portraitPanel = nil } } }
                }
            }
        }
        .onChange(of:savedSponsor,initial:true) {
            portraitSponsor = SponsorBlock.config()
        }
        .onChange(of:library.historyScope) { nearbyPresented = false; portraitPanel = nil; manifest = nil; hover = nil }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked { nearbyPresented = false; portraitPanel = nil; manifest = nil; hover = nil }
        }
        .onChange(of:privateMode) { if privateMode { nearbyPresented = false } }
        .confirmationDialog("开启上滑精准时间轴？",isPresented:$offerFine,titleVisibility:.visible) {
            Button("开启") {
                FineScrubGuide.markShown()
                fine = true
            }
            Button("暂不",role:.cancel) {}
        } message: {
            Text("在进度条上按住并上滑，可更精细地定位。")
        }
    }
}

struct FoldedPlayer<Settings:View>: View {
    let engine: Transport
    let unfold: () -> Void
    let close: () -> Void
    let home: () -> Void
    @ViewBuilder let settings: () -> Settings
    private var action:InlinePresentationPolicy.Action {
        if engine.dlna.active { return engine.surfaceWillPause ? .pause : .resume }
        return InlinePresentationPolicy.action(willPause:engine.surfaceWillPause,
            position:engine.surfaceClock,duration:engine.surfaceDuration)
    }
    private var playLabel:String {
        switch action {
        case .pause:return "暂停"
        case .resume:return "继续播放"
        case .replay:return "重新播放"
        case .start:return "立即播放"
        }
    }
    private func perform(_ session:UUID?,key:String?) {
        guard let key,key == engine.source?.key,session == engine.dlna.sessionID,
              engine.ready,!engine.controlsLocked,!engine.storySwitching,engine.storyPrompt == nil,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.inFullScreen else { return }
        if session != nil || action == .pause {
            engine.surfaceToggle(session:session)
        } else {
            // This explicit command owns playback. Expansion must not also
            // issue a delayed automatic resume for the previous fold.
            engine.discardInlinePause()
            unfold()
            engine.play()
        }
    }
    var body: some View {
        let session = engine.dlna.sessionID
        let key = engine.source?.key
        HStack(spacing:3) {
            Button(action:close) { Image(systemName:"chevron.backward").frame(width:44,height:44) }.accessibilityLabel("返回")
            Button(action:home) { Image(systemName:"house").frame(width:44,height:44) }.accessibilityLabel("首页")
            Button(action:unfold) {
                HStack {
                    Image(systemName:"chevron.down")
                    VStack(alignment:.leading,spacing:3) {
                        if engine.dlna.active { CastSurfaceStatus(engine:engine) }
                        else { Text(engine.source?.title ?? "视频").font(.subheadline.bold()).lineLimit(1) }
                        let duration = session != nil && engine.surfaceDuration <= 0 ? "--:--" : Format.clock(Int(engine.surfaceDuration))
                        Text(Format.clock(Int(engine.surfaceClock)) + " / " + duration)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.accessibilityLabel("展开播放器").accessibilityIdentifier("pai-unfold")
            Button { perform(session,key:key) } label: {
                Image(systemName:action == .pause ? "pause.fill" : (action == .replay ? "arrow.counterclockwise" : "play.fill"))
                    .frame(width:44,height:44)
            }
            .accessibilityLabel(playLabel).accessibilityIdentifier("pai-fold-play")
            .disabled(session != nil && engine.dlna.busy)
            settings().frame(width:44,height:44)
        }
        .buttonStyle(.plain).padding(.horizontal,6)
        .frame(height:InlinePresentationPolicy.bar)
        .background(Color.canvas)
        .frame(maxHeight:.infinity,alignment:.top)
    }
}

struct PlayerChapters: View {
    // A lazy horizontal scroll view has no intrinsic cross-axis length.
    // Give it the two-line card height at the current Dynamic Type size.
    @ScaledMetric(relativeTo:.subheadline) private var stripHeight:CGFloat = 64
    let engine: Transport
    let chapters: [Chapter]
    var body: some View {
        let origin = engine.chapterListOrigin
        let list = NativeChapterList(chapters,duration:engine.surfaceDuration)
        let active = list.current(engine.surfaceClock)?.id
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("视频章节",systemImage:"list.bullet.rectangle").font(.subheadline.weight(.semibold))
                Text("\(list.rows.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                ChapterPlacementMenu()
                step(false,list:list,origin:origin)
                step(true,list:list,origin:origin)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment:.top,spacing:9) {
                        ForEach(list.rows) { row in
                            Button { engine.selectChapter(row,list:list,from:origin) } label: {
                                card(row,playing:active == row.id)
                            }.buttonStyle(.plain).id(row.id)
                                .disabled(origin == nil)
                                .accessibilityLabel(row.chapter.text).accessibilityValue(row.range)
                                .accessibilityIdentifier("pai-chapter-card-\(row.from)")
                                .accessibilityAddTraits(active == row.id ? .isSelected : [])
                        }
                    }
                }
                .frame(height:max(64,stripHeight),alignment:.top)
                .scrollIndicators(.hidden)
                .onChange(of:active,initial:true) {
                    if let active { proxy.scrollTo(active,anchor:.center) }
                }
            }
        }
    }
    private func step(_ forward:Bool,list:NativeChapterList,origin:NativeChapterList.Origin?) -> some View {
        let next = list.adjacent(engine.surfaceClock,forward:forward)
        return Button { if let next { engine.selectChapter(next,list:list,from:origin) } } label: {
            Image(systemName:forward ? "forward.end.fill" : "backward.end.fill")
                .font(.footnote).frame(width:36,height:44).contentShape(.rect)
        }.disabled(next == nil || origin == nil)
            .accessibilityLabel(forward ? "下一章" : "上一章")
            .accessibilityValue(next?.chapter.text ?? "")
            .accessibilityIdentifier(forward ? "pai-chapter-next" : "pai-chapter-previous")
    }
    private func card(_ row:NativeChapterList.Row, playing:Bool) -> some View {
        let chapter = row.chapter
        return HStack(spacing:8) {
            if !engine.offline,!chapter.image.isEmpty {
                Cover(chapter.image).frame(width:64,height:40).clipShape(.rect(cornerRadius:7))
            }
            VStack(alignment:.leading,spacing:6) {
                Text(chapter.text).font(.subheadline.weight(.medium)).lineLimit(1)
                HStack(spacing:4) {
                    if playing { Image(systemName:"waveform") }
                    Text(row.range).monospacedDigit().lineLimit(1)
                }.font(.caption2).foregroundStyle(playing ? Color.accentColor : Color.secondary)
            }.frame(minWidth:112,idealWidth:136,maxWidth:210,alignment:.leading)
        }
        .padding(10)
        .background(playing ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.09),in:.rect(cornerRadius:12))
        .overlay(alignment:.bottom) {
            if playing {
                ProgressView(value:row.fraction(engine.surfaceClock)).padding(.horizontal,9).accessibilityHidden(true)
            }
        }
    }
}

// VideoShareCardService.renderVideoShareCardBitmap. All coordinates are pixels,
// independent of the current screen, appearance, dynamic type or display scale.
@MainActor enum PlayerShareCard {
    private static let qrContext = CIContext(options:[.cacheIntermediates:false])
    private static let textWidth:Double = 804 // 1080 - 2*56 - 136 - 28

    static func render(title:String,meta:String,cover:UIImage,url:URL) throws -> Data {
        guard title.utf8.count <= 4096,meta.utf8.count <= 4608,!title.utf8.contains(0),!meta.utf8.contains(0),
              cover.size.width.isFinite,cover.size.height.isFinite,cover.size.width > 0,cover.size.height > 0,
              let pixels = cover.cgImage,pixels.width > 0,pixels.height > 0,
              pixels.width <= 16384,pixels.height <= 16384,pixels.width*pixels.height <= 32_000_000
        else { throw Failure("分享卡片的文字或封面无效") }
        let code = try qr(url)
        let rows = try titleLines(title)
        let detail = meta.components(separatedBy:.newlines).joined(separator:" ").trimmingCharacters(in:.whitespaces)
        let metaLine:CTLine? = detail.isEmpty ? nil : shortened(detail,attributes:attributes(size:36,white:122))
        let titleBlock = rows.count * 64
        let header = titleBlock + (metaLine == nil ? 0 : 18 + 52)
        let coverTop = 56 + 48 + header + (metaLine == nil ? 36 : 28)
        let bounds = CGRect(x:0,y:0,width:1080,height:CGFloat(coverTop+544+56))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let card = UIGraphicsImageRenderer(size:bounds.size,format:format).image { output in
            let context = output.cgContext
            UIColor.white.setFill()
            context.fill(bounds)
            for (index,line) in rows.enumerated() {
                draw(line,in:context,baseline:104 + index*64)
            }
            if let metaLine { draw(metaLine,in:context,baseline:104 + titleBlock + 18) }

            // drawRoundedBitmap maps the complete source to this 16:9 box.
            // UIImage.draw also applies the original orientation before scaling.
            context.saveGState()
            let box = CGRect(x:56,y:CGFloat(coverTop),width:968,height:544)
            UIBezierPath(roundedRect:box,cornerRadius:28).addClip()
            context.interpolationQuality = .high
            cover.draw(in:box)
            context.restoreGState()

            context.saveGState()
            let top = 56 + max(0,(header-136)/2)
            let plate = CGRect(x:888,y:CGFloat(top),width:136,height:136)
            UIColor.white.setFill()
            UIBezierPath(roundedRect:plate,cornerRadius:18).fill()
            context.interpolationQuality = .none
            context.setShouldAntialias(false)
            let inset = (136-code.side)/2
            let target = CGRect(x:CGFloat(888+inset),y:CGFloat(top+inset),
                                width:CGFloat(code.side),height:CGFloat(code.side))
            UIImage(cgImage:code.image).draw(in:target)
            context.restoreGState()
        }
        guard let data = card.jpegData(compressionQuality:0.92),!data.isEmpty else {
            throw Failure("未能生成分享卡片")
        }
        return data
    }

    private static func attributes(size:CGFloat,white:CGFloat) -> [NSAttributedString.Key:Any] {
        [.font:UIFont.systemFont(ofSize:size,weight:size == 52 ? .bold : .regular),
         .foregroundColor:UIColor(white:white/255,alpha:1)]
    }
    private static func shortened(_ text:String,attributes:[NSAttributedString.Key:Any]) -> CTLine {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:attributes) as CFAttributedString)
        let dots = CTLineCreateWithAttributedString(NSAttributedString(string:"…",attributes:attributes) as CFAttributedString)
        return CTLineCreateTruncatedLine(line,textWidth,.end,dots) ?? dots
    }
    private static func titleLines(_ raw:String) throws -> [CTLine] {
        let style = attributes(size:52,white:31)
        let clean = raw.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"\r\n",with:"\n")
        let source = NSAttributedString(string:clean.isEmpty ? " " : clean,attributes:style)
        let typesetter = CTTypesetterCreateWithAttributedString(source as CFAttributedString)
        var rows:[CTLine] = []
        var start = 0
        while start < source.length && rows.count < 3 {
            let count = CTTypesetterSuggestLineBreak(typesetter,start,textWidth)
            guard count > 0,count <= source.length-start else { throw Failure("无法排版视频标题") }
            if rows.count == 2 && start+count < source.length {
                let rest = (source.string as NSString).substring(from:start)
                let pieces = rest.components(separatedBy:.newlines)
                let last = pieces.count > 1 ? pieces[0] + "…" : rest
                rows.append(shortened(last,attributes:style))
                break
            }
            rows.append(CTTypesetterCreateLine(typesetter,CFRange(location:start,length:count)))
            start += count
        }
        return rows
    }
    private static func draw(_ line:CTLine,in context:CGContext,baseline:Int) {
        context.saveGState()
        context.clip(to:CGRect(x:56,y:CGFloat(baseline-52),width:CGFloat(textWidth),height:68))
        context.translateBy(x:56,y:CGFloat(baseline))
        context.scaleBy(x:1,y:-1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line,context)
        context.restoreGState()
    }

    private static func qr(_ url:URL) throws -> (image:CGImage,side:Int) {
        let address = url.absoluteString
        // QR contains only the canonical public video link. Never encode a
        // playback resource, signed cover address, user info or other fields.
        let pattern = #"^https://www\.bilibili\.com/video/BV[A-Za-z0-9]{10}(?:\?(?:p=[1-9][0-9]{0,18}(?:&t=[0-9]{1,8}(?:\.[0-9]{1,3})?)?|t=[0-9]{1,8}(?:\.[0-9]{1,3})?))?$"#
        guard address.utf8.count <= 84,address.range(of:pattern,options:.regularExpression) != nil,
              let components = URLComponents(url:url,resolvingAgainstBaseURL:false)
        else { throw Failure("分享地址不适用于视频卡片") }
        for field in components.queryItems ?? [] {
            if field.name == "t" {
                guard let seconds = Double(field.value ?? ""),(0...31_536_000).contains(seconds)
                else { throw Failure("分享时间无效") }
            } else {
                guard field.name == "p",let page = Int(field.value ?? ""),page > 0 else { throw Failure("分享分 P 无效") }
            }
        }
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(address.utf8)
        generator.correctionLevel = "M"
        guard let output = generator.outputImage,
              let image = qrContext.createCGImage(output,from:output.extent),
              image.width == image.height,(21...39).contains(image.width) else {
            throw Failure("无法为视频生成清晰的二维码")
        }
        // QR v1...v5 has 21,25,...,37 modules. Core Image can include a
        // one-module border. Reserve at least four white modules per side
        // and never interpolate the matrix to a fractional pixel scale.
        let modules = image.width
        let nativeBorder = modules % 4 == 3 ? 1 : 0
        let factor = min(120/modules,136/(modules+8-2*nativeBorder))
        guard (modules-2*nativeBorder)%4 == 1,factor >= 3 else { throw Failure("二维码内容过长") }
        return (image,modules*factor)
    }
}
