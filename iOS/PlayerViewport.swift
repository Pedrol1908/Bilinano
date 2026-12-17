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
    private var fingers = Set<UITouch>()
    private var trackingPair = false
    private var interrupted = false
    private var lastTime:TimeInterval = 0
    private(set) var multiple = false

    private func sample() -> Sample? {
        guard let view,fingers.count == 2 else { return nil }
        let points = fingers.map { $0.location(in:view) }
        return Sample(Double(points[0].x),Double(points[0].y),Double(points[1].x),Double(points[1].y))
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        fingers.formUnion(touches)
        lastTime = event.timestamp
        guard fingers.count >= 2 else { return }
        if multiple || fingers.count > 2 {
            interrupted = true
            if !multiple { state = .failed }
            return
        }
        guard let pair = sample() else { state = .failed; return }
        state = .began
        guard state == .began else { return }
        multiple = true
        trackingPair = true
        suppressSingle?(true)
        onBegin?(pair,lastTime)
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        lastTime = event.timestamp
        guard trackingPair,!interrupted,let pair = sample() else { return }
        state = .changed
        onMove?(pair)
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        lastTime = event.timestamp
        fingers.subtract(touches)
        guard multiple else { state = .failed; return }
        // Never switch to a one-finger swipe or a new pair midway through.
        trackingPair = false
        if fingers.isEmpty {
            finish(cancelled:interrupted)
            state = interrupted ? .cancelled : .ended
        }
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        let active = multiple
        finish(cancelled:true)
        state = active ? .cancelled : .failed
    }
    private func finish(cancelled:Bool) {
        guard multiple else { return }
        onFinish?(lastTime,cancelled)
        multiple = false
        suppressSingle?(false)
    }
    override func reset() {
        finish(cancelled:true)
        trackingPair = false
        interrupted = false
        fingers.removeAll()
        super.reset()
    }
}
