// GPL-3.0 · AmbientPlayerBinding, AmbientFrameController, AmbientGpuBlurPolicy,
// PlayerAmbientGlow. Native glass samples its own backdrop independently.
import SwiftUI
import AVKit
import Combine
import CoreImage
import CoreVideo
import QuartzCore

struct PlayerAmbientSettings:View {
    @AppStorage("videoAmbient") private var enabled = false
    @AppStorage("videoAmbientStrength") private var strength = 1
    @AppStorage("videoAmbientSaving") private var saving = false
    var body:some View {
        Toggle("动态环境光",isOn:$enabled)
            .accessibilityHint("在视频画面外的留白显示柔和光晕")
        if enabled {
            Picker("环境光强度",selection:$strength) {
                Text("柔和").tag(0)
                Text("标准").tag(1)
                Text("强烈").tag(2)
            }
            Toggle("环境光省电模式",isOn:$saving)
            Text("仅在画面外有留白时显示。HDR、投屏、画中画或设备过热时暂停。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct PlayerAmbientGlow:View {
    let engine:Transport
    let host:BulletHostState
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    @AppStorage("videoAmbient") private var enabled = false
    @AppStorage("videoAmbientStrength") private var strength = 1
    @AppStorage("videoAmbientSaving") private var saving = false
    var body:some View {
        if enabled,!host.covered,!host.background,!host.returning,phase != .background,
           engine.firstFrame,engine.ready,!engine.live,!engine.audioOnly,
           !engine.inPictureInPicture,!engine.requestingPicture,!engine.usingProjection,
           !engine.storySwitching,engine.error == nil,engine.dragPreview == nil,
           ![125,126,129].contains(engine.quality) {
            let full = engine.inFullScreen
            let opacity = AmbientFramePolicy.opacity(strength:strength,full:full,light:scheme == .light)
            AmbientSurface(engine:engine,player:engine.player,
                           options:.init(full:full,reduce:reduce || steady,saving:saving,
                                         opacity:Float(opacity),zoom:engine.zoomScale,
                                         panX:engine.zoomPanX,panY:engine.zoomPanY,mode:engine.frameMode.rawValue,flip:engine.videoFlip))
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .transition(.identity)
        }
    }
}

private struct AmbientOptions:Equatable {
    let full,reduce,saving:Bool
    let opacity:Float
    let zoom,panX,panY:Double
    let mode:Int
    let flip:VideoFlip
}

private struct AmbientSurface:UIViewRepresentable {
    let engine:Transport
    let player:AVPlayer
    let options:AmbientOptions
    func makeUIView(context:Context) -> AmbientView {
        let view = AmbientView()
        view.backgroundColor = .clear
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view:AmbientView,context:Context) {
        view.configure(engine,player:player,options:options)
    }
    static func dismantleUIView(_ view:AmbientView,coordinator:()) { view.stop() }
}

// Retain only a read-only snapshot while a single serial worker downsamples it.
// No player, player item, UIKit view or rendering layer leaves the main actor.
private struct AmbientImage:Sendable {
    let image:CGImage
    let transitionMS:Int
    let still:Bool
}

private actor AmbientWorker {
    private var analyzer = AmbientFrameAnalyzer()
    private lazy var context = CIContext(options:[.cacheIntermediates:false])
    private var software = false
    private let rgb = CGColorSpaceCreateDeviceRGB()

    func sample(_ input:CVReadOnlyPixelBuffer) -> AmbientImage? {
        guard !Task.isCancelled else { return nil }
        return input.withUnsafeBuffer { render($0) }
    }

    private func render(_ buffer:CVPixelBuffer) -> AmbientImage? {
        let source = CIImage(cvPixelBuffer:buffer)
        guard source.extent.width > 0,source.extent.height > 0 else { return nil }
        let (w,h) = AmbientFramePolicy.sampleSize(Int(source.extent.width),Int(source.extent.height))
        let extent = CGRect(x:0,y:0,width:w,height:h)
        let scaled = source.transformed(by:CGAffineTransform(scaleX:extent.width/source.extent.width,
                                                             y:extent.height/source.extent.height))
        var bytes = [UInt8](repeating:0,count:w*h*4)
        bytes.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                context.render(scaled,toBitmap:base,rowBytes:w*4,bounds:extent,format:.RGBA8,colorSpace:rgb)
            }
        }
        let now = Int(ProcessInfo.processInfo.systemUptime*1000)
        guard !Task.isCancelled,let crop = analyzer.analyze(bytes,width:w,height:h,nowMS:now) else { return nil }
        let tiny = CIImage(bitmapData:Data(bytes),bytesPerRow:w*4,size:extent.size,format:.RGBA8,colorSpace:rgb)
        let blurred = tiny.cropped(to:crop).clampedToExtent()
            .applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:6.0]).cropped(to:extent)
        var image = context.createCGImage(blurred,from:extent)
        if image == nil,!software {
            software = true
            context = CIContext(options:[.useSoftwareRenderer:true,.cacheIntermediates:false])
            image = context.createCGImage(blurred,from:extent)
        }
        guard let image else { return nil }
        return AmbientImage(image:image,transitionMS:analyzer.transitionMS,still:analyzer.still)
    }
}

@MainActor private enum AmbientTap {
    static func attach(to item:AVPlayerItem) -> AVPlayerItemVideoOutput {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes:CVPixelBufferAttributes())
        item.add(output)
        return output
    }

    static func remove(_ output:AVPlayerItemVideoOutput,from item:AVPlayerItem) {
        if item.outputs.contains(where:{ $0 === output }) { item.remove(output) }
    }
}

#if DEBUG && targetEnvironment(simulator)
// The real decoding and Core Image path, independent of the enabled preference and letterbox geometry.
@MainActor enum AmbientPlaybackCheck {
    private static func visible(_ image:CGImage) -> Bool {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let canvas = CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,
                                     space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
              let buffer = canvas.data else { return false }
        canvas.draw(image,in:CGRect(x:0,y:0,width:8,height:8))
        let bytes = buffer.assumingMemoryBound(to:UInt8.self)
        return stride(from:0,to:256,by:4).contains { i in
            bytes[i+3] > 0 && max(bytes[i],bytes[i+1],bytes[i+2]) > 8
        }
    }

    static func run(_ engine:Transport) async throws -> String {
        guard SampleTransfer.enabled,engine.offline,engine.hasAdvancingTracks,
              let item = engine.player.currentItem,item.status == .readyToPlay else {
            throw Failure("环境光检查需要正在播放的双轨样本")
        }
        let before = item.outputs.count
        let tap = AmbientTap.attach(to:item)
        defer { AmbientTap.remove(tap,from:item) }
        let worker = AmbientWorker()
        var times:[Int] = []
        for _ in 0..<45 {
            try await Task.sleep(for:.milliseconds(120))
            guard item === engine.player.currentItem else { throw Failure("取色时发生切轨") }
            let time = item.currentTime()
            guard time.isNumeric else { continue }
            let (pixel,displayTime) = tap.pixelBufferAndDisplayTime(forItemTime:time)
            guard let buffer = pixel,displayTime.isNumeric,displayTime.seconds >= 0,displayTime.seconds < 30 else { continue }
            let ms = Int((displayTime.seconds * 1000).rounded())
            guard ms < 30_000,
                  times.last.map({ ms > $0 }) ?? true,
                  let result = await worker.sample(buffer),
                  result.image.width == 96,result.image.height == 54,visible(result.image) else { continue }
            times.append(ms)
            if times.count == 2 { break }
        }
        guard times.count == 2 else { throw Failure("未取得两帧有效的环境光图像") }
        AmbientTap.remove(tap,from:item)
        let released = item.currentTime().seconds
        for _ in 0..<20 {
            try await Task.sleep(for:.milliseconds(100))
            guard item === engine.player.currentItem,!item.outputs.contains(where:{ $0 === tap }),
                  item.outputs.count == before else { throw Failure("环境光输出未正确移除") }
            let advance = item.currentTime().seconds - released
            if engine.hasAdvancingTracks,advance.isFinite,advance >= 0.1,advance < 30 {
                return "Ambient pid=\(ProcessInfo.processInfo.processIdentifier) frames=\(times[0])/\(times[1]) " +
                    "blur=96x54 visible=2 released=1 dual=1 advance=\(Int(advance*1000))."
            }
        }
        throw Failure("环境光取帧结束后双轨未继续播放")
    }
}
#endif

@MainActor enum PlayerBatteryMonitor {
    // AVKit may briefly have two hosts during transitions. Restore the
    // device's prior monitoring state only after the last sampler detaches.
    private static var batteryReaders = 0
    private static var startedMonitoring = false
    static func monitorBattery(_ start:Bool) {
        if start {
            if batteryReaders == 0 {
                startedMonitoring = !UIDevice.current.isBatteryMonitoringEnabled
                if startedMonitoring { UIDevice.current.isBatteryMonitoringEnabled = true }
            }
            batteryReaders += 1
        } else if batteryReaders > 0 {
            batteryReaders -= 1
            if batteryReaders == 0,startedMonitoring { UIDevice.current.isBatteryMonitoringEnabled = false }
        }
    }
}

@MainActor private final class AmbientView:UIView {
    private weak var engine:Transport?
    private weak var player:AVPlayer?
    private weak var display:AVPlayerViewController?
    private var options:AmbientOptions?
    private var observations = Set<AnyCancellable>()
    private var geometry,readiness:NSKeyValueObservation?
    private var item:AVPlayerItem?
    private var output:AVPlayerItemVideoOutput?
    private var worker:AmbientWorker?
    private var task:Task<Void,Never>?
    private var edges:[AmbientFramePolicy.Edge] = []
    private var strips:[CALayer] = []
    private var failures = 0
    private var settleUntil = 0.0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { detach() } else { refresh() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        refresh()
    }
    func configure(_ engine:Transport,player:AVPlayer,options:AmbientOptions) {
        let changed = self.options != options
        if self.engine !== engine || self.player !== player || display !== engine.ambientDisplay {
            stop()
            self.engine = engine
            self.player = player
            display = engine.ambientDisplay
            observe(player)
        }
        if let old = self.options,old.flip != options.flip {
            edges = []
            settleUntil = CACurrentMediaTime()+0.2
        }
        self.options = options
        refresh(force:changed)
    }
    private func observe(_ player:AVPlayer) {
        let changes = player.publisher(for:\.currentItem,options:[.new]).map { _ in true }
        let status = player.publisher(for:\.timeControlStatus,options:[.new]).map { _ in true }
        let external = player.publisher(for:\.isExternalPlaybackActive,options:[.new]).map { _ in true }
        let events = NotificationCenter.default
        let thermal = events.publisher(for:ProcessInfo.thermalStateDidChangeNotification).map { _ in true }
        let power = events.publisher(for:.NSProcessInfoPowerStateDidChange).map { _ in true }
        changes.merge(with:status,external,thermal,power).receive(on:RunLoop.main)
            .sink { [weak self] _ in self?.refresh(force:true) }.store(in:&observations)
        events.publisher(for:AVPlayerItem.timeJumpedNotification).receive(on:RunLoop.main)
            .sink { [weak self] note in
                guard let self,let jumped = note.object as? AVPlayerItem,jumped === self.player?.currentItem else { return }
                self.detach()
                self.settleUntil = CACurrentMediaTime()+0.2
                self.refresh(force:true)
            }.store(in:&observations)
        readiness = display?.observe(\.isReadyForDisplay,options:[.new]) { [weak self] _,_ in
            Task { @MainActor [weak self] in self?.refresh(force:true) }
        }
        geometry = display?.observe(\.videoBounds,options:[.new]) { [weak self] _,_ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }
    func stop() {
        observations.removeAll()
        geometry = nil
        readiness = nil
        engine = nil
        player = nil
        display = nil
        options = nil
        settleUntil = 0
        detach()
    }
    private func detach() {
        task?.cancel()
        task = nil
        if output != nil { PlayerBatteryMonitor.monitorBattery(false) }
        if let item,let output { AmbientTap.remove(output,from:item) }
        item = nil
        output = nil
        worker = nil
        failures = 0
        edges.removeAll()
        for strip in strips { strip.superlayer?.removeFromSuperlayer() }
        strips.removeAll()
    }
    private func regions() -> [AmbientFramePolicy.Edge] {
        guard let options,let window,let engine,let display,let player,
              engine.ambientDisplay === display,engine.player === player,display.isReadyForDisplay,
              let surface = display.viewIfLoaded,surface.window === window,
              let host = (display.parent as? PlayerViewport)?.viewIfLoaded ?? display.contentOverlayView,
              isDescendant(of:host),!player.isExternalPlaybackActive,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.usingProjection,
              engine.ready,engine.firstFrame,engine.error == nil else { return [] }
        switch ProcessInfo.processInfo.thermalState {
        case .critical,.serious: return []
        default: break
        }
        // Convert through the actual AVKit view so pinch zoom, pan, the
        // native player and the unscaled custom viewport use one coordinate space.
        let rect = convert(display.videoBounds,from:surface)
        return AmbientFramePolicy.edges(video:rect,viewport:bounds,full:options.full)
    }
    private func refresh(force:Bool = false) {
        let next = regions()
        guard let options,!next.isEmpty,let current = player?.currentItem,current.status == .readyToPlay else {
            detach()
            return
        }
        if current !== item { detach() }
        if output == nil {
            let tap = AmbientTap.attach(to:current)
            output = tap
            PlayerBatteryMonitor.monitorBattery(true)
            item = current
            worker = AmbientWorker()
        }
        let moved = next != edges
        if moved { install(next,options:options) }
        guard moved || force else { return }
        schedule(after:0)
    }
    private func schedule(after ms:Int) {
        task?.cancel()
        let delay = max(Double(ms)/1000,settleUntil-CACurrentMediaTime())
        task = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for:.seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.capture()
        }
    }
    private func capture() async {
        guard let item,let output,let options,let worker,item === player?.currentItem,regions() == edges else {
            refresh()
            return
        }
        let time = item.currentTime()
        let running = !options.reduce && player?.timeControlStatus == .playing
        var frame:AmbientImage?
        if time.isNumeric,let buffer = output.pixelBufferAndDisplayTime(forItemTime:time).pixelBuffer {
            frame = await worker.sample(buffer)
        }
        guard !Task.isCancelled,self.output === output else { return }
        guard player?.currentItem === item,regions() == edges else { refresh(); return }
        if let frame {
            failures = 0
            paint(frame,options:options)
            guard running else { return }
            let level = UIDevice.current.batteryLevel
            let saving = options.saving || ProcessInfo.processInfo.isLowPowerModeEnabled ||
                ProcessInfo.processInfo.thermalState == .fair || (level >= 0 && level <= 0.15)
            schedule(after:AmbientFramePolicy.intervalMS(saving:saving,still:frame.still))
        } else {
            failures += 1
            if failures >= 3 {
                for strip in strips { fade(strip,to:0,duration:options.reduce ? 0 : 0.2) }
                if running { schedule(after:2000) }
            } else { schedule(after:100) }
        }
    }

    private func install(_ next:[AmbientFramePolicy.Edge],options:AmbientOptions) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for strip in strips { strip.superlayer?.removeFromSuperlayer() }
        strips.removeAll()
        edges = next
        let levels:[CGFloat] = options.full ? [255,200,92,24,0] : [255,245,160,0]
        for edge in next {
            let host = CALayer()
            host.frame = edge.bounds
            host.masksToBounds = true
            let mask = CAGradientLayer()
            mask.frame = host.bounds
            mask.colors = levels.map { UIColor(white:1,alpha:$0/255).cgColor }
            mask.locations = options.full ? [0,0.25,0.55,0.82,1] : [0,0.45,0.8,1]
            mask.type = edge.x != 0 && edge.y != 0 ? .radial : .axial
            let dx = CGFloat(edge.x)/2,dy = CGFloat(edge.y)/2
            mask.startPoint = CGPoint(x:0.5-dx,y:0.5-dy)
            mask.endPoint = CGPoint(x:0.5+dx,y:0.5+dy)
            host.mask = mask
            let strip = CALayer()
            strip.frame = host.bounds
            strip.contentsRect = options.flip.sample(edge.source)
            strip.contentsGravity = .resize
            strip.opacity = 0
            strip.setAffineTransform(CGAffineTransform(scaleX:edge.mirrorX != options.flip.horizontal ? -1 : 1,
                                                      y:edge.mirrorY != options.flip.vertical ? -1 : 1))
            host.addSublayer(strip)
            layer.addSublayer(host)
            strips.append(strip)
        }
    }
    private func fade(_ strip:CALayer,to opacity:Float,duration:Double) {
        guard strip.opacity != opacity else { return }
        let from = strip.presentation()?.opacity ?? strip.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.opacity = opacity
        strip.removeAnimation(forKey:"opacity")
        if duration > 0 {
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = from
            fade.toValue = opacity
            fade.duration = duration
            strip.add(fade,forKey:"opacity")
        }
        CATransaction.commit()
    }
    private func paint(_ frame:AmbientImage,options:AmbientOptions) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for strip in strips {
            let previous = strip.presentation()?.contents ?? strip.contents
            strip.contents = frame.image
            strip.removeAnimation(forKey:"contents")
            if !options.reduce,let previous,strip.opacity > 0 {
                let blend = CABasicAnimation(keyPath:"contents")
                blend.fromValue = previous
                blend.toValue = frame.image
                blend.duration = Double(frame.transitionMS)/1000
                strip.add(blend,forKey:"contents")
            }
            fade(strip,to:options.opacity,duration:options.reduce ? 0 : 0.18)
        }
    }
}
