// GPL-3.0 · VideoPlayerZoomGestureModifier, VideoPlayerSectionPolicy,
// PlayerZoomGestureUiRegressionTest and TwoFingerSpeedGesturePolicy.
import AVKit
import UIKit.UIGestureRecognizerSubclass

// The outer view is never transformed. Keep hit testing, captions, danmaku,
// chapter targets and lock controls fixed while the AVKit child moves.
@MainActor final class PlayerViewport:UIViewController {
    let native:AVPlayerViewController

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
        // A transformed UIView's frame is undefined. Always set bounds and center.
        native.view.bounds = CGRect(origin:.zero,size:view.bounds.size)
        native.view.center = CGPoint(x:view.bounds.midX,y:view.bounds.midY)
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
    private var interrupted = false
    private var lastTime:TimeInterval = 0
    private(set) var multiple = false

    private var swipe:ViewportSwipe?
    var singleKey:(() -> String?)?
    var onSwipe:((ScreenDrag,UIGestureRecognizer.State,CGPoint,CGPoint) -> Void)?
    private func moveSingle(_ touch:UITouch,ended:Bool) {
        guard let view,var current = swipe,!multiple else { return }
        let point = touch.location(in:view)
        let mode = current.update(key:singleKey?(),x:point.x,y:point.y,width:view.bounds.width,
                                  height:view.bounds.height,touches:fingers.count)
        if current.invalid { cancelSingle(); return }
        swipe = current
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
            guard !multiple,let view,let first = fingers.first,let key = singleKey?() else { return }
            let start = first.location(in:view)
            swipe = ViewportSwipe(key:key,x:start.x,y:start.y,width:view.bounds.width,height:view.bounds.height)
            return
        }
        cancelSingle()
        if multiple || fingers.count > 2 {
            interrupted = true
            if !multiple { state = state == .possible ? .failed : .cancelled }
            return
        }
        guard let pair = sample() else { state = state == .possible ? .failed : .cancelled; return }
        if state == .possible { state = .began }
        guard state == .began || state == .changed else { return }
        multiple = true
        trackingPair = true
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
            state = interrupted ? .cancelled : .ended
        }
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        let active = multiple || state == .began || state == .changed
        cancelSingle()
        finish(cancelled:true)
        state = active ? .cancelled : .failed
    }
    private func finish(cancelled:Bool) {
        guard multiple else { return }
        #if DEBUG && targetEnvironment(simulator)
        Self.record(cancelled ? "pair cancelled" : "pair released")
        #endif
        onFinish?(lastTime,cancelled)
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
