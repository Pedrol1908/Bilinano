// GPL-3.0 · ExternalMediaPlayerScreen.kt, GestureLevelOverlayHost (711).
import AVFoundation
import SwiftUI
import UIKit

// A sibling of the AVPlayerLayer canvas, below the controls. Never install
// recognizers on AVKit, the window or a parent of the control bar.
struct ExternalMediaGestures:View {
    let engine:ExternalMediaEngine
    let live:Bool
    let enabled:Bool
    let token:UUID
    let toggleControls:() -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("holdToSpeed") private var hold = true
    @AppStorage("screenDrags") private var drags = true
    @State private var brightness = 1.0
    @State private var feedback:ExternalMediaHint?

    var body:some View {
        let active = enabled && phase == .active && !voiceOver && engine.error == nil
        let source = ObjectIdentifier(engine.player)
        ZStack {
            Color.black.opacity(1-brightness).allowsHitTesting(false)
            if active {
                ExternalMediaTouchSurface(engine:engine,player:engine.player,token:token,live:live,
                    busy:engine.buffering,playing:engine.playing,hold:hold,drags:drags,
                    brightness:$brightness,feedback:$feedback,toggleControls:toggleControls)
                if let feedback {
                    PlayerFeedbackPill(value:feedback.value)
                        .padding(.horizontal,20).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityHidden(true)
        .onChange(of:active) { if !active { feedback = nil } }
        .onChange(of:source) { feedback = nil; brightness = 1 }
        .onChange(of:token) { feedback = nil }
        .onDisappear { feedback = nil }
        .task(id:feedback?.expiry) {
            guard let id = feedback?.expiry else { return }
            do { try await Task.sleep(for:.milliseconds(700)) } catch { return }
            if feedback?.expiry == id { feedback = nil }
        }
    }
}

private struct ExternalMediaHint {
    let value:PlayerFeedback
    let expiry:UUID?
    init(_ value:PlayerFeedback,transient:Bool) {
        self.value = value
        expiry = transient ? UUID() : nil
    }
}

private struct ExternalMediaTouchSurface:UIViewRepresentable {
    let engine:ExternalMediaEngine
    let player:AVPlayer
    let token:UUID
    let live,busy,playing,hold,drags:Bool
    @Binding var brightness:Double
    @Binding var feedback:ExternalMediaHint?
    let toggleControls:() -> Void

    func makeUIView(context:Context) -> Pad { Pad(self) }
    func updateUIView(_ pad:Pad,context:Context) { pad.update(self) }
    static func dismantleUIView(_ pad:Pad,coordinator:()) { pad.detach() }

    @MainActor final class Pad:UIView,UIGestureRecognizerDelegate {
        typealias P = ExternalMediaGesturePolicy
        private var owner:ExternalMediaTouchSurface
        private let once = UITapGestureRecognizer()
        private let twice = UITapGestureRecognizer()
        private let press = UILongPressGestureRecognizer()
        private let pan = UIPanGestureRecognizer()
        private var boost:UUID?
        private var axis:P.Axis?
        private var pendingX:CGFloat?
        private var start = 0.0
        private var measured = CGSize.zero
        private var resetting = false
        private var levelFeedback = PlayerGestureLevel()
        private let selection = UISelectionFeedbackGenerator()
        private let major = UIImpactFeedbackGenerator(style:.light)
        private let limit = UIImpactFeedbackGenerator(style:.medium)
        private var haptics:Bool {
            UserDefaults.standard.object(forKey:OfficialVibration.master) as? Bool != false
        }
        init(_ owner:ExternalMediaTouchSurface) {
            self.owner = owner
            super.init(frame:.zero)
            backgroundColor = .clear
            isMultipleTouchEnabled = true
            once.addTarget(self,action:#selector(singleTap(_:)))
            twice.numberOfTapsRequired = 2
            twice.addTarget(self,action:#selector(doubleTap(_:)))
            once.require(toFail:twice)
            press.minimumPressDuration = 0.5
            press.allowableMovement = 8
            press.maximumNumberOfTouches = 1
            press.addTarget(self,action:#selector(hold(_:)))
            pan.maximumNumberOfTouches = 1
            pan.addTarget(self,action:#selector(drag(_:)))
            for gesture in [once,twice,press,pan] as [UIGestureRecognizer] {
                gesture.cancelsTouchesInView = false
                gesture.delegate = self
                addGestureRecognizer(gesture)
            }
        }
        required init?(coder:NSCoder) { return nil }

        private var current:Bool {
            !resetting && window?.windowScene?.activationState == .foregroundActive &&
                !UIAccessibility.isVoiceOverRunning && owner.engine.player === owner.player &&
                owner.player.currentItem != nil && owner.engine.error == nil
        }
        private var ready:Bool {
            current && !owner.busy && !owner.engine.buffering && owner.player.currentItem?.status == .readyToPlay
        }
        private func finishBoost() {
            if let boost {
                self.boost = nil
                owner.engine.endGestureBoost(boost)
            }
        }
        private func cancel() {
            // Flush even an as-yet-unrecognized single tap awaiting a second
            // finger-down. It must not reveal controls on a replacement item.
            resetting = true
            let hadFeedback = boost != nil || axis != nil
            finishBoost()
            axis = nil
            pendingX = nil
            for gesture in gestureRecognizers ?? [] {
                gesture.isEnabled = false
                gesture.isEnabled = true
            }
            resetting = false
            if hadFeedback {
                let prior = owner.feedback
                Task { @MainActor [weak self] in
                    guard let self,self.boost == nil,self.axis == nil,prior?.expiry == nil,
                          self.owner.feedback?.expiry == nil else { return }
                    self.owner.feedback = nil
                }
            }
        }
        func update(_ next:ExternalMediaTouchSurface) {
            if owner.token != next.token || owner.player !== next.player || owner.engine !== next.engine ||
                owner.live != next.live || owner.busy != next.busy || owner.hold != next.hold ||
                owner.drags != next.drags || (boost != nil && !next.playing) {
                cancel()
            }
            owner = next
        }
        func detach() { cancel(); isUserInteractionEnabled = false }
        override func willMove(toWindow newWindow:UIWindow?) {
            if newWindow == nil { cancel() }
            super.willMove(toWindow:newWindow)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            if measured != bounds.size { cancel(); measured = bounds.size }
        }
        override func point(inside point:CGPoint,with event:UIEvent?) -> Bool {
            current && P.accepts(x:point.x,y:point.y,width:bounds.width,height:bounds.height)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
            guard current,touch.view === self,touch.type == .direct else { return false }
            if gestureRecognizer === once { return true }
            guard ready else { return false }
            if gestureRecognizer === press {
                return owner.hold && !owner.live && owner.engine.playing && !owner.player.isExternalPlaybackActive
            }
            return gestureRecognizer !== pan || owner.drags
        }
        @objc private func singleTap(_ tap:UITapGestureRecognizer) {
            guard current,tap.state == .ended else { return }
            owner.toggleControls()
        }
        @objc private func doubleTap(_ tap:UITapGestureRecognizer) {
            guard ready,tap.state == .ended else { return }
            let prefs = UserDefaults.standard
            let engine = owner.engine
            guard let action = P.doubleTap(x:tap.location(in:self).x,width:bounds.width,live:owner.live,
                position:engine.resumePosition,duration:engine.duration,
                sides:prefs.object(forKey:"doubleTapSeek") as? Bool != false,
                backward:prefs.integer(forKey:"doubleTapBackwardSeconds"),
                forward:prefs.integer(forKey:"doubleTapForwardSeconds")) else { return }
            switch action {
            case .toggle:
                let pause = engine.wantsPlay && !engine.ended
                if pause { engine.pause() } else { engine.play() }
                if haptics { major.impactOccurred() }
                owner.feedback = .init(.message(pause ? "暂停" : "播放",pause ? "pause.fill" : "play.fill"),transient:true)
            case .seek(let seconds,let target):
                if haptics { selection.selectionChanged() }
                engine.seek(target)
                let title = (seconds > 0 ? "+" : "") + "\(seconds) 秒 · " + Format.clock(Int(target))
                owner.feedback = .init(.message(title,seconds > 0 ? "goforward" : "gobackward"),transient:true)
            }
        }
        @objc private func hold(_ gesture:UILongPressGestureRecognizer) {
            guard !resetting else { return }
            if gesture.state == .began {
                guard ready,owner.hold,axis == nil,boost == nil,!owner.player.isExternalPlaybackActive,
                      let speed = P.boost(live:owner.live,playing:owner.engine.playing,rate:owner.engine.rate),
                      let id = owner.engine.beginGestureBoost(speed) else { return }
                boost = id
                if haptics { major.impactOccurred() }
                owner.feedback = .init(.speed(speed,temporary:true,lockable:false),transient:false)
            } else if boost != nil && (gesture.state != .changed || !ready || !owner.engine.playing) {
                finishBoost()
                owner.feedback = nil
            }
        }
        private func pulse(_ kind:PlayerGestureLevel.Kind,level:Double) {
            guard haptics else { return }
            let prefs = UserDefaults.standard
            let glass = prefs.object(forKey:"glass") as? Bool != false &&
                prefs.object(forKey:"playerGlass") as? Bool != false &&
                !UIAccessibility.isReduceTransparencyEnabled && !UIAccessibility.isDarkerSystemColorsEnabled
            let ms = Int(ProcessInfo.processInfo.systemUptime * 1000)
            switch levelFeedback.sample(level,kind:kind,glass:glass,ms:ms) {
            case .tick:selection.selectionChanged()
            case .major:major.impactOccurred()
            case .boundary:limit.impactOccurred()
            case nil:break
            }
        }
        @objc private func drag(_ gesture:UIPanGestureRecognizer) {
            guard !resetting,boost == nil else { return }
            let ended = gesture.state == .ended
            guard ready,owner.drags,ended || gesture.state == .began || gesture.state == .changed else {
                pendingX = nil
                if axis != nil { axis = nil; owner.feedback = nil }
                return
            }
            let point = gesture.location(in:self)
            let delta = gesture.translation(in:self)
            let size = bounds.size
            let engine = owner.engine
            if gesture.state == .began {
                pendingX = point.x - delta.x
            }
            // UIKit can begin a pan before either component passes 8 pt.
            // Keep the original half until the first decisive movement.
            // A horizontal live drag stays ignored even if it then bends.
            if let pendingX {
                if ended || max(abs(delta.x),abs(delta.y)) > 8 { self.pendingX = nil }
                guard let direction = P.axis(x:pendingX,width:size.width,dx:delta.x,dy:delta.y,
                    live:owner.live,duration:engine.duration) else { return }
                self.pendingX = nil
                axis = direction
                levelFeedback = PlayerGestureLevel()
                switch direction {
                case .seek:
                    start = engine.resumePosition
                    if haptics { selection.selectionChanged() }
                case .brightness:start = owner.brightness
                case .volume:start = Double(engine.gestureVolume)
                }
            }
            guard let axis else { return }
            defer { if ended { self.axis = nil } }
            switch axis {
            case .seek:
                guard let target = P.target(start:start,dx:delta.x,width:size.width,
                                             duration:engine.duration,live:owner.live) else {
                    self.axis = nil
                    owner.feedback = nil
                    return
                }
                let cancel = ScreenDrag.cancel(x:point.x,y:point.y,width:size.width,height:size.height)
                let text = Format.clock(Int(target)) + " / " + Format.clock(Int(engine.duration))
                if ended {
                    guard !cancel,ScreenDrag.commit(start:start,target:target) else {
                        owner.feedback = nil
                        return
                    }
                    if haptics { major.impactOccurred() }
                    engine.seek(target)
                }
                owner.feedback = .init(.message(cancel ? "松手取消" : text,
                    cancel ? "xmark.circle" : "clock"),transient:ended)
            case .brightness,.volume:
                guard let level = P.level(axis,start:start,dy:delta.y,height:size.height) else { return }
                let percent = PlayerFeedback.percentage(level)
                if axis == .brightness {
                    owner.brightness = level
                    owner.feedback = .init(.brightness(percent,raw:level),transient:ended)
                    pulse(.brightness,level:level)
                } else {
                    engine.setGestureVolume(Float(level))
                    owner.feedback = .init(.volume(percent,muted:owner.player.isMuted,raw:level),transient:ended)
                    pulse(.volume,level:level)
                }
            }
        }
    }
}
