// GPL-3.0 · VideoContentSection and VerticalPriorityPagerGesture (710).
import SwiftUI
import UIKit

@MainActor final class DetailPagingRecognizer:UIGestureRecognizer {
    var region:DetailPagingPolicy.Region?
    var blocked:[CGRect] = []
    private var finger:UITouch?
    private(set) var track:DetailPagingPolicy.Track?
    private(set) var ticket = UUID()
    // Resolve direction before allowing the enclosing vertical list to
    // collapse the player. A horizontal chapter row owns the whole touch.
    override func shouldBeRequiredToFail(by other:UIGestureRecognizer) -> Bool {
        guard isEnabled,let list = other.view as? UIScrollView,list.panGestureRecognizer === other else { return false }
        return !Self.horizontal(list) && (list.alwaysBounceVertical || list.contentSize.height > list.bounds.height)
    }
    private static func horizontal(_ list:UIScrollView) -> Bool {
        list.isScrollEnabled && (list.alwaysBounceHorizontal || list.contentSize.width >
            list.bounds.width-list.adjustedContentInset.left-list.adjustedContentInset.right+1)
    }
    static func yields(_ touch:UITouch,through host:UIView?) -> Bool {
        var view = touch.view
        while let child = view {
            if child is UITextField || child is UISlider || child is UISwitch ||
                (child as? UITextView)?.isEditable == true { return true }
            if let scroll = child as? UIScrollView,horizontal(scroll) { return true }
            if child === host { break }
            view = child.superview
        }
        return false
    }
    private func abort() { state = state == .possible ? .failed : .cancelled }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard finger == nil,touches.count == 1,let touch = touches.first,let region,
              !Self.yields(touch,through:view),
              let entry = DetailPagingPolicy.Track(region:region,down:touch.location(in:nil),
                  time:touch.timestamp,blocked:blocked) else { abort(); return }
        ticket = UUID()
        track = entry
        finger = touch
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let finger,touches.contains(finger),var sample = track else { abort(); return }
        let action = sample.move(finger.location(in:nil),time:finger.timestamp,current:region)
        track = sample
        switch action {
        case .wait:break
        case .yield:abort()
        case .claim:state = state == .possible ? .began : .changed
        }
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        guard let finger,touches.contains(finger),var sample = track,sample.active,
              sample.move(finger.location(in:nil),time:finger.timestamp,current:region) == .claim
        else { abort(); return }
        track = sample
        state = .ended
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) { abort() }
    override func reset() {
        super.reset()
        finger = nil
        track = nil
    }
}

private struct DetailPagingGesture:UIGestureRecognizerRepresentable {
    let region:DetailPagingPolicy.Region?
    let blocked:[CGRect]
    let action:(DetailPagingRecognizer) -> Void
    func makeUIGestureRecognizer(context:Context) -> DetailPagingRecognizer {
        let recognizer = DetailPagingRecognizer(target:nil,action:nil)
        recognizer.cancelsTouchesInView = true
        updateUIGestureRecognizer(recognizer,context:context)
        return recognizer
    }
    func updateUIGestureRecognizer(_ recognizer:DetailPagingRecognizer,context:Context) {
        recognizer.region = region
        recognizer.blocked = blocked
        if recognizer.isEnabled != (region != nil) { recognizer.isEnabled = region != nil }
    }
    func handleUIGestureRecognizerAction(_ recognizer:DetailPagingRecognizer,context:Context) { action(recognizer) }
}

// Only the selected detail list is mounted. Reuse its existing independent
// reading anchors, comment cursor and player displacement on settlement.
struct DetailPagingSurface:ViewModifier {
    let region:DetailPagingPolicy.Region?
    let blocked:[CGRect]
    let reduced:Bool
    @Binding var held:UUID?
    let begin:() -> Void
    let select:(DetailPagingPolicy.Region,Int) -> Void
    let name:(Int) -> String
    @State private var ticket:UUID?
    @State private var distance:CGFloat = 0
    private func release(animated:Bool) {
        if let ticket,ticket == held { held = nil }
        ticket = nil
        withAnimation(animated && !reduced ? .easeOut(duration:0.16) : nil) { distance = 0 }
    }
    private func receive(_ recognizer:DetailPagingRecognizer) {
        let touch = recognizer.ticket
        if recognizer.state == .began,let region,recognizer.track?.region == region {
            ticket = touch
            held = touch
            begin()
        }
        guard touch == ticket,touch == held else { return }
        guard let region,let sample = recognizer.track,sample.region == region else { release(animated:false); return }
        switch recognizer.state {
        case .began,.changed:
            distance = region.adjacent(sample.distance) == nil ? 0 : sample.distance
        case .ended:
            let target = sample.destination(current:region)
            release(animated:true)
            if let target { select(region,target) }
        default:release(animated:true)
        }
    }
    func body(content:Content) -> some View {
        let shift = min(72,abs(distance)*0.42)
        content
            .offset(x:reduced ? 0 : (distance < 0 ? -shift : shift))
            .overlay {
                if let region,let next = region.adjacent(distance),shift > 2 {
                    let forward = (distance < 0) != region.rtl
                    VStack(spacing:4) {
                        Image(systemName:forward ? "chevron.forward" : "chevron.backward")
                        Text(verbatim:name(next)).font(.caption.bold()).lineLimit(1)
                    }
                    .padding(8).background(.regularMaterial,in:.rect(cornerRadius:12))
                    .opacity(min(1,Double(shift)/24))
                    .padding(.horizontal,8)
                    .frame(maxWidth:.infinity,alignment:forward ? .trailing : .leading)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DetailPagingGesture(region:region,blocked:blocked,action:receive))
            .onChange(of:region) { if ticket != nil { release(animated:false) } }
            .onDisappear { if ticket != nil { release(animated:false) } }
    }
}
