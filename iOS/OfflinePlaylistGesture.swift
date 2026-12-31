// GPL-3.0 · BiliPai 710 OfflineVideoPlayerScreen.kt:1736–1765.
import SwiftUI
import UIKit

struct OfflinePlaylistGesture:ViewModifier {
    let engine:Transport
    let key:String
    let size:CGSize
    let enabled:Bool
    let open:() -> Void

    fileprivate func owner(_ host:UIView?) -> OfflinePlaylistGesturePolicy.Owner? {
        guard enabled,let host,host === engine.customScreen,host.window != nil,
              engine.source?.key == key,engine.offline,engine.inFullScreen,
              engine.ready,engine.surfacePlaying,!engine.controlsLocked,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.dlna.active,
              engine.error == nil,engine.storyPrompt == nil,!engine.storySwitching,
              !engine.interacting,engine.dragPreview == nil,!engine.bulletScrubbing,
              !engine.captionSeekPending,!engine.heldRate.pressing,
              !UIAccessibility.isVoiceOverRunning else { return nil }
        return .init(key:key,output:engine.outputRevision,seek:engine.seekRevision,size:host.bounds.size)
    }

    func body(content:Content) -> some View {
        content.background { OfflineSwipeBridge(value:self).allowsHitTesting(false) }
    }
}

// PlayerSurface and NativePlayer are siblings. Put the recognizer on the
// existing UIKit player, never on a transparent layer covering its controls.
private struct OfflineSwipeBridge:UIViewRepresentable {
    let value:OfflinePlaylistGesture
    func makeUIView(context:Context) -> OfflineSwipeAnchor {
        let anchor = OfflineSwipeAnchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }
    func updateUIView(_ anchor:OfflineSwipeAnchor,context:Context) { anchor.bind(value) }
    static func dismantleUIView(_ anchor:OfflineSwipeAnchor,coordinator:()) { anchor.bind(nil) }
}

@MainActor private final class OfflineSwipeAnchor:UIView {
    private(set) var value:OfflinePlaylistGesture?
    private lazy var swipe = OfflineSwipeRecognizer(target:self,action:#selector(accept(_:)))
    func bind(_ next:OfflinePlaylistGesture?) {
        if next?.size != value?.size || next?.key != value?.key || next?.engine !== value?.engine {
            detach()
        }
        value = next
        attach()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        attach()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        attach()
    }
    private func detach() {
        swipe.anchor = nil
        swipe.view?.removeGestureRecognizer(swipe)
    }
    private func attach() {
        guard let value,value.enabled,let window,let host = value.engine.customScreen,
              window === host.window,value.owner(host) != nil else { detach(); return }
        if swipe.view !== host {
            detach()
            swipe.anchor = self
            host.addGestureRecognizer(swipe)
        } else {
            swipe.invalidateIfNeeded()
        }
    }
    @objc private func accept(_ sender:OfflineSwipeRecognizer) {
        guard sender === swipe,let value,sender.take(value) else { return }
        if UserDefaults.standard.object(forKey:OfficialVibration.master) as? Bool != false {
            UIImpactFeedbackGenerator(style:.light).impactOccurred()
        }
        value.open()
    }
}

@MainActor private final class OfflineSwipeRecognizer:UIGestureRecognizer {
    weak var anchor:OfflineSwipeAnchor?
    private var visit:PlayerGestureVisit?
    private var finger:UITouch?
    private var track:OfflinePlaylistGesturePolicy.Track?
    private var claimed = false

    override func shouldRequireFailure(of other:UIGestureRecognizer) -> Bool {
        other is UIScreenEdgePanGestureRecognizer
    }
    private func reserved(_ touch:UITouch,engine:Transport) -> Bool {
        if isSpeedGuideTouch(touch) || engine.fullscreenTools?.captionHit?(touch) == true { return true }
        var node = touch.view
        while let child = node {
            if child is UIControl || child is UITextView || child.accessibilityTraits.contains(.button) ||
                child.accessibilityTraits.contains(.adjustable) { return true }
            if child === view { break }
            node = child.superview
        }
        return false
    }
    private func count(_ event:UIEvent) -> Int {
        event.allTouches?.filter { $0.window === view?.window && $0.type == .direct }.count ?? numberOfTouches
    }
    private func current(_ value:OfflinePlaylistGesture) -> Bool {
        guard let visit,let track,anchor?.window === view?.window,
              visit.current(view,engine:value.engine) else { return false }
        return value.owner(view) == track.owner
    }
    func invalidateIfNeeded() {
        if state == .possible,track != nil,let value = anchor?.value,!current(value) { state = .failed }
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard finger == nil,touches.count == 1,count(event) == 1,let touch = touches.first,
              touch.type == .direct,let value = anchor?.value,let owner = value.owner(view),
              !reserved(touch,engine:value.engine),let visit = PlayerGestureVisit(view,engine:value.engine),
              let track = OfflinePlaylistGesturePolicy.Track(owner:owner,down:touch.location(in:view))
        else { state = .failed; return }
        self.visit = visit
        self.track = track
        finger = touch
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let finger,touches.contains(finger),let value = anchor?.value,var sample = track,
              current(value) else { state = .failed; return }
        let result = sample.move(finger.location(in:view),current:value.owner(view),contacts:count(event),
                                 pressed:finger.phase == .moved,consumed:state != .possible)
        track = sample
        switch result {
        case .wait:break
        case .yield:state = .failed
        case .open:
            claimed = true
            state = .recognized
        }
    }
    func take(_ value:OfflinePlaylistGesture) -> Bool {
        guard state == .recognized,claimed,current(value) else { return false }
        claimed = false
        return true
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        if state == .possible { state = .failed }
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        if state == .possible { state = .failed }
    }
    override func reset() {
        super.reset()
        track = nil
        visit = nil
        finger = nil
        claimed = false
    }
}
