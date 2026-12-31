// GPL-3.0 · DanmakuOverlayViewPolicy.kt and DanmakuController.kt.
import SwiftUI
import AVKit
import Combine
import UIKit
import QuartzCore
import CoreImage
import CoreVideo

// A single settings snapshot drives the visible timeline and its pool.
// Read before dispatching filtering to the worker, including for local media.
struct DanmakuDisplayFilters:DynamicProperty {
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    @AppStorage("activeRules") private var activeRules = ""
    @AppStorage("dmWords") private var words = ""
    @AppStorage("dmTop") private var top = false
    @AppStorage("dmBottom") private var bottom = false
    @AppStorage("dmScroll") private var scroll = false
    @AppStorage("dmColor") private var color = false
    @AppStorage("dmMerge") private var merge = true
    @AppStorage("dmWindow") private var window = 15
    @AppStorage("dmCount") private var count = 2
    @AppStorage("dmSuppress") private var suppress = 0
    @AppStorage("dmAdvanced") private var advanced = true
    @AppStorage("dmWeight") private var weight = 0

    func options(live:Bool = false) -> BulletOptions {
        BulletOptions(words:words,top:top,bottom:bottom,scroll:scroll,color:color,
            merge:merge,seconds:window,count:count,suppress:suppress,advanced:advanced,weight:weight,
            plugins:live ? .disabled : .init(contentFilter:contentFilter,activeRules:activeRules))
    }
    func block(_ rule:String) { words = DanmakuRules.append(words,rule:rule) }
}

// Canvas may render off the main thread. Report the actual count after lane
// assignment and clipping, independently of whether tap hit-testing is enabled.
final class DanmakuRenderProbe:@unchecked Sendable {
    fileprivate struct Sample:Equatable {
        let revision:UUID
        let visible:Int
        let counts:SpecialDanmakuSchedule.Counts
        let next:Double?
    }
    private let lock = NSLock()
    private var order = DanmakuRenderPolicy.FrameOrder()
    private var last:Sample?
    @MainActor fileprivate weak var host:DanmakuFrameView?

    fileprivate func read(_ revision:UUID) -> Sample? {
        lock.withLock { last?.revision == revision ? last : nil }
    }
    fileprivate func reset() {
        lock.withLock {
            _ = order.accept(DispatchTime.now().uptimeNanoseconds)
            last = nil
        }
    }
    func publish(issued:UInt64,visible:Int,clock:DanmakuPlaybackTime,timeline:BulletPresentation,
                 special:TimedDanmakuWindow<Bullet>.Frame,hotActive:Bool = false) {
        let counts = SpecialDanmakuSchedule.Counts(special.items)
        let count = counts.total
        var next:Double?
        if visible == 0 && count == 0 {
            let rows = timeline.standard
            var lo = 0,hi = rows.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if rows[mid].start <= clock.ordinaryCursor { lo = mid + 1 } else { hi = mid }
            }
            next = clock.next(ordinary:lo < rows.count ? rows[lo].start : nil,advanced:special.next)
            if hotActive,let due = timeline.hot.next(after:clock.media) { next = min(next ?? due,due) }
        }
        let sample = Sample(revision:timeline.revision,visible:min(6,visible+count),counts:counts,next:next)
        let notify = lock.withLock {
            // Even an unchanged count must retire all earlier callbacks.
            guard order.accept(issued),last != sample else { return false }
            defer { last = sample }
            return last?.revision != sample.revision || last?.visible == 0 || sample.visible == 0
        }
        if notify {
            Task { @MainActor [weak self] in self?.host?.refresh() }
        }
    }
}

private struct DanmakuDisplayState:Equatable {
    let item:ObjectIdentifier?
    let revision:UUID
    let jump:UInt
    let offset:Double
    let motion:Bool
    let release:Bool
    let scrubbing:Bool
    let rate:Double
    let fps:Double
    let mode:DanmakuRenderPolicy.Preference
    let thermal:DanmakuRenderPolicy.Thermal
}

// Keep a display link local to the AVKit content overlay. A paused link keeps
// its preferred range briefly, but never ticks just to wait out the grace period.
@MainActor private final class DanmakuFrameView:UIView {
    private var link:CADisplayLink?
    private var wake,releaseTask:Task<Void,Never>?
    private var meter = DanmakuRenderPolicy()
    private var held = DanmakuRenderPolicy.Hold()
    private var config:DanmakuDisplayState?
    private weak var engine:Transport?
    private var probe:DanmakuRenderProbe?
    private var pulse:Binding<SpecialDanmakuSchedule>?
    private var now:Double { ProcessInfo.processInfo.systemUptime * 1000 }

    func configure(_ state:DanmakuDisplayState,engine:Transport,probe:DanmakuRenderProbe,pulse:Binding<SpecialDanmakuSchedule>) {
        self.pulse = pulse
        guard config != state || self.engine !== engine || self.probe !== probe else { return }
        if config?.item != state.item || self.engine !== engine {
            detach()
        }
        if self.probe !== probe {
            if self.probe?.host === self { self.probe?.host = nil }
            meter.reset()
        } else if let config,config.jump != state.jump || config.offset != state.offset {
            meter.reset()
            probe.reset()
        }
        self.config = state
        self.engine = engine
        self.probe = probe
        probe.host = self
        refresh()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        detach()
        refresh()
    }
    func detach() {
        wake?.cancel(); wake = nil
        releaseTask?.cancel(); releaseTask = nil
        link?.invalidate(); link = nil
        held = DanmakuRenderPolicy.Hold()
        meter.reset()
    }
    func stop() {
        detach()
        if probe?.host === self { probe?.host = nil }
        probe = nil
        config = nil
        pulse = nil
    }
    func refresh() {
        guard let window,let config,let engine,!config.release,!config.scrubbing,!engine.bulletScrubbing else {
            detach()
            return
        }
        if link == nil {
            let driver = CADisplayLink(target:self,selector:#selector(step(_:)))
            driver.isPaused = true
            driver.add(to:.main,forMode:.common)
            link = driver
        }
        guard let link else { return }
        wake?.cancel(); wake = nil
        let instant = now
        meter.running(config.motion,now:instant)
        var delay = 0
        if config.motion,let sample = probe?.read(config.revision) {
            delay = DanmakuRenderPolicy.delay(visible:sample.visible,time:engine.bulletMediaTime,
                                              next:sample.next,speed:config.rate)
            meter.draw(visible:sample.visible,now:instant,delay:delay)
        }
        let peak = Double(window.windowScene?.screen.maximumFramesPerSecond ?? 60)
        // UIScreen exposes the peak, not a list of intermediate modes. Never
        // assume 90 Hz exists on a 120 Hz panel.
        let request = DanmakuRenderPolicy.target(load:meter.load,playing:config.motion,peak:peak,
            fps:config.fps,speed:config.rate,preference:config.mode,thermal:config.thermal,supports90:peak == 90)
        let previous = held.rate
        held.update(request:request,immediate:false,now:instant)
        if held.rate != previous {
            let fps = Float(held.rate)
            link.preferredFrameRateRange = fps > 0
                ? CAFrameRateRange(minimum:min(60,fps),maximum:fps,preferred:fps) : .default
        }
        if let deadline = held.deadline {
            if releaseTask == nil {
                releaseTask = Task { [weak self] in
                    do { try await Task.sleep(for:.milliseconds(max(1,deadline-instant))) } catch { return }
                    // Expiration is independent of the next scheduled draw. Re-sampling
                    // a seven-second gap here would wake it two seconds too early.
                    guard !Task.isCancelled,let self,self.held.deadline == deadline else { return }
                    self.releaseTask = nil
                    self.held.update(request:0,immediate:false,now:max(deadline,self.now))
                    self.link?.preferredFrameRateRange = .default
                }
            }
        } else { releaseTask?.cancel(); releaseTask = nil }
        link.isPaused = !config.motion || delay != 0
        if config.motion && delay > 0 {
            wake = Task { [weak self,delay] in
                do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.wake = nil
                self?.refresh()
            }
        }
    }
    @objc private func step(_ driver:CADisplayLink) {
        guard driver === link,let config,config.motion,!driver.isPaused,engine?.bulletScrubbing == false else { return }
        let sample = probe?.read(config.revision)
        if let sample,sample.visible > 0 {
            let before = meter.load
            meter.draw(visible:sample.visible,now:now)
            if meter.load != before { refresh() }
        }
        if let pulse,let engine {
            let counts = sample?.counts ?? SpecialDanmakuSchedule.Counts()
            let media = counts.total > 0 && config.thermal != .normal ? engine.bulletMediaTime : 0
            pulse.wrappedValue.step(timestamp:driver.timestamp,media:media,jump:config.jump,
                                    revision:config.revision,thermal:config.thermal,counts:counts)
        }
    }
}

private struct DanmakuFrameHost:UIViewRepresentable {
    let config:DanmakuDisplayState
    let engine:Transport
    let probe:DanmakuRenderProbe
    @Binding var pulse:SpecialDanmakuSchedule
    func makeUIView(context:Context) -> DanmakuFrameView {
        let view = DanmakuFrameView(frame:.zero)
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view:DanmakuFrameView,context:Context) {
        view.configure(config,engine:engine,probe:probe,pulse:$pulse)
    }
    static func dismantleUIView(_ view:DanmakuFrameView,coordinator:()) { view.stop() }
}

// Keep the high-frequency invalidation inside the canvas, below subscriptions
// to item, power and scene events.
// Keep the low-frequency prefetch task separate from the display link.
private struct MaskLoader:View {
    let engine:Transport
    let target:OfficialMask.Target?
    @Binding var window:OfficialMask.Window?
    let jump:UInt
    @State private var reader:MaskReader?
    private struct Work:Equatable {
        let reader:ObjectIdentifier
        let bucket:Int
        let replay:UInt
        let jump:UInt
    }
    private var job:Work? {
        guard !engine.bulletScrubbing,let target,let reader,reader.target == target else { return nil }
        // Observe ordinary progress, but use the destination (including
        // native AVKit jumps) even when no subsequent tick will arrive.
        _ = engine.clock
        guard let ms = OfficialMask.position(engine.bulletMediaTime) else { return nil }
        return Work(reader:ObjectIdentifier(reader),bucket:ms/10000,replay:engine.bulletReplay,
                    jump:jump)
    }
    var body:some View {
        let current = job
        Color.clear.allowsHitTesting(false)
            .task(id:target) {
                guard !Task.isCancelled else { return }
                window = nil
                let previous = reader
                reader = nil
                guard let target,engine.maskTarget == target else {
                    await previous?.trimGeometry()
                    return
                }
                engine.maskStatus = "正在获取官方蒙版"
                do {
                    let incoming = try await engine.maskFile(for:target)
                    guard !Task.isCancelled,engine.maskTarget == target else { return }
                    reader = incoming
                    engine.maskStatus = incoming == nil ? "此视频未提供可用的官方蒙版" : "正在解析官方蒙版"
                } catch {
                    guard !Task.isCancelled,engine.maskTarget == target else { return }
                    engine.maskStatus = "官方蒙版加载失败，重新打开开关可重试"
                }
            }
            .task(id:current) {
                // A scrub suspends geometry only. Keep the file and index,
                // even if cancellation returns to the very same bucket.
                guard !Task.isCancelled,job == current else { return }
                guard let current else { window = nil; return }
                guard let reader,ObjectIdentifier(reader) == current.reader,
                      let target,reader.target == target else { return }
                guard let next = try? await reader.window(at:current.bucket * 10000),
                      !Task.isCancelled,engine.maskTarget == target,self.reader === reader,
                      !engine.bulletScrubbing,job == current else { return }
                window = next
                engine.maskStatus = next.frames.isEmpty ? "当前时段没有可用的官方蒙版" : "已加载当前视频的官方蒙版"
            }
    }
}

// Sample only the decoded video. Text and the player's own controls cannot
// feed back into the contrast decision. No frame is persisted or uploaded.
actor DanmakuLumaReader {
    private lazy var context = CIContext(options:[.cacheIntermediates:false])
    private let rgb = CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    func measure(_ input:CVReadOnlyPixelBuffer,transform:CGAffineTransform,area:Double,flipped:Bool) -> Double? {
        guard !Task.isCancelled else { return nil }
        return input.withUnsafeBuffer { buffer -> Double? in
            let source = CIImage(cvPixelBuffer:buffer).transformed(by:transform)
            let box = source.extent
            guard box.width.isFinite,box.height.isFinite,box.minX.isFinite,box.minY.isFinite,
                  box.width > 0,box.height > 0 else { return nil }
            let w = DanmakuContrast.sampleWidth,h = DanmakuContrast.sampleHeight
            let rows = DanmakuContrast.sampleRows(h,area:area)
            let origin = source.transformed(by:CGAffineTransform(translationX:-box.minX,y:-box.minY))
            let tiny = origin.transformed(by:CGAffineTransform(scaleX:CGFloat(w)/box.width, scaleY:CGFloat(h)/box.height))
            // Core Image's origin is bottom-left. Crop the top display rows
            // before readback so the byte order inside that crop is immaterial.
            let bounds = CGRect(x:0,y:flipped ? 0 : h-rows,width:w,height:rows)
            var bytes = [UInt8](repeating:0,count:w*rows*4)
            bytes.withUnsafeMutableBytes { destination in
                if let base = destination.baseAddress {
                    context.render(tiny,toBitmap:base,rowBytes:w*4,bounds:bounds,format:.RGBA8,colorSpace:rgb)
                }
            }
            guard !Task.isCancelled else { return nil }
            return DanmakuContrast.luminance(bytes,width:w,height:rows,area:1)
        }
    }
}

private struct DanmakuContrastRun:Equatable {
    let item:ObjectIdentifier
    let area:Double
    let flipped:Bool
    let moving:Bool
    let seek:UInt
}

private struct DanmakuCanvas:View {
    let engine:Transport
    let state:DanmakuDisplayState
    let hidden:Bool
    let probe:DanmakuRenderProbe
    @State private var pulse = SpecialDanmakuSchedule()
    @AppStorage("dmAdvanced") private var showAdvanced = true
    @AppStorage("dmOfficialMask") private var enabled = false
    @AppStorage("danmaku") private var showBullets = true
    @State private var visibleMask:OfficialMask.Window?
    @State private var trimmedTarget:OfficialMask.Target?
    @AppStorage("dmTextColor") private var configuredColor = DanmakuContrast.original
    @AppStorage("dmArea") private var displayArea = 1.0
    @Environment(\.scenePhase) private var phase
    @State private var contrastSample:(item:ObjectIdentifier,light:Bool)?
    private var contrastRun:DanmakuContrastRun? {
        guard configuredColor == DanmakuContrast.automatic,showBullets,!hidden,!state.release,!state.scrubbing,
              phase == .active,state.thermal != .critical,let item = state.item,
              engine.firstFrame,engine.ready,engine.error == nil,!engine.audioOnly,
              !engine.usingProjection,!engine.player.isExternalPlaybackActive,
              !engine.inPictureInPicture,!engine.requestingPicture,engine.dragPreview == nil else { return nil }
        return .init(item:item,area:displayArea.isFinite ? displayArea : 1,
                     flipped:engine.videoFlip.vertical,moving:state.motion,seek:state.jump)
    }
    private func sampleContrast(_ run:DanmakuContrastRun?) async {
        guard !Task.isCancelled else { return }
        guard let run,let item = engine.player.currentItem,ObjectIdentifier(item) == run.item else {
            contrastSample = nil
            return
        }
        if contrastSample?.item != run.item { contrastSample = nil }
        guard (try? await item.asset.load(.hasProtectedContent)) == false,!Task.isCancelled else { return }
        var transform = CGAffineTransform.identity
        if let track = try? await item.asset.loadTracks(withMediaType:.video).first {
            transform = (try? await track.load(.preferredTransform)) ?? .identity
        }
        guard !Task.isCancelled,item === engine.player.currentItem,item.status == .readyToPlay else { return }
        let reader = DanmakuLumaReader()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes:CVPixelBufferAttributes())
        output.suppressesPlayerRendering = false
        item.add(output)
        defer {
            if item.outputs.contains(where:{ $0 === output }) { item.remove(output) }
        }
        var retries = 0
        while !Task.isCancelled,item === engine.player.currentItem,item.status == .readyToPlay {
            let time = item.currentTime()
            if time.isNumeric,let buffer = output.pixelBufferAndDisplayTime(forItemTime:time).pixelBuffer,
               let luma = await reader.measure(buffer,transform:transform,area:run.area,flipped:run.flipped) {
                guard !Task.isCancelled,item === engine.player.currentItem else { return }
                let wasLight = contrastSample?.light == true
                let light = DanmakuContrast.light(luma,previous:wasLight)
                if contrastSample == nil || light != wasLight { contrastSample = (run.item,light) }
                if !run.moving { return }
            } else if !run.moving {
                retries += 1
                if retries >= 3 { return }
            }
            do { try await Task.sleep(for:.milliseconds(run.moving ? DanmakuContrast.interval : 120)) }
            catch { return }
        }
    }
    private func resetMask() {
        trimmedTarget = nil
        visibleMask = nil
        engine.discardMaskReader()
    }
    var body:some View {
        let requested = enabled && showBullets && !hidden && !state.release && !engine.bullets.isEmpty ? engine.maskTarget : nil
        let target = requested == trimmedTarget ? nil : requested
        let clock = engine.bulletClock
        let drawing = !state.scrubbing && target != nil && visibleMask?.target == target
            ? visibleMask?.drawing(at:clock.media) : nil
        // Sample membership on the live clock, holding only each painter.
        // This lets new rows wake a sleeping layer even when the other is busy.
        let times = pulse.times(playing:state.motion && showAdvanced,jump:state.jump,
                                revision:state.revision,thermal:state.thermal,media:clock.media)
        let sample = contrastRun
        let light = sample != nil && contrastSample?.item == sample?.item && contrastSample?.light == true
        BulletOverlay(snapshot:engine.bullets,time:clock.standard,
            videoBounds:engine.bulletBounds,hits:engine.bulletHits,chrome:engine.canvasChrome,
            captions:engine.subtitles.visibleLines(seek:engine.seekRevision,full:engine.inFullScreen,
                                                 portrait:engine.portraitPager),
            panels:engine.portraitPager ? nil : engine.subtitles.placementTiming(seek:engine.seekRevision).space,
            portraitFrame:engine.portraitBulletFrame,
            hotVotes:engine.portraitPager || state.release || state.scrubbing ? nil : engine.hotDanmakuVotes,
            hotVoteRevision:engine.hotVoteRevision,
            hotCanSend:!engine.offline && engine.bulletSendingRestriction == nil && !engine.inPictureInPicture,
            paint:!hidden && !state.release && !state.scrubbing,renderProbe:probe,playback:clock,
            specialTime:nil,playbackRate:state.rate,officialMask:drawing,videoFlip:engine.videoFlip,lightBackground:light,
            filtersChanged:{ map in
                guard engine.bulletHits === map,engine.bullets.revision == state.revision else { return }
                probe.reset()
                pulse = SpecialDanmakuSchedule()
                engine.invalidateBulletProjection()
            })
            .task(id:sample) { await sampleContrast(sample) }
            .environment(\.specialDanmakuTimes,times)
            .onChange(of:state.motion) { pulse = SpecialDanmakuSchedule() }
            .onChange(of:state.release) { pulse = SpecialDanmakuSchedule() }
            .onChange(of:engine.bulletReplay) { pulse = SpecialDanmakuSchedule() }
            .onChange(of:showAdvanced) { pulse = SpecialDanmakuSchedule() }
            .background { MaskLoader(engine:engine,target:target,window:$visibleMask,jump:state.jump) }
            .onChange(of:enabled) { if !enabled { resetMask() } }
            .onChange(of:showBullets) { if !showBullets { resetMask() } }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                resetMask()
                guard enabled,showBullets,let current = engine.maskTarget else { return }
                trimmedTarget = current
                engine.maskStatus = "内存不足，已释放蒙版。重新打开开关可重试"
            }
            .background { DanmakuFrameHost(config:state,engine:engine,probe:probe,pulse:$pulse) }
    }
}

struct DanmakuRenderView:View {
    let engine:Transport
    let work:BulletHostState.Work
    @Environment(\.scenePhase) private var phase
    @AppStorage("dmRefreshMode") private var mode = 0
    @AppStorage("dmOffset") private var offset = 0.0
    @State private var observedItem:AVPlayerItem?
    @State private var probe = DanmakuRenderProbe()
    @State private var jump:UInt = 0
    @State private var jumpListener = DanmakuExplicitJump.Listener()
    @State private var fps = 0.0
    @State private var ended:ObjectIdentifier?
    @State private var thermal = DanmakuRenderView.budget()

    private nonisolated static func budget() -> DanmakuRenderPolicy.Thermal {
        let device = ProcessInfo.processInfo
        switch device.thermalState {
        case .serious,.critical: return .critical
        case .fair: return .elevated
        default: return device.isLowPowerModeEnabled ? .elevated : .normal
        }
    }

    // Replacing a track does not necessarily replace its AVPlayer or change
    // the overlay's work mode. Listen to AVKit directly, including replay of
    // the same item. Re-read the status on main instead of trusting queued KVO.
    private var playerUpdates:AnyPublisher<AVPlayerItem?,Never> {
        let player = engine.player
        let items = player.publisher(for:\.currentItem,options:[.initial,.new])
        let status = player.publisher(for:\.timeControlStatus,options:[.initial,.new])
        return items.combineLatest(status) { item,_ in item }
            .receive(on:RunLoop.main).eraseToAnyPublisher()
    }
    private func invalidateJump() {
        guard let marker = engine.bulletJump,marker.revision == engine.seekRevision,
              jumpListener.retired != marker.revision else { return }
        jumpListener.invalidate(marker.revision)
    }
    private func resetProbe() {
        invalidateJump()
        engine.invalidateBulletTouch()
        // A draw already in flight still owns its old probe. It must not put
        // the new playhead to sleep even when both use the same timeline.
        probe = DanmakuRenderProbe()
        jump &+= 1
    }
    private func observe(_ item:AVPlayerItem?) {
        guard item === engine.player.currentItem else { return }
        // A pause or buffering transition must not suppress the next real
        // jump after playback resumes, even at the original seek position.
        if engine.player.timeControlStatus != .playing { invalidateJump() }
        if observedItem !== item {
            observedItem = item
            fps = 0
            ended = nil
            resetProbe()
        } else if ended != nil,engine.player.timeControlStatus == .playing {
            ended = nil
            resetProbe()
        }
    }
    private func terminal(_ item:AVPlayerItem) -> Bool {
        let boundary = item.forwardPlaybackEndTime.seconds
        let duration = boundary.isFinite && boundary > 0 ? boundary : item.duration.seconds
        return DanmakuRenderPolicy.terminal(paused:engine.player.timeControlStatus == .paused,
            position:item.currentTime().seconds,duration:duration)
    }
    var body:some View {
        let item = observedItem
        let shift = offset.isFinite ? max(-60,min(60,offset)) : 0
        let id = item.map { ObjectIdentifier($0) }
        let hidden = work == .hidden || phase == .background
        let scrubbing = engine.bulletScrubbing
        let release = hidden || item == nil || item !== engine.player.currentItem ||
            ended == id || engine.error != nil || !engine.ready
        // A cancelled drag has no seek revision. Retire its sleeping frame
        // even when both drag transitions coalesce into a single update.
        let epoch = jump &+ engine.seekRevision &+ engine.bulletScrubRevision
        let state = DanmakuDisplayState(item:id,revision:engine.bullets.revision,jump:epoch,offset:shift,
            motion:!release && !scrubbing && work == .running,release:release,scrubbing:scrubbing,
            rate:Double(engine.rate),fps:fps,
            mode:DanmakuRenderPolicy.Preference(rawValue:mode) ?? .automatic,thermal:thermal)
        DanmakuCanvas(engine:engine,state:state,hidden:hidden,probe:probe)
            .onReceive(playerUpdates) { item in observe(item) }
            .onChange(of:release || scrubbing) { if release || scrubbing { invalidateJump() } }
            .onChange(of:engine.bulletReplay) {
                // AVKit may coalesce both status and time-jump events on a
                // short item. The completed layer must still wake on repeat.
                ended = nil
                resetProbe()
            }
            .onChange(of:phase,initial:true) {
                // Power/temperature events may have been coalesced while suspended.
                if phase == .active { thermal = Self.budget() }
            }
            .onChange(of:shift) {
                if let item { engine.alignBulletWindow(afterJumpOf:item) }
                resetProbe()
            }
            .onReceive(NotificationCenter.default.publisher(for:AVPlayerItem.timeJumpedNotification)
                .receive(on:RunLoop.main)) { event in
                    guard !engine.bulletScrubbing,let source = event.object as? AVPlayerItem,
                          source === engine.player.currentItem else { return }
                    guard source === observedItem else {
                        observe(source)
                        engine.alignBulletWindow(afterJumpOf:source)
                        return
                    }
                    guard ended != ObjectIdentifier(source) || !terminal(source) else { return }
                    // movePlayhead already advanced the render epoch, replaced
                    // the touch map and requested the destination windows.
                    // Only skip the redundant reset, never an end or replay.
                    if ended == nil,!release,work == .running,
                       jumpListener.suppress(engine.bulletJump,revision:engine.seekRevision,
                           seconds:source.currentTime().seconds,now:ProcessInfo.processInfo.systemUptime,
                           playing:engine.player.timeControlStatus == .playing) { return }
                    engine.alignBulletWindow(afterJumpOf:source)
                    ended = nil
                    resetProbe()
                }
            .onReceive(NotificationCenter.default.publisher(for:AVPlayerItem.didPlayToEndTimeNotification)
                .receive(on:RunLoop.main)) { event in
                    guard let source = event.object as? AVPlayerItem,source === engine.player.currentItem,
                          terminal(source) else { return }
                    observe(source)
                    invalidateJump()
                    ended = ObjectIdentifier(source)
                }
            .onReceive(NotificationCenter.default.publisher(for:ProcessInfo.thermalStateDidChangeNotification)
                .receive(on:RunLoop.main)) { _ in
                thermal = Self.budget()
            }
            .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange)
                .receive(on:RunLoop.main)) { _ in
                thermal = Self.budget()
            }
            .task(id:release ? nil : id) {
                fps = 0
                guard !release,let item,let track = try? await item.asset.loadTracks(withMediaType:.video).first,
                      let value = try? await track.load(.nominalFrameRate),value.isFinite,!Task.isCancelled,
                      engine.player.currentItem === item else { return }
                fps = Double(value)
            }
    }
}
