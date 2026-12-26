// GPL-3.0 · BiliPai PortraitVideoEnhancementSurface, Anime4KGLSurfaceView.
// Metal is an optional, noninteractive overlay on AVKit's video plane.
// The original player, clock, audio route and AVKit rendering stay live.
import AVKit
import CoreVideo
import Metal
import QuartzCore
import SwiftUI

@MainActor @Observable final class PlayerEnhancementSession {
    private(set) var plugin = false
    private(set) var enabled = false
    private(set) var config = PlayerEnhancement()
    private(set) var issue:String?
    private(set) var generation:UInt = 0
    private(set) var mediaKey:String?
    var status = ""
    var active:Bool { plugin && enabled && issue == nil }
    var thermal:PlayerEnhancement.Thermal {
        let process = ProcessInfo.processInfo
        return PlayerEnhancement.thermal(status:process.thermalState.rawValue,lowPower:process.isLowPowerModeEnabled)
    }
    func load(for key:String?) {
        guard let key else { return }
        let saved = PlayerEnhancement.decode(UserDefaults.standard.string(forKey:PlayerEnhancement.key) ?? "")
        let allowed = UserDefaults.standard.bool(forKey:PlayerEnhancement.pluginKey)
        guard key != mediaKey || saved != config || allowed != plugin else { return }
        mediaKey = key
        config = saved
        plugin = allowed
        enabled = saved.initialEnabled(pluginEnabled:allowed)
        restart()
    }
    func activate(_ allowed:Bool) {
        plugin = allowed
        UserDefaults.standard.set(allowed,forKey:PlayerEnhancement.pluginKey)
        enabled = config.initialEnabled(pluginEnabled:allowed)
        restart()
    }
    func toggle(_ on:Bool) {
        enabled = plugin && on
        edit { $0.toggle(enabled) }
    }
    func edit(_ change:(inout PlayerEnhancement)->Void) {
        var value = config
        change(&value)
        config = value
        UserDefaults.standard.set(value.encoded,forKey:PlayerEnhancement.key)
        restart()
    }
    func restart() {
        issue = nil
        status = ""
        generation &+= 1
    }
    func fail(_ reason:String) {
        issue = reason
        status = ""
    }
}

struct PlayerEnhancementPanel:View {
    let engine:Transport
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var key:String?
    private var session:PlayerEnhancementSession { engine.enhancement }
    private var current:Bool {
        key != nil && key == engine.source?.key && engine.ownsVideoEnhancement && session.mediaKey == key
    }
    private func binding<Value>(_ field:WritableKeyPath<PlayerEnhancement,Value>) -> Binding<Value> {
        Binding(get:{ session.config[keyPath:field] },set:{ value in
            guard current else { return }
            session.edit { $0[keyPath:field] = value }
        })
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("启用画质增强插件",isOn:Binding(get:{ session.plugin },set:{ if current { session.activate($0) } }))
                    if session.plugin {
                        Toggle("增强当前视频",isOn:Binding(get:{ session.enabled },set:{ if current { session.toggle($0) } }))
                            .accessibilityIdentifier("pai-enhance-current")
                        if let issue = session.issue {
                            Label(issue,systemImage:"exclamationmark.triangle")
                            Button("重试画质增强") { if current { session.restart() } }
                        } else if session.active {
                            Text(session.status.isEmpty ? "等待可用的视频帧" : session.status)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("仅用于自定义播放器。HDR、杜比视界、画中画、外部播放及受保护的内容保留原画面。")
                }
                if session.plugin {
                    Section {
                        Picker("算法",selection:binding(\.algorithm)) {
                            ForEach(PlayerEnhancement.Algorithm.allCases) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented)
                        if session.config.algorithm == .anime4k {
                            Picker("处理档位",selection:binding(\.preset)) {
                                ForEach(PlayerEnhancement.Preset.allCases) { Text($0.title).tag($0) }
                            }
                        } else {
                            LabeledContent("锐度",value:session.config.sharpness.formatted(.number.precision(.fractionLength(1))))
                            Slider(value:binding(\.sharpness),in:0...1,step:0.1) { Text("FSR 锐度") }
                        }
                    } footer: {
                        Text("Anime4K 适合动画，质量档耗电较多。FSR 可调整锐度。低电量模式或温度较高时会临时降低处理负担。")
                    }
                    Section {
                        Toggle("跨视频记忆开关",isOn:Binding(get:{ session.config.rememberAcrossVideos },set:{ on in
                            guard current else { return }
                            if session.config.confirmsRemember(on) { confirm = true }
                            else { session.edit { $0.remember(on,current:session.enabled) } }
                        }))
                    } footer: {
                        Text("默认每个新视频关闭增强。开启记忆后，新视频沿用上次的开关状态。")
                    }
                }
            }
            .disabled(!current)
            .navigationTitle("画质增强").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .alert("记住画质增强开关？",isPresented:$confirm) {
                Button("取消",role:.cancel) {}
                Button("开启记忆") {
                    if current { session.edit { $0.remember(true,current:session.enabled) } }
                }
            } message: {
                Text("持续增强可能带来发热、耗电或掉帧。记忆从当前视频的开关状态开始。")
            }
        }
        .onAppear { key = engine.source?.key; session.load(for:key) }
        .onChange(of:engine.source?.key) { if key != engine.source?.key { dismiss() } }
    }
}

// Keep nextDrawable and Metal pipeline creation off the main thread. The
// layer is configured on the main thread before each serial submission.
private final class EnhancementWorker:@unchecked Sendable {
    struct Frame:@unchecked Sendable { let drawable:CAMetalDrawable }
    private let queue = DispatchQueue(label:"BiliPai.video.enhancement",qos:.userInitiated)
    private let device:MTLDevice
    private let layer:CAMetalLayer
    private var gpu:PlayerEnhancementGPU?
    init(_ device:MTLDevice,_ layer:CAMetalLayer) {
        self.device = device
        self.layer = layer
    }
    func submit(_ buffer:CVReadOnlyPixelBuffer,config:PlayerEnhancement,
                finish:@escaping @MainActor @Sendable (Frame?) -> Void) {
        queue.async { [self] in
            if gpu == nil { gpu = PlayerEnhancementGPU(device:device) }
            guard let gpu,let drawable = layer.nextDrawable() else {
                Task { @MainActor in finish(nil) }
                return
            }
            let frame = Frame(drawable:drawable)
            gpu.draw(buffer,to:drawable,config:config) { ok in
                Task { @MainActor in finish(ok ? frame : nil) }
            }
        }
    }
}

@MainActor private final class EnhancementPlane:UIView {
    override class var layerClass:AnyClass { CAMetalLayer.self }
}

@MainActor private final class EnhancementTick:NSObject {
    weak var host:PlayerEnhancementHost?
    @objc func draw(_ sender:CADisplayLink) {
        guard let host else { sender.invalidate(); return }
        host.tick(sender)
    }
}

@MainActor final class PlayerEnhancementHost:NSObject {
    private weak var engine:Transport?
    private weak var native:AVPlayerViewController?
    private var plane:EnhancementPlane?
    private var link:CADisplayLink?
    private var worker:EnhancementWorker?
    private weak var item:AVPlayerItem?
    private var tap:AVPlayerItemVideoOutput?
    private var prepare:Task<Void,Never>?
    private var revision:UInt = 0
    private var selection:UInt = 0
    private var seek:UInt = 0
    private var drawing = false
    private var visible = false
    private var started:CFTimeInterval?
    private var lastFrame:CFTimeInterval?
    private var effective:PlayerEnhancement?
    private var rejected:String?
    private var descriptorReady = false
    private var layout = CGRect.null

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self,selector:#selector(suspend),name:UIApplication.willResignActiveNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(suspend),name:UIApplication.didReceiveMemoryWarningNotification,object:nil)
    }
    func update(_ target:AVPlayerViewController,engine:Transport) {
        guard engine.enhancement.active else { stop(); return }
        if native !== target || self.engine !== engine || selection != engine.enhancement.generation {
            releaseItem()
            native = target
            self.engine = engine
            selection = engine.enhancement.generation
        }
        guard link == nil else { return }
        let tick = EnhancementTick()
        tick.host = self
        let display = CADisplayLink(target:tick,selector:#selector(EnhancementTick.draw(_:)))
        display.preferredFrameRateRange = CAFrameRateRange(minimum:24,maximum:60,preferred:60)
        display.add(to:.main,forMode:.common)
        link = display
    }
    @objc private func suspend() { releaseItem() }
    func stop() {
        link?.invalidate()
        link = nil
        releaseItem()
        engine = nil
        native = nil
    }
    private func hide() {
        plane?.isHidden = true
        visible = false
        lastFrame = nil
        started = nil
        revision &+= 1
    }
    private func releaseItem() {
        hide()
        prepare?.cancel()
        prepare = nil
        if let item,let tap,item.outputs.contains(where:{ $0 === tap }) { item.remove(tap) }
        tap = nil
        item = nil
        worker = nil
        plane?.removeFromSuperview()
        plane = nil
        layout = .null
        rejected = nil
        descriptorReady = false
        effective = nil
    }
    private func failure(_ reason:String) {
        engine?.enhancement.fail(reason)
        stop()
    }
    private func report(_ message:String) {
        if engine?.enhancement.status != message { engine?.enhancement.status = message }
    }
    private func attach(_ next:AVPlayerItem) {
        releaseItem()
        item = next
        seek = engine?.seekRevision ?? 0
        prepare = Task { @MainActor [weak self,weak next] in
            guard let next else { return }
            let asset = next.asset
            let rejection:String?
            do {
                if try await asset.load(.hasProtectedContent) {
                    rejection = "受保护的内容使用原画面"
                } else if let track = try await asset.loadTracks(withMediaType:.video).first {
                    let transform = try await track.load(.preferredTransform)
                    let descriptions = try await track.load(.formatDescriptions)
                    let hdr = descriptions.contains { format in
                        let subtype = CMFormatDescriptionGetMediaSubType(format)
                        let transfer = CMFormatDescriptionGetExtension(format,extensionKey:kCMFormatDescriptionExtension_TransferFunction) as? String
                        return subtype == 0x64766831 || subtype == 0x64766865 || Self.isHDR(transfer)
                    }
                    if hdr { rejection = PlayerEnhancement.Bypass.hdr.title }
                    else if !transform.isIdentity { rejection = "旋转或变换的源视频使用原画面" }
                    else { rejection = nil }
                } else { rejection = "没有可用的视频轨道，保留原画面" }
            } catch { rejection = "无法读取视频格式，保留原画面" }
            guard let self,!Task.isCancelled,self.item === next else { return }
            self.prepare = nil
            self.rejected = rejection
            self.descriptorReady = true
            guard rejection == nil else { return }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes:CVPixelBufferAttributes())
            output.suppressesPlayerRendering = false
            next.add(output)
            self.tap = output
        }
    }
    private static func isHDR(_ value:String?) -> Bool {
        value == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) ||
        value == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
    }
    private func allowed(_ native:AVPlayerViewController,_ engine:Transport) -> String? {
        guard engine.ownsDisplay(native),native.player === engine.player,engine.ownsVideoEnhancement,
              engine.source?.key == engine.enhancement.mediaKey,engine.source?.kind == .video,
              !engine.live,!engine.usingProjection,!engine.player.isExternalPlaybackActive else { return "当前播放方式使用原画面" }
        let bypass = PlayerEnhancement.bypass(enabled:engine.enhancement.active,available:true,
            hdr:[125,126].contains(engine.quality),pip:engine.inPictureInPicture || engine.requestingPicture,
            audioOnly:engine.audioOnly,started:UIApplication.shared.applicationState == .active &&
                  native.viewIfLoaded?.window != nil)
        return bypass == .none ? nil : bypass.title
    }
    private func place(_ video:CGRect,on container:UIView) -> CGSize? {
        guard video.width > 1,video.height > 1,video.width.isFinite,video.height.isFinite,
              video.minX.isFinite,video.minY.isFinite,video.intersects(container.bounds) else { return nil }
        let scale = min(container.traitCollection.displayScale,4096/max(video.width,video.height),
                        (8_388_608/(video.width*video.height)).squareRoot())
        let pixels = CGSize(width:(video.width*scale).rounded(),height:(video.height*scale).rounded())
        guard pixels.width > 1,pixels.height > 1 else { return nil }
        if plane == nil {
            guard let device = MTLCreateSystemDefaultDevice() else {
                failure("当前设备无法启动 Metal，保留原画面")
                return nil
            }
            let view = EnhancementPlane(frame:video)
            view.isHidden = true
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            guard let layer = view.layer as? CAMetalLayer else { return nil }
            layer.device = device
            layer.pixelFormat = .bgra8Unorm
            layer.colorspace = CGColorSpace(name:CGColorSpace.sRGB)
            layer.framebufferOnly = false
            layer.maximumDrawableCount = 3
            layer.allowsNextDrawableTimeout = true
            plane = view
            worker = EnhancementWorker(device,layer)
        }
        guard let plane,let layer = plane.layer as? CAMetalLayer else { return nil }
        if layout != video || plane.superview !== container || layer.drawableSize != pixels {
            hide()
            layout = video
            if plane.superview !== container { container.insertSubview(plane,at:0) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            plane.frame = video
            layer.drawableSize = pixels
            CATransaction.commit()
        }
        return pixels
    }
    fileprivate func tick(_ link:CADisplayLink) {
        guard let native,let engine,engine.enhancement.active,engine.ownsDisplay(native) else { stop(); return }
        if selection != engine.enhancement.generation { update(native,engine:engine) }
        if let reason = allowed(native,engine) {
            if item != nil || tap != nil { releaseItem() }
            report(reason)
            return
        }
        guard let next = engine.player.currentItem,next.status == .readyToPlay,engine.ready,!engine.busy else {
            if item != nil || tap != nil { releaseItem() }
            report("等待视频就绪")
            return
        }
        if next !== item { attach(next) }
        if let rejected { report(rejected); return }
        guard descriptorReady,let tap else { report("正在读取视频格式"); return }
        guard native.isReadyForDisplay,let overlay = native.contentOverlayView,
              let size = place(native.view.convert(native.videoBounds,to:overlay),on:overlay),
              let worker,let plane else { if visible || drawing { hide() }; return }
        let requested = engine.enhancement.config
        let actual = requested.adjusted(engine.enhancement.thermal)
        if effective != actual || seek != engine.seekRevision {
            hide()
            seek = engine.seekRevision
            effective = actual
        }
        let now = link.timestamp
        let playing = engine.player.timeControlStatus == .playing
        guard engine.player.timeControlStatus != .waitingToPlayAtSpecifiedRate else {
            if visible || drawing || started != nil { hide() }
            report("缓冲中，保留原画面")
            return
        }
        let time = next.currentTime()
        guard time.isNumeric else { hide(); return }
        if let lastFrame,abs(time.seconds-lastFrame) > 0.22*max(1,Double(abs(engine.player.rate))) { hide() }
        if !playing { started = nil }
        else if !visible && started == nil { started = now }
        if let started,PlayerEnhancement.fallback(requested:true,ready:true,displayed:visible,
               playing:playing,items:1,elapsedMS:Int(max(0,now-started)*1000)) {
            failure("3 秒内没有可显示的增强帧，已恢复原画面")
            return
        }
        guard !drawing,tap.hasNewPixelBuffer(forItemTime:time) else { return }
        let (pixel,displayTime) = tap.pixelBufferAndDisplayTime(forItemTime:time)
        guard let pixel,displayTime.isNumeric else { return }
        let (w,h,hdr) = pixel.withUnsafeBuffer { buffer in
            let transfer = CVBufferCopyAttachment(buffer,kCVImageBufferTransferFunctionKey,nil) as? String
            return (CVPixelBufferGetWidth(buffer),CVPixelBufferGetHeight(buffer),Self.isHDR(transfer))
        }
        if hdr {
            hide()
            rejected = PlayerEnhancement.Bypass.hdr.title
            if next.outputs.contains(where:{ $0 === tap }) { next.remove(tap) }
            self.tap = nil
            workerRelease()
            return
        }
        if actual.algorithm == .fsr && !PlayerEnhancement.allowsFSR(width:w,height:h,
                outputWidth:Int(size.width),outputHeight:Int(size.height)) {
            if visible { hide() }
            started = nil
            report("片源分辨率高于当前窗口，放大窗口后自动尝试 FSR")
            return
        }
        let ticket = revision
        drawing = true
        worker.submit(pixel,config:actual) { [weak self,weak native,weak next,weak engine,weak plane] result in
            guard let self else { return }
            self.drawing = false
            guard let native,let engine,let plane,let next,ticket == self.revision,
                  self.selection == engine.enhancement.generation,self.seek == engine.seekRevision,
                  self.plane === plane,plane.window != nil,self.item === next,
                  next === engine.player.currentItem,engine.ready,!engine.busy,
                  engine.player.timeControlStatus != .waitingToPlayAtSpecifiedRate,
                  self.allowed(native,engine) == nil,let overlay = native.contentOverlayView,
                  overlay === plane.superview,native.view.convert(native.videoBounds,to:overlay) == self.layout else { return }
            guard let result else {
                self.failure("无法处理当前视频帧，已恢复原画面。可更换档位或算法后重试。")
                return
            }
            let current = next.currentTime()
            guard current.isNumeric,abs(current.seconds-displayTime.seconds) <= 0.12*max(1,Double(abs(engine.player.rate))),
                  result.drawable.texture.width == Int(size.width),result.drawable.texture.height == Int(size.height) else { return }
            result.drawable.present()
            plane.isHidden = false
            self.started = nil
            self.visible = true
            self.lastFrame = displayTime.seconds
            let mode = actual.algorithm == .anime4k ? "Anime4K · " + actual.preset.title : actual.algorithm.title
            self.report(actual == requested ? mode + " 已启用" : mode + " · 温控或省电降档")
        }
    }
    private func workerRelease() {
        worker = nil
        plane?.removeFromSuperview()
        plane = nil
    }
}
