// GPL-3.0 · BiliPai 711 VideoActivity and PrimaryMouseTouchScrollAdapter.
// Scoped to the detail scroll view. No synthesized touches, delegate changes
// on UIScrollView, key-window recognizers, or application event interception.
import SwiftUI
import UIKit
import WebKit

enum DetailMouseEvent {
    case press, wheel, begin(Double), pull(Double), release(Double,Double), finish(Double), cancel
}

struct DetailMouseScroll:UIGestureRecognizerRepresentable {
    let owner:UUID?
    let pull:Bool
    let reduced:Bool
    let event:(DetailMouseEvent) -> Void

    func makeUIGestureRecognizer(context:Context) -> DetailMousePan {
        let pan = DetailMousePan(target:nil,action:nil)
        pan.delegate = pan
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = [.continuous,.discrete]
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        updateUIGestureRecognizer(pan,context:context)
        return pan
    }
    func updateUIGestureRecognizer(_ recognizer:DetailMousePan,context:Context) {
        recognizer.configure(self)
    }
    func handleUIGestureRecognizerAction(_ recognizer:DetailMousePan,context:Context) {
        recognizer.accept()
    }
}

@MainActor final class DetailMousePan:UIPanGestureRecognizer,UIGestureRecognizerDelegate {
    private var configuration:DetailMouseScroll?
    private weak var list:UIScrollView?
    private weak var pressed:UITouch?
    private var pending:DetailMousePolicy.Drag?
    private var active:DetailMousePolicy.Drag?
    private var coast:Task<Void,Never>?
    private var last:Double = 0

    func configure(_ value:DetailMouseScroll) {
        if configuration?.owner != value.owner {
            coast?.cancel()
            coast = nil
            active = nil
            pending = nil
            if isEnabled { isEnabled = false }
        }
        configuration = value
        let enabled = value.owner != nil && UIDevice.current.userInterfaceIdiom == .pad
        if enabled != isEnabled { isEnabled = enabled }
    }

    private var eligible:Bool {
        guard configuration?.owner != nil,let window = view?.window,window.isKeyWindow,
              let scene = window.windowScene,scene.activationState == .foregroundActive,
              !UIAccessibility.isVoiceOverRunning,!UIAccessibility.isSwitchControlRunning,
              !UIAccessibility.isAssistiveTouchRunning else { return false }
        return PlayerRotation.wholeWindow(scene.coordinateSpace.bounds.size,screen:scene.screen.bounds.size)
    }

    private func editing(_ node:UIView) -> Bool {
        if node.isFirstResponder {
            if node is any UITextInput { return true }
            var parent:UIView? = node
            while let child = parent {
                if child is WKWebView { return true }
                parent = child.superview
            }
        }
        return node.subviews.contains { editing($0) }
    }

    private func target(_ touch:UITouch) -> UIScrollView? {
        guard eligible,let window = touch.window,window === view?.window,!editing(window),
              !DetailPagingRecognizer.yields(touch,through:view) else { return nil }
        var node = touch.view
        var result:UIScrollView?
        while let child = node {
            if child is UIControl || child is UITextView || child is WKWebView ||
                child.interactions.contains(where:{ $0 is UITextInteraction }) ||
                child.accessibilityTraits.contains(.button) || child.accessibilityTraits.contains(.adjustable) ||
                child.accessibilityTraits.contains(.link) { return nil }
            if let scroll = child as? UIScrollView {
                guard result == nil,scroll.isScrollEnabled,!scroll.isDragging,!scroll.isDecelerating,
                      scroll.zoomScale == 1,!scroll.alwaysBounceHorizontal,
                      scroll.contentSize.width <= scroll.bounds.width + 1 else { return nil }
                result = scroll
            }
            if child === view { break }
            node = child.superview
        }
        return result
    }

    // Observe wheel/trackpad activity without recognizing a scroll event.
    // UIScrollView retains its native momentum and overscroll. Any press
    // interrupts pending wheel release and a previous mouse coast.
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive event:UIEvent) -> Bool {
        if event.type == .scroll {
            if let pressed,pressed.phase == .began || pressed.phase == .moved || pressed.phase == .stationary {
                return false
            }
            stop()
            if eligible,configuration?.pull == true,event.buttonMask.isEmpty,event.modifierFlags.isEmpty {
                configuration?.event(.wheel)
            }
            return false
        }
        guard event.type == .touches else { return false }
        if let touch = event.allTouches?.first(where:{ $0.phase == .began }) {
            pressed = touch
            stop()
            configuration?.event(.press)
        }
        return eligible && event.buttonMask == .primary && event.modifierFlags.isEmpty
    }

    private func frame(_ scroll:UIScrollView) -> InlineScrollFrame? {
        let inset = scroll.adjustedContentInset
        return InlineScrollFrame(width:scroll.bounds.width,height:scroll.bounds.height,
                                 top:inset.top,bottom:inset.bottom)
    }
    private func limit(_ scroll:UIScrollView) -> Double {
        let inset = scroll.adjustedContentInset
        return max(0,scroll.contentSize.height-scroll.bounds.height+inset.top+inset.bottom)
    }
    private func available(_ scroll:UIScrollView,_ drag:DetailMousePolicy.Drag) -> Bool {
        eligible && configuration?.owner == drag.owner && scroll.window === view?.window &&
            scroll.isScrollEnabled && !scroll.isDragging && !scroll.isDecelerating &&
            drag.frame.accepts(frame(scroll))
    }
    private func primary(_ touches:Set<UITouch>,_ event:UIEvent,ending:Bool = false) -> Bool {
        let count = event.allTouches?.filter { $0.window === view?.window }.count ?? touches.count
        return event.modifierFlags.isEmpty && DetailMousePolicy.primary(
            pointer:touches.first?.type == .indirectPointer,contacts:count,
            buttons:Int(truncatingIfNeeded:event.buttonMask.rawValue),ending:ending)
    }
    private func abort() {
        stop()
        if state == .possible { state = .failed }
        else if state == .began || state == .changed { state = .cancelled }
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard primary(touches,event),let touch = touches.first,let scroll = target(touch),
              let drag = DetailMousePolicy.Drag(owner:configuration?.owner,frame:frame(scroll),
                  offset:scroll.contentOffset.y+scroll.adjustedContentInset.top),
              limit(scroll) > 0 || configuration?.pull == true else { abort(); return }
        pending = drag
        list = scroll
        super.touchesBegan(touches,with:event)
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        guard primary(touches,event),let pending,let list,available(list,pending) else { abort(); return }
        super.touchesMoved(touches,with:event)
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        guard primary(touches,event,ending:true),let pending,let list,available(list,pending) else { abort(); return }
        super.touchesEnded(touches,with:event)
    }
    override func reset() {
        super.reset()
        pending = nil
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
        guard let pending,let list,available(list,pending) else { return false }
        return DetailMousePolicy.vertical(translation(in:list.window))
    }
    override func canPrevent(_ other:UIGestureRecognizer) -> Bool {
        if other === list?.panGestureRecognizer || other is UIScreenEdgePanGestureRecognizer { return false }
        return super.canPrevent(other)
    }

    private func set(_ y:Double,on scroll:UIScrollView) {
        last = y
        // Feed a damped pull to the existing comment indicator without
        // leaving UIKit at a negative offset on an interrupted pointer.
        let point = CGPoint(x:scroll.contentOffset.x,y:max(0,y)-scroll.adjustedContentInset.top)
        if point != scroll.contentOffset { scroll.setContentOffset(point,animated:false) }
    }
    private func stop() {
        coast?.cancel()
        coast = nil
        guard let drag = active else { return }
        active = nil
        if configuration?.owner == drag.owner {
            configuration?.event(.cancel)
        }
    }
    func accept() {
        guard let pending,let list,available(list,pending),let configuration else { stop(); return }
        if state == .began {
            active = pending
            configuration.event(.begin(pending.origin))
        }
        guard active != nil else { return }
        switch state {
        case .began,.changed:
            guard let y = pending.offset(translation:translation(in:list.window).y,limit:limit(list),
                                         pull:configuration.pull) else { stop(); return }
            if configuration.pull { configuration.event(.pull(y)) }
            set(y,on:list)
        case .ended:
            let speed = -Double(velocity(in:list.window).y)
            configuration.event(.release(last,speed))
            if last < 0 { set(0,on:list); settle(); return }
            guard var motion = DetailMousePolicy.Coast(velocity:speed,rate:list.decelerationRate.rawValue,
                                                       reduced:configuration.reduced) else { settle(); return }
            let delay = 1_000_000_000 / max(60,list.window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
            coast = Task { @MainActor [weak self,weak list] in
                var before = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.nanoseconds(delay)) } catch { return }
                    guard let self,let list,!Task.isCancelled else { return }
                    guard self.available(list,pending),self.configuration?.reduced == false,
                          abs(list.contentOffset.y+list.adjustedContentInset.top-self.last) < 1 else {
                        self.stop()
                        return
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    guard let step = motion.delta(seconds:now-before) else { self.settle(); return }
                    before = now
                    let edge = self.limit(list)
                    let y = min(edge,max(0,self.last+step))
                    self.set(y,on:list)
                    if y == 0 || y == edge { self.settle(); return }
                }
            }
        default:stop()
        }
    }
    private func settle() {
        coast = nil
        guard active != nil else { return }
        active = nil
        configuration?.event(.finish(last))
    }
}
