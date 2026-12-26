// GPL-3.0 · DanmakuOverlayViewPolicy.kt and DanmakuController.kt.
import SwiftUI
import AVKit
import Combine
import UIKit
import QuartzCore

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
        guard let window,let config,let engine,!config.release else { detach(); return }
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
        guard driver === link,let config,config.motion,!driver.isPaused else { return }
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
    @State private var reader:MaskReader?
    private struct Work:Equatable {
        let reader:ObjectIdentifier
        let bucket:Int
    }
    private var job:Work? {
        guard let target,let reader,reader.target == target,let ms = OfficialMask.position(engine.clock) else { return nil }
        return Work(reader:ObjectIdentifier(reader),bucket:ms/10000)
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
                guard let current,let reader,ObjectIdentifier(reader) == current.reader,
                      let target,reader.target == target else { return }
                guard let next = try? await reader.window(at:current.bucket * 10000),
                      !Task.isCancelled,engine.maskTarget == target,self.reader === reader else { return }
                window = next
                engine.maskStatus = next.frames.isEmpty ? "当前时段没有可用的官方蒙版" : "已加载当前视频的官方蒙版"
            }
    }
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
    private func resetMask() {
        trimmedTarget = nil
        visibleMask = nil
        engine.discardMaskReader()
    }
    var body:some View {
        let requested = enabled && showBullets && !hidden && !state.release && !engine.bullets.isEmpty ? engine.maskTarget : nil
        let target = requested == trimmedTarget ? nil : requested
        let clock = engine.bulletClock
        let drawing = target != nil && visibleMask?.target == target ? visibleMask?.drawing(at:clock.media) : nil
        // Sample membership on the live clock, holding only each painter.
        // This lets new rows wake a sleeping layer even when the other is busy.
        let times = pulse.times(playing:state.motion && showAdvanced,jump:state.jump,
                                revision:state.revision,thermal:state.thermal,media:clock.media)
        BulletOverlay(snapshot:engine.bullets,time:clock.standard,
            videoBounds:engine.bulletBounds,hits:engine.bulletHits,chrome:engine.bulletChrome,
            portraitFrame:engine.portraitBulletFrame,
            hotVotes:engine.portraitPager || state.release ? nil : engine.hotDanmakuVotes,
            hotVoteRevision:engine.hotVoteRevision,
            hotCanSend:!engine.offline && engine.bulletSendingRestriction == nil && !engine.inPictureInPicture,
            paint:!hidden,renderProbe:probe,playback:clock,specialTime:nil,playbackRate:state.rate,officialMask:drawing,videoFlip:engine.videoFlip)
            .environment(\.specialDanmakuTimes,times)
            .onChange(of:state.motion) { pulse = SpecialDanmakuSchedule() }
            .onChange(of:state.release) { pulse = SpecialDanmakuSchedule() }
            .onChange(of:showAdvanced) { pulse = SpecialDanmakuSchedule() }
            .background { MaskLoader(engine:engine,target:target,window:$visibleMask) }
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
    private func resetProbe() {
        engine.invalidateBulletTouch()
        // A draw already in flight still owns its old probe. It must not put
        // the new playhead to sleep even when both use the same timeline.
        probe = DanmakuRenderProbe()
        jump &+= 1
    }
    private func observe(_ item:AVPlayerItem?) {
        guard item === engine.player.currentItem else { return }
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
        let release = hidden || item == nil || item !== engine.player.currentItem ||
            ended == id || engine.error != nil || !engine.ready
        // Invalidate a sleeping display link even when AVKit coalesces jumps.
        let epoch = jump &+ engine.seekRevision
        let state = DanmakuDisplayState(item:id,revision:engine.bullets.revision,jump:epoch,offset:shift,
            motion:!release && work == .running,release:release,rate:Double(engine.rate),fps:fps,
            mode:DanmakuRenderPolicy.Preference(rawValue:mode) ?? .automatic,thermal:thermal)
        DanmakuCanvas(engine:engine,state:state,hidden:hidden,probe:probe)
            .onReceive(playerUpdates) { item in observe(item) }
            .onChange(of:phase,initial:true) {
                // Power/temperature events may have been coalesced while suspended.
                if phase == .active { thermal = Self.budget() }
            }
            .onChange(of:shift) { resetProbe() }
            .onReceive(NotificationCenter.default.publisher(for:AVPlayerItem.timeJumpedNotification)
                .receive(on:RunLoop.main)) { event in
                    guard let source = event.object as? AVPlayerItem,source === engine.player.currentItem else { return }
                    guard ended != ObjectIdentifier(source) || !terminal(source) else { return }
                    ended = nil
                    resetProbe()
                }
            .onReceive(NotificationCenter.default.publisher(for:AVPlayerItem.didPlayToEndTimeNotification)
                .receive(on:RunLoop.main)) { event in
                    guard let source = event.object as? AVPlayerItem,source === engine.player.currentItem,
                          terminal(source) else { return }
                    observe(source)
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
