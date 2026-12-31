// GPL-3.0 · VideoDetailInlineCollapseState, VideoDetailInlineCollapseMotion
// and PlayerCollapsePlaybackEffect. UI coordinates are SwiftUI points.
import SwiftUI

@MainActor @Observable final class InlinePlayerMotion {
    @ObservationIgnored private var travel = InlineTravel()
    private(set) var visible = InlineTravel()
    private func updateHeight() {
        if travel.differsInHeight(from:visible) { visible = travel }
    }
    private(set) var restoreRevision = 0
    @ObservationIgnored private var owner:UUID?
    @ObservationIgnored private var offsets = [Int:Double]()
    @ObservationIgnored private var appliedRelated:UUID?
    @ObservationIgnored private var command:InlinePauseOwner?

    func attach(_ layout:InlineViewport) -> UUID {
        let id = UUID()
        owner = id
        if layout.key != travel.viewport?.key {
            offsets.removeAll()
            appliedRelated = nil
        }
        travel.attach(layout)
        visible = travel
        command = nil
        return id
    }
    func detach(_ id:UUID?) {
        guard let id,owner == id else { return }
        owner = nil
        travel.interrupt()
        command = nil
    }
    func offset(_ section:Int) -> Double { offsets[section] ?? 0 }
    func owns(_ id:UUID?) -> Bool { id != nil && id == owner }
    func remember(_ list:Double,section:Int,owner id:UUID?) {
        guard let id,owner == id,list.isFinite else { return }
        offsets[section] = max(0,list)
    }
    func takeRelated(_ target:RelatedScrollTarget,owner id:UUID?) -> Bool {
        guard owns(id),appliedRelated != target.id else { return false }
        appliedRelated = target.id
        return true
    }
    func begin(_ id:UUID?,at y:Double,engine:Transport) -> Int? {
        guard let id,owner == id else { return nil }
        command = engine.currentInlineCommand
        return travel.begin(at:y)
    }
    func follow(_ token:Int,y:Double) -> Double? {
        let list = travel.follow(token,y:y)
        updateHeight()
        return list
    }
    func release(_ token:Int,speed:Double) { travel.release(token,speed:speed) }

    func finish(_ token:Int,y:Double,engine:Transport,reduced:Bool,
                settled:@escaping @MainActor (InlineTravel.Finish) -> Void) {
        guard token == travel.generation,let visit = owner else { return }
        let output = engine.outputRevision
        let seat = engine.seat.detail
        var result:InlineTravel.Finish?
        let captured = command
        let animate = !reduced && travel.viewport?.snapOnRelease == true
        withAnimation(animate ? .easeOut(duration:0.18) : nil,completionCriteria:.logicallyComplete) {
            result = travel.finish(token,y:y)
            updateHeight()
            if let result { settled(result) }
        } completion: { [weak self,weak engine] in
            guard let self,let engine,let result,let collapsed = result.collapsed,
                  self.travel.generation == result.generation,self.owner == visit,
                  self.travel.viewport?.visible == true,self.travel.viewport?.enabled == true,
                  engine.outputRevision == output,engine.seat.detail == seat,seat != nil,
                  !engine.requestingPicture,!engine.dlna.active,!engine.dlna.busy,
                  let captured,UIApplication.shared.applicationState == .active else { return }
            engine.settledInlinePlayer(collapsed:collapsed,command:captured)
        }
    }
    // Invalidate a pending snap before pushing a related detail. The old
    // completion must not pause or resume the player now owned by that page.
    func holdForNavigation() {
        travel.interrupt()
        command = nil
    }
    func expand(engine:Transport,reduced:Bool) {
        let key = engine.currentInlineCommand
        withAnimation(reduced ? nil : .easeOut(duration:0.18)) {
            travel.expand()
            visible = travel
            restoreRevision &+= 1
        }
        if let key { engine.settledInlinePlayer(collapsed:false,command:key) }
    }
}

@MainActor struct InlinePlayerPane {
    let motion:InlinePlayerMotion
    let layout:InlineViewport
    let engine:Transport
    let reduced:Bool
    var travel:Double { motion.visible.display(layout) }
    var progress:Double { layout.range > 0 ? travel/layout.range : 0 }
    var remaining:Double { max(0,layout.range-travel) }
    var toolbar:InlinePresentationPolicy.Stage {
        InlinePresentationPolicy.stage(progress:progress,compact:layout.compact,
                                       blocked:!layout.visible || !layout.enabled)
    }
    var folded:Bool { toolbar == .covered }
}

// Reserve the entire travel inside the scroll view. Its viewport height remains
// constant while the player moves, so shrinking it cannot feed back into dy.
struct InlineScrollingContent<Content:View>:View {
    let pane:InlinePlayerPane
    let tracker:DiscussionPosition
    @ViewBuilder let content:() -> Content
    var body:some View {
        GeometryReader { proxy in
            ScrollView {
                // Reserve the minimum travel independently. Proposing that
                // height to a short VStack stretches horizontal chapter lists.
                ZStack(alignment:.topLeading) {
                    if pane.layout.range > 0 {
                        Color.clear.frame(height:proxy.size.height)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    content()
                }
                .padding(.top,CGFloat(pane.layout.range))
            }
            .modifier(tracker)
        }
        .padding(.top,-CGFloat(pane.remaining))
        .clipped()
        .contentShape(.rect)
    }
}
