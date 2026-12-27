// GPL-3.0 · BiliPai portrait / expanded controls, chapter progress and Videoshot.
import SwiftUI
import AVKit
import UIKit
import CoreText
import CoreImage.CIFilterBuiltins

private extension PlayerShots.Frame {
    func crop(_ image:CGImage,aspect:Double?) -> CGImage? {
        guard let rect = sourceRect(sheetWidth:image.width,sheetHeight:image.height,aspect:aspect) else { return nil }
        return image.cropping(to:rect)
    }
}

private struct ShotFilmstrip: View {
    let shots: PlayerShots
    let target,width: Double
    let aspect:Double?
    let loop:AbLoop
    @State private var sheets: [URL:UIImage] = [:]

    var body:some View {
        let tiles = shots.tiles(at:target,width:width,videoAspect:aspect)
        let dimensions = shots.dimensions(width,videoAspect:aspect)
        let h = dimensions.height
        let center = width / 2
        let ordered = tiles.sorted { lhs,rhs in
            let left = lhs.left + lhs.width / 2 - center
            let right = rhs.left + rhs.width / 2 - center
            return abs(left) < abs(right)
        }
        let needed = Array(ordered.reduce(into:[URL]()) { addresses, tile in
            if !addresses.contains(tile.frame.url) { addresses.append(tile.frame.url) }
        }.prefix(6))
        ZStack(alignment:.topLeading) {
            Color.black.opacity(0.6)
            ForEach(tiles) { tile in
                if let page = sheets[tile.frame.url]?.cgImage,let cell = tile.frame.crop(page,aspect:aspect) {
                    Image(decorative:cell,scale:1).resizable().scaledToFill()
                        .frame(width:dimensions.width,height:h).clipped()
                        .frame(width:max(1,tile.width-0.75),height:h,alignment:.leading)
                        .clipped().offset(x:tile.left)
                }
            }
            LinearGradient(colors:[.black.opacity(0.55),.clear,.clear,.black.opacity(0.55)],
                           startPoint:.leading,endPoint:.trailing)
            if loop.hasAnyPoint {
                Canvas { context,_ in
                    LoopTrack.filmstrip(loop,duration:shots.duration,target:target,step:shots.sampleStep,
                                        unit:dimensions.width,width:width)
                        .paint(&context,width:width,mid:h/2,thickness:4)
                }
            }
            Capsule().fill(.white).frame(width:2.5,height:h).offset(x:width/2-1.25)
        }
        .frame(width:width,height:h)
        .clipShape(.rect(cornerRadius:8))
        .opacity(needed.contains(where:{sheets[$0] != nil}) ? 1 : 0)
        .task(id:needed) {
            sheets = sheets.filter { needed.contains($0.key) }
            do { try await Task.sleep(for:.milliseconds(70)) } catch { return }
            for url in needed where sheets[url] == nil {
                if Task.isCancelled { return }
                let image = await CardImages.shared.image(url,pixels:2048)
                if !Task.isCancelled,let image { sheets[url] = image }
            }
        }
    }
}

private struct ShotTile: View {
    let frame: PlayerShots.Frame
    let aspect: Double?
    let available: CGSize
    @State private var sprite: UIImage?
    @State private var loaded: URL?
    private var tile: CGImage? {
        guard loaded == frame.url, let image = sprite?.cgImage else { return nil }
        return frame.crop(image,aspect:aspect)
    }
    var body: some View {
        Group {
            if let tile {
                Image(decorative:tile,scale:1).resizable().scaledToFit()
                    .frame(maxWidth:min(168,max(1,available.width-32)),
                           maxHeight:min(tile.height > tile.width ? 224 : 99,max(1,available.height-140)))
                    .clipShape(.rect(cornerRadius:8))
            } else { Color.clear.frame(width:0,height:0) }
        }
        .task(id:frame.url) {
            // Ignore short-lived sprites crossed during a fast swipe.
            do { try await Task.sleep(for:.milliseconds(80)) } catch { return }
            let url = frame.url
            guard let next = await CardImages.shared.image(url,pixels:2048), !Task.isCancelled else { return }
            sprite = next
            loaded = url
        }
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
    let engine: Transport
    @Binding var drag: TimelineDrag?
    @Binding var dragOwner:UUID?
    @Binding var offerFine: Bool
    @Binding var hover:Double?
    @AppStorage("playerFineScrub") private var fine = true
    @AppStorage("playerRelativeDrag") private var relative = false
    @AppStorage("playerSnap") private var snap = true
    let visible: Bool
    let finished: () -> Void
    let onFineGuide: () -> Void
    @AppStorage("chapterPosition") private var position = 1
    @Environment(\.scenePhase) private var phase
    @GestureState private var dragging = false
    private struct Target:Equatable {
        let engine:ObjectIdentifier
        let key:String?
        let session:UUID?
        let local:Bool
        let item:ObjectIdentifier?
        let revision:UInt?
        let output:UUID?
        let fullscreen:Bool
    }
    private struct Contact {
        let id = UUID()
        let target:Target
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
            revision:local ? engine.seekRevision : nil,output:local ? engine.outputRevision : nil,
            fullscreen:local && engine.inFullScreen)
    }
    private func clear(_ id:UUID?,lift:Bool) {
        guard let id,contact?.id == id else { return }
        scrub?.end()
        scrub = nil
        if dragOwner == id {
            drag = nil
            hover = nil
            dragOwner = nil
        }
        // Keep the contact latched after cancellation. The same finger
        // cannot start seeking again when a new item appears underneath it.
        if lift { contact = nil }
    }
    private func valid(_ touch:Contact) -> Bool {
        contact?.id == touch.id && dragOwner == touch.id && drag != nil && touch.target == target &&
            canAdjust && (!touch.target.local || (phase == .active && !engine.inPictureInPicture &&
            !engine.requestingPicture && !engine.controlsLocked)) && (scrub?.accepts(engine) ?? true)
    }
    private var canAdjust:Bool {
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
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace:.local) { event in
                switch event {
                case .active(let point):
                    guard visible,canAdjust,!remote,key == engine.source?.key else { hover = nil; return }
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
                        guard canAdjust,key != nil,source == target,
                              let preview = TimelineDrag(origin:engine.surfaceClock,x:event.startLocation.x,width:width,
                                                         duration:engine.surfaceDuration,relative:relative) else { return }
                        let touch = Contact(target:source,began:event.time,point:event.startLocation)
                        contact = touch
                        dragOwner = touch.id
                        drag = preview
                    }
                    guard let contact,contact.matches(event) else { return }
                    guard valid(contact) else { clear(contact.id,lift:false); return }
                    hover = nil
                    // A zero-distance tap, hover, remote TV seek or a VoiceOver
                    // adjustment must not put local danmaku into scrub mode.
                    if source.local,scrub == nil,event.translation != .zero {
                        scrub = TimelineBulletScrub(engine)
                    }
                    movedAt = ProcessInfo.processInfo.systemUptime
                    drag?.update(x:event.location.x,up:-event.translation.height,allowFine:fine,snap:snap && !remote,chapters:chapters,peaks:remote ? [] : engine.highlights)
                    if fine, let current = drag, !current.fine, current.chapter == nil { onFineGuide() }
                }
                .onEnded { event in
                    guard let contact,contact.matches(event) else { return }
                    defer { clear(contact.id,lift:true) }
                    guard valid(contact) else { return }
                    drag?.update(x:event.location.x,up:-event.translation.height,allowFine:fine,snap:snap && !remote,chapters:chapters,peaks:remote ? [] : engine.highlights)
                    if let position = drag?.commit,scrub?.accepts(engine) ?? true {
                        engine.surfaceSeek(position,session:contact.target.session)
                        if !fine,drag?.shouldOfferFineScrubbingOnRelease == true { offerFine = true }
                    }
                    finished()
                })
        }
        .onChange(of:dragging) {
            if !dragging { clear(contact?.id,lift:true) }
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
        .onChange(of:phase != .active || engine.inPictureInPicture || engine.requestingPicture || engine.controlsLocked) {
            if let contact,contact.target.local,!valid(contact) { clear(contact.id,lift:false) }
        }
        .onChange(of:engine.dragPreview != nil) { if engine.dragPreview != nil { hover = nil } }
        .onDisappear { clear(contact?.id,lift:true); if dragOwner == nil { hover = nil } }
        .frame(height:visible ? 30 : 2)
        .allowsHitTesting(adjustable)
        .disabled(!adjustable)
        .accessibilityElement()
        .accessibilityLabel(remote ? "电视播放进度" : "播放进度")
        .accessibilityValue(Text(Format.clock(Int(time)) + " / " + Format.clock(Int(total)) + (remote ? "" : LoopTrack.voice(engine.abLoop))))
        .accessibilityAdjustableAction { direction in
            guard canAdjust,session == engine.dlna.sessionID,key == engine.source?.key else { return }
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
    let enhance:() -> Void
    let choose:(FullscreenMenu.Item) -> Void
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

// LandscapeUpInfo is informational only. The badge never intercepts an
// adjustment gesture and the original offline player never loads a remote image.
private struct FullPlayerAuthor:View {
    let item:Media
    let engine:Transport
    @Environment(Library.self) private var library
    var body:some View {
        let name = item.name.trimmed
        if item.kind == .video,item.episode == 0,!name.isEmpty,!library.privacy.locked,
           library.activeVideo === engine,engine.source?.key == item.key {
            HStack(spacing:8) {
                if !engine.offline,let face = CreatorAppearance.image(item.avatar) {
                    Cover(face.absoluteString,symbol:"person.fill")
                        .frame(width:28,height:28).clipShape(.circle)
                } else {
                    Image(systemName:"person.crop.circle.fill").font(.system(size:24))
                        .frame(width:28,height:28)
                }
                Text(name).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth:120,alignment:.leading)
            }
            .fixedSize(horizontal:true,vertical:false)
            .padding(.horizontal,8).padding(.vertical,6)
            .background(.black.opacity(0.50),in:Capsule())
            .accessibilityElement(children:.ignore).accessibilityLabel(Text("UP 主 "+name))
            .accessibilityIdentifier("pai-landscape-owner")
            .allowsHitTesting(false)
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
    private func audioButton(_ visit:FullscreenMenu.Visit,_ id:Int,_ title:String) -> some View {
        Button {
            guard canSelectTrack(visit),id != engine.audioRequest else { return }
            reveal()
            if id == Pai.autoAudio {
                if engine.ordinaryAudio { engine.changeAudio(id) }
            } else { engine.selectSound(id) }
        } label: {
            if id == engine.audioRequest { Label(title,systemImage:"checkmark") }
            else { Text(verbatim:title) }
        }.disabled(id == engine.audioRequest)
    }
    @ViewBuilder private func trackItem(_ entry:FullscreenMenu.Item,_ visit:FullscreenMenu.Visit) -> some View {
        switch entry {
        case .cdn:
            let rows = engine.cdnOptions
            if !rows.isEmpty {
                Menu {
                    ForEach(rows) { row in
                        Button {
                            guard canSelectTrack(visit),!row.current,engine.cdnOptions.contains(row) else { return }
                            reveal()
                            engine.chooseCDN(row)
                        } label: {
                            if row.current { Label(row.title,systemImage:"checkmark") }
                            else { Text(verbatim:row.title) }
                        }.disabled(row.current)
                    }
                } label: { Label(entry.title,systemImage:"network") }
                .accessibilityIdentifier("pai-fullscreen-cdn")
            }
        case .codec:
            if engine.codecOptions.count > 1 {
                Menu {
                    ForEach(engine.codecOptions,id:\.rawValue) { codec in
                        Button {
                            guard canSelectTrack(visit),engine.codecOptions.contains(codec) else { return }
                            reveal()
                            engine.changeCodec(codec)
                        } label: {
                            if codec == engine.currentCodec { Label(codec.title,systemImage:"checkmark") }
                            else { Text(verbatim:codec.title) }
                        }.disabled(codec == engine.currentCodec)
                    }
                } label: { Label(entry.title + " · " + (engine.codecName ?? "自动"),systemImage:"film.stack") }
                .accessibilityIdentifier("pai-fullscreen-codec")
            }
        case .audioQuality:
            if !engine.audioOptions.isEmpty {
                Menu {
                    if engine.ordinaryAudio { audioButton(visit,Pai.autoAudio,"自动") }
                    ForEach(engine.audioOptions) { option in
                        audioButton(visit,option.id,engine.audioActionLabel(option))
                    }
                } label: { Label(entry.title + " · " + (engine.audioName ?? "当前音轨"),systemImage:"waveform") }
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
            if visit.aid > 0,!privateMode {
                Button {
                    guard menuVisit == visit,!privateMode else { return }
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
                control(slot).labelStyle(.iconOnly).frame(width:40,height:40).contentShape(Rectangle())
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
    @AppStorage("playerDrawerHint") private var hintEnabled = true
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
    var openPortraitFeed:(() -> Void)? = nil
    var watchCovered = false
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
    @AppStorage("playerFineScrub") private var fine = true
    @State private var fineGuideVisible = false
    @State private var offerFine = false
    @State private var shots: PlayerShots?
    @State private var requestedShots = false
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
                if compact {
                    if !remote {
                        Button(engine.userMuted ? "取消静音" : "静音") { engine.setUserMute(!engine.userMuted) }
                        Button("字幕与语言",action:captions)
                    }
                    if let share = fullActions.share {
                        Button("分享视频",systemImage:"square.and.arrow.up",action:share)
                    } else if let url = item.link { ShareLink(item:url) { Label("分享视频",systemImage:"square.and.arrow.up") } }
                }
                if !privateMode,PlayerNearbyUI.available(engine,key:item.key,library:library) {
                    Button(PlayerNearbyUI.title,systemImage:PlayerNearbyUI.icon,action:openNearby)
                        .accessibilityIdentifier("pai-inline-nearby")
                    if let order = engine.nearbyVideoOrder { NearbyOrderMenu(engine:engine,order:order) }
                }
                if !remote,item.kind == .video {
                    if let capture = fullActions.capture {
                        Button("截取当前画面",systemImage:"camera.viewfinder",action:capture)
                    }
                    Button(action:fullActions.enhance) { Label("画质增强",systemImage:"wand.and.stars") }
                        .accessibilityIdentifier("pai-enhance")
                }
                if !remote {
                    MirrorMenu(engine:engine)
                    Button(action:sponsor) { Label("标记社区片段",systemImage:"plus.rectangle.on.rectangle") }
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
            } label: { Image(systemName:"ellipsis").frame(width:40,height:40) }
                .accessibilityLabel("更多播放操作")
        }.padding(.horizontal,5)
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
        if engine.episodeGuide.available {
            Button("选集",action:parts).font(.caption.bold()).frame(minHeight:34)
        }
        if expanded,!remote {
            Button { danmaku.toggle(); reveal() } label: {
                Text("弹").font(.callout.bold()).opacity(danmaku ? 1 : 0.55)
            }.accessibilityLabel(danmaku ? "关闭弹幕" : "开启弹幕")
        }
    }
    private func bottom(_ placement:PlayerSurfacePolicy.PlayButton,width:CGFloat) -> some View {
        let bar = PlayerSurfacePolicy.BottomBar(placement,width:width,largeType:controlType >= .xxLarge)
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
            if bar.menuSkips || (bar.menuRate && !expanded && !remote) ||
                (bar.menuActions && ((expanded && !remote) || engine.episodeGuide.available || (!expanded && hasQuality))) {
                Menu {
                    if bar.menuSkips {
                        skipButton(forward:false)
                        skipButton(forward:true)
                    }
                    if bar.menuActions {
                        if engine.episodeGuide.available { Button("选集",action:parts) }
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
            button(expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                   expanded ? "退出全屏" : "全屏播放") { if !expanded { portraitAction = false }; expanded.toggle() }
                .accessibilityIdentifier("pai-expand")
        }
    }
    private func bubble(_ target: Double, size: CGSize) -> some View {
        let delta = Int((target - engine.surfaceClock).rounded())
        let chapter = remote ? nil : ChapterBar.current(at:target,chapters:engine.chapters)
        return VStack(spacing:4) {
            if !remote,showShots,!engine.offline,filmstrip,size.height >= 206,let shots {
                ShotFilmstrip(shots:shots,target:target,width:min(860,max(1,size.width - 48)),
                              aspect:engine.videoPresentationAspect,loop:engine.abLoop)
            } else if !remote,showShots, !engine.offline, size.height >= 260, let image = shots?.frame(at:target) {
                ShotTile(frame:image,aspect:engine.videoPresentationAspect,available:size)
            }
            HStack(spacing:8) {
                Text(Format.clock(Int(target))).bold()
                Text("\(delta > 0 ? "+" : "")\(delta) 秒").foregroundStyle(.white.opacity(0.8))
            }.font(.subheadline.monospacedDigit())
            if let hint = drag?.hint(allowFine:fine,showGuide:fineGuideVisible) {
                Text(hint).lineLimit(1).font(.caption.weight(.medium))
            } else if let chapter {
                Text(chapter.text).lineLimit(1).font(.caption)
            }
        }
        .frame(maxWidth:!remote && filmstrip && shots != nil && size.height >= 206 ? min(860,max(1,size.width-48)) : 186).padding(9)
        .playerMaterial(RoundedRectangle(cornerRadius:18,style:.continuous))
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
    private func timeline(_ active:Bool,width:CGFloat = 0) -> some View {
        let slot = ChapterBar.buttonWidth(width:width,choice:position,hasChapters:!remote && !engine.chapters.isEmpty,
                                          large:controlType >= .xxLarge)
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
            }
            PlayerTimeline(engine:engine,drag:$drag,dragOwner:$timelineOwner,offerFine:$offerFine,hover:$hover,visible:active,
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
    private func chrome(_ placement:PlayerSurfacePolicy.PlayButton,width:CGFloat,strip:Bool) -> some View {
        VStack(spacing:0) {
            VStack(spacing:-6) {
                if expanded { Color.clear.frame(height:40).allowsHitTesting(false) }
                else { header(width:width) }
                if position == 2 {
                    timeline(true,width:width)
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
                    timeline(true,width:width)
                }
                bottom(placement,width:width).padding(.leading,placement == .bottom ? 3 : 13).padding(.trailing,3)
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
            FullPlayerAuthor(item:item,engine:engine)
                .padding(.top,CGFloat(y)).padding(.leading,14)
                .allowsHitTesting(false)
        }
    }
    private func display(_ size:CGSize) -> some View {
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
            if showing {
                PlayerOverlayFades(metrics:metrics,full:expanded)
                chrome(placement,width:size.width,strip:available && size.height >= 220 && size.width >= 232)
                    .onDisappear { engine.bulletChrome = BulletChrome() }
                if let preview { bubble(preview,size:size).offset(y:position == 2 ? 12 : -12) }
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
                    timeline(false)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .onChange(of:sample,initial:true) { engine.observeWatch(sample) }
        .overlay(alignment:.topLeading) {
            if metrics.landscape { landscapeAuthor(size,card:card != nil) }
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

    private func loadShots() async {
        guard requestedShots,showShots,!engine.offline,!engine.live,engine.ready,
              item.bv.hasPrefix("BV"),item.cid > 0 else { return }
        let key = item.key
        let params = ["bvid":item.bv,"cid":String(item.cid),"index":"1"]
        guard let data = try? await Service.shared.request(.getVideoshot,params),
              !Task.isCancelled,engine.source?.key == key,!engine.offline else { return }
        shots = PlayerShots(data,duration:engine.duration)
    }
    var body:some View {
        GeometryReader { geo in
            display(geo.size)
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
                else if !remote,geo.size.height >= (filmstrip ? 206 : 260) { requestedShots = true }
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
            .task(id:requestedShots && showShots && !remote) { if !remote { await loadShots() } }
        }
        .sheet(isPresented:$nearbyPresented,onDismiss:reveal) {
            NearbyPanel().environment(library)
        }
        .onChange(of:library.historyScope) { nearbyPresented = false }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { nearbyPresented = false } }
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
    private var active: Double? { ChapterBar.current(at:engine.surfaceClock,chapters:chapters)?.id }
    private func select(_ chapter:Chapter,key:String?,session:UUID?) {
        guard key != nil,key == engine.source?.key,session == engine.dlna.sessionID,
              engine.chapters.contains(chapter) else { return }
        if session != nil {
            guard engine.surfaceSeekable,chapter.seek.isFinite,chapter.seek >= 0,
                  chapter.seek < engine.surfaceDuration else { return }
            engine.surfaceSeek(chapter.seek,session:session)
        } else {
            engine.jumpChapter(chapter)
        }
    }
    var body: some View {
        let session = engine.dlna.sessionID
        let key = engine.source?.key
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("视频章节",systemImage:"list.bullet.rectangle").font(.subheadline.weight(.semibold))
                Text("\(chapters.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                ChapterPlacementMenu()
                step(false)
                step(true)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment:.top,spacing:9) {
                        ForEach(chapters) { chapter in
                            Button { select(chapter,key:key,session:session) } label: {
                                card(chapter,playing:active == chapter.id)
                            }.buttonStyle(.plain).id(chapter.id)
                                .disabled(session != nil && (!engine.surfaceSeekable || chapter.seek >= engine.surfaceDuration))
                                .accessibilityIdentifier("pai-chapter-card-\(Int(chapter.seek))")
                                .accessibilityAddTraits(active == chapter.id ? .isSelected : [])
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
    private func step(_ forward:Bool) -> some View {
        let next = Chapter.adjacent(engine.surfaceClock,in:chapters,forward:forward)
        let session = engine.dlna.sessionID
        let key = engine.source?.key
        return Button { if let next { select(next,key:key,session:session) } } label: {
            Image(systemName:forward ? "forward.end.fill" : "backward.end.fill")
                .font(.footnote).frame(width:32,height:32)
        }.disabled(next == nil || (session != nil && (!engine.surfaceSeekable || (next?.seek ?? 0) >= engine.surfaceDuration)))
            .accessibilityLabel(forward ? "下一章" : "上一章")
            .accessibilityIdentifier(forward ? "pai-chapter-next" : "pai-chapter-previous")
    }
    private func card(_ chapter:Chapter, playing:Bool) -> some View {
        HStack(spacing:8) {
            if !engine.offline,!chapter.image.isEmpty {
                Cover(chapter.image).frame(width:64,height:40).clipShape(.rect(cornerRadius:7))
            }
            VStack(alignment:.leading,spacing:6) {
                Text(chapter.text).font(.subheadline.weight(.medium)).lineLimit(1)
                HStack(spacing:4) {
                    if playing { Image(systemName:"waveform") }
                    Text(Format.clock(Int(chapter.seek))).monospacedDigit()
                }.font(.caption2).foregroundStyle(playing ? Color.accentColor : Color.secondary)
            }.frame(width:102,alignment:.leading)
        }
        .padding(10)
        .background(playing ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.09),in:.rect(cornerRadius:12))
        .overlay(alignment:.bottom) {
            if playing {
                ProgressView(value:chapter.fraction(engine.surfaceClock)).padding(.horizontal,9).accessibilityHidden(true)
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
