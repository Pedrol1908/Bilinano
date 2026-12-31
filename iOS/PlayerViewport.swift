// GPL-3.0 · VideoPlayerZoomGestureModifier, VideoPlayerSectionPolicy,
// PlayerZoomGestureUiRegressionTest and TwoFingerSpeedGesturePolicy.
import AVKit
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

struct TabletFullscreenLayer:ViewModifier,Animatable {
    let motion:TabletFullscreenMotion?
    var animatableData:CGFloat
    func body(content:Content) -> some View {
        let layer = motion?.frame(animatableData) ?? TabletFullscreenMotion.Frame()
        return content
            .clipShape(RoundedRectangle(cornerRadius:layer.radius,style:.continuous))
            .scaleEffect(x:layer.sx,y:layer.sy,anchor:.center)
            .offset(x:layer.x,y:layer.y)
            .allowsHitTesting(motion == nil)
    }
}

struct TabletFullscreenChrome:ViewModifier,Animatable {
    let motion:TabletFullscreenMotion?
    var animatableData:CGFloat
    func body(content:Content) -> some View {
        content.opacity(motion?.frame(animatableData).chrome ?? 1).allowsHitTesting(motion == nil)
    }
}

// Animate the viewport in the existing SwiftUI hierarchy. The same
// AVPlayerViewController stays attached to its item in both directions.
private struct PortraitWindowStage:ViewModifier,Animatable {
    let motion:PortraitWindowMotion?
    let height:CGFloat
    var animatableData:CGFloat
    func body(content:Content) -> some View {
        let frame = motion?.frame(animatableData) ?? PortraitWindowMotion.Frame(height:height)
        return content
            .frame(height:frame.hostHeight)
            .scaleEffect(frame.scale,anchor:.center)
            .frame(height:frame.visibleHeight)
            .background(.black)
            .clipped()
            .allowsHitTesting(!frame.moving)
            .transaction { transaction in
                // This modifier already supplies the intermediate frame.
                // A second animated bounds change would distort the surface.
                if frame.moving { transaction.animation = nil }
            }
    }
}

extension View {
    func portraitWindowStage(_ motion:PortraitWindowMotion?,expanded:Bool,height:CGFloat) -> some View {
        let stiffness:Double = expanded ? 420 : 460
        let spring = Animation.interpolatingSpring(mass:1,stiffness:stiffness,
            damping:2 * stiffness.squareRoot(),initialVelocity:0)
        return modifier(PortraitWindowStage(motion:motion,height:height,animatableData:expanded ? 1 : 0))
            .animation(motion == nil ? nil : spring,value:expanded)
    }
}

// The outer view is never transformed. Keep hit testing, captions, danmaku,
// chapter targets and lock controls fixed while the AVKit child moves.
@MainActor final class PlayerViewport:UIViewController {
    let native:AVPlayerViewController
    weak var owner:Transport?
    let enhancementHost = PlayerEnhancementHost()
    private var placement = PlayerPlacement()
    private var pending:Task<Void,Never>?

    func transition(to expanded:Bool) {
        guard expanded != placement.expanded else { return }
        pending?.cancel()
        placement.transition(expanded)
        view.setNeedsLayout()
    }
    func refreshPlacement() {
        guard isViewLoaded else { return }
        view.setNeedsLayout()
        scheduleRefresh()
    }
    private func scheduleRefresh() {
        pending?.cancel()
        guard placement.size != nil,let item = native.player?.currentItem else { return }
        let ticket = placement.revision
        pending = Task { @MainActor [weak self,weak item] in
            await Task.yield()
            guard let self,let item,!Task.isCancelled,self.viewIfLoaded?.window != nil,
                  self.native.player?.currentItem === item,self.owner?.ownsDisplay(self.native) == true,
                  self.placement.current(ticket,host:self.view.bounds.size) else { return }
            self.alignOutput(self.view.bounds)
            self.native.view.setNeedsLayout()
            self.owner?.refreshPlacedFrame(self.native)
        }
    }
    private func alignOutput(_ bounds:CGRect) {
        // A transformed UIView's frame is undefined. Only adjust bounds and center.
        let size = CGRect(origin:.zero,size:bounds.size)
        let center = CGPoint(x:bounds.midX,y:bounds.midY)
        guard native.view.superview === view,bounds.width > 1,bounds.height > 1 else { return }
        UIView.performWithoutAnimation {
            if native.view.bounds != size { native.view.bounds = size }
            if native.view.center != center { native.view.center = center }
        }
    }

    init(_ player:AVPlayerViewController) {
        native = player
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { return nil }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.isMultipleTouchEnabled = true
        addChild(native)
        view.addSubview(native.view)
        native.didMove(toParent:self)
        // The custom viewport owns input, including when the AVKit child is
        // transformed. AVKit's own controls remain available in system mode.
        let input = UIView(frame:view.bounds)
        input.isMultipleTouchEnabled = true
        input.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        input.isAccessibilityElement = false
        view.addSubview(input)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let changed = placement.place(bounds.size)
        guard placement.size == bounds.size else { return }
        alignOutput(bounds)
        if changed { scheduleRefresh() }
    }
}

// A separate UIPinchGestureRecognizer and UIPanGestureRecognizer can both win
// after the same movement. Track the actual pair in one recognizer instead.
@MainActor final class PlayerContacts:UIGestureRecognizer {
    typealias Sample = ViewportGesture.Sample
    var onBegin:((Sample,TimeInterval) -> Void)?
    var onMove:((Sample) -> Void)?
    var onFinish:((TimeInterval,Bool) -> Void)?
    var suppressSingle:((Bool) -> Void)?
    #if DEBUG && targetEnvironment(simulator)
    private static var trace = ""
    static func record(_ text:String) {
        guard ProcessInfo.processInfo.arguments.contains("--surface-check") else { return }
        trace += "Viewport input " + text + "\n"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("viewport-input.txt")
        try? trace.write(to:file,atomically:true,encoding:.utf8)
    }
    #endif
    private var fingers = Set<UITouch>()
    private var trackingPair = false
    private var pairOpen = false
    private var interrupted = false
    private var lastTime:TimeInterval = 0
    private(set) var multiple = false
    var hasContacts:Bool { !fingers.isEmpty }
    var singleAction:Bool { !multiple && (state == .began || state == .changed) }

    private var swipe:ViewportSwipe?
    var singleKey:(() -> String?)?
    var captionHit:((UITouch) -> Bool)?
    var switchEpisodes:(() -> Bool)?
    var windowContext:(() -> PlayerWindowSwipe?)?
    var onWindowMove:((PlayerWindowSwipe.Hint?,Bool) -> Void)?
    var onSwipe:((ScreenDrag,UIGestureRecognizer.State,CGPoint,CGPoint) -> Void)?
    private func moveSingle(_ touch:UITouch,ended:Bool) {
        guard let view,var current = swipe,!multiple else { return }
        let point = touch.location(in:view)
        let context = windowContext?()
        let mode = current.update(key:singleKey?() ?? context?.key,x:point.x,y:point.y,width:view.bounds.width,
                                  height:view.bounds.height,touches:fingers.count,context:context)
        if current.invalid { cancelSingle(); return }
        swipe = current
        if current.windowClaimed {
            if state == .possible { state = .began }
            guard state == .began || state == .changed else { cancelSingle(); return }
            let hint = current.window?.hint(point.y-current.y)
            if ended { swipe = nil } else { state = .changed }
            onWindowMove?(hint,ended)
            return
        }
        guard let mode else { return }
        let delta = CGPoint(x:point.x-current.x,y:point.y-current.y)
        if state == .possible {
            state = .began
            guard state == .began else { swipe = nil; return }
            onSwipe?(mode,.began,point,delta)
        }
        if ended {
            swipe = nil
            onSwipe?(mode,.ended,point,delta)
        } else {
            state = .changed
            onSwipe?(mode,.changed,point,delta)
        }
    }
    private func cancelSingle() {
        if swipe?.windowClaimed == true { onWindowMove?(nil,false) }
        if let mode = swipe?.mode { onSwipe?(mode,.cancelled,.zero,.zero) }
        swipe = nil
    }

    private func sample() -> Sample? {
        guard let view,fingers.count == 2 else { return nil }
        let points = fingers.map { $0.location(in:view) }
        return Sample(Double(points[0].x),Double(points[0].y),Double(points[1].x),Double(points[1].y))
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        fingers.formUnion(touches)
        #if DEBUG && targetEnvironment(simulator)
        if let view,let first = touches.first {
            Self.record("down \(fingers.count) at \(first.location(in:view)) inside \(view.bounds.size)")
        }
        #endif
        lastTime = event.timestamp
        if fingers.count == 1 {
            let context = windowContext?()
            guard !multiple,let view,let first = fingers.first,captionHit?(first) != true,
                  let key = singleKey?() ?? context?.key else { return }
            let start = first.location(in:view)
            swipe = ViewportSwipe(key:key,x:start.x,y:start.y,width:view.bounds.width,height:view.bounds.height,
                                  switchEpisodes:switchEpisodes?() == true,window:context)
            return
        }
        cancelSingle()
        if multiple || fingers.count > 2 {
            interrupted = true
            if !multiple {
                multiple = true
                suppressSingle?(true)
            }
            // Stop the HUD and any active transform immediately, but never
            // restart a drag with the last remaining finger of this gesture.
            closePair(cancelled:true)
            return
        }
        guard let pair = sample() else { state = state == .possible ? .failed : .cancelled; return }
        if state == .possible { state = .began }
        guard state == .began || state == .changed else { return }
        multiple = true
        trackingPair = true
        pairOpen = true
        suppressSingle?(true)
        onBegin?(pair,lastTime)
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        lastTime = event.timestamp
        if !multiple,let finger = fingers.first {
            moveSingle(finger,ended:false)
            return
        }
        guard trackingPair,!interrupted,let pair = sample() else { return }
        state = .changed
        onMove?(pair)
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        lastTime = event.timestamp
        if !multiple {
            if let touch = touches.first { moveSingle(touch,ended:true) }
            fingers.subtract(touches)
            state = state == .possible ? .failed : .ended
            return
        }
        fingers.subtract(touches)
        // Never switch to a one-finger swipe or a new pair midway through.
        trackingPair = false
        if fingers.isEmpty {
            finish(cancelled:interrupted)
            state = state == .possible ? .failed : (interrupted ? .cancelled : .ended)
        }
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        let active = multiple || state == .began || state == .changed
        cancelSingle()
        finish(cancelled:true)
        state = active && state != .possible ? .cancelled : .failed
    }
    private func closePair(cancelled:Bool) {
        guard pairOpen else { return }
        pairOpen = false
        trackingPair = false
        onFinish?(lastTime,cancelled)
    }
    private func finish(cancelled:Bool) {
        guard multiple else { return }
        #if DEBUG && targetEnvironment(simulator)
        Self.record(cancelled ? "pair cancelled" : "pair released")
        #endif
        closePair(cancelled:cancelled)
        multiple = false
        suppressSingle?(false)
    }
    override func reset() {
        cancelSingle()
        finish(cancelled:true)
        trackingPair = false
        interrupted = false
        fingers.removeAll()
        super.reset()
    }
}

#if DEBUG && targetEnvironment(simulator)
// Render the actual BiliPai portrait MP4 through the same UIKit host as the
// player page. Geometry changes, rather than player restarts, drive each pass.
struct PortraitOutputCheck:View {
    @State private var engine = Transport()
    @State private var full = false
    @State private var narrow = false
    @State private var started = false
    var body:some View {
        GeometryReader { proxy in
            let available = proxy.size
            let inline = CGSize(width:available.width,height:(available.height * 0.52).rounded(.down))
            let large = CGSize(width:(available.width * 0.78).rounded(.down),height:available.height)
            let target = full ? (narrow ? large : available) : inline
            ZStack(alignment:.top) {
                Color.black
                NativePlayer(engine:engine,landscape:false,custom:true,expanded:full,portraitAction:true)
                    .frame(width:target.width,height:target.height)
            }.frame(width:available.width,height:available.height)
                .task {
                    guard !started else { return }
                    started = true
                    do {
                        let result = try await engine.exercisePortrait(inline:inline,expanded:available,split:large) { wide,compact in
                            narrow = compact
                            full = wide
                        }
                        PlaybackCheck.report(result,name:"portrait-output")
                    } catch {
                        PlaybackCheck.report("Portrait failed: \(error.localizedDescription)",name:"portrait-output")
                    }
                }
        }
        .onDisappear { engine.stop() }
    }
}
#endif
