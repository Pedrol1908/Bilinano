// GPL-3.0 · VideoDetailInlineCollapseState, PlayerCollapseFlingConnection,
// VideoDetailScrollCoordinator, VideoDetailTransitionPolicy and PlayerCollapseAutoPausePolicy.
import Foundation

// Insets can change without a change in the window bounds (keyboard, split
// view and floating composer). Such a change must not be consumed as drag.
struct InlineScrollFrame:Equatable,Sendable {
    let width,height,top,bottom:Double
    init?(width:Double,height:Double,top:Double,bottom:Double) {
        guard width.isFinite,height.isFinite,top.isFinite,bottom.isFinite,width > 0,height > 0 else { return nil }
        self.width = width
        self.height = height
        self.top = top
        self.bottom = bottom
    }
    func accepts(_ next:Self?) -> Bool {
        guard let next else { return false }
        return abs(width-next.width) < 0.75 && abs(height-next.height) < 0.75 &&
            abs(top-next.top) < 0.75 && abs(bottom-next.bottom) < 0.75
    }
}

// Retain only the list distance. The next real window may have a different
// amount of player travel and a retired pane cannot restore a new owner.
struct InlineScrollBookmark:Equatable,Sendable {
    let owner:UUID
    let offset:Double
    init?(owner:UUID?,offset:Double) {
        guard let owner,offset.isFinite else { return nil }
        self.owner = owner
        self.offset = max(0,offset)
    }
    func target(_ id:UUID?,travel:Double) -> Double? {
        guard id == owner,travel.isFinite,travel >= 0,(offset+travel).isFinite else { return nil }
        return offset+travel
    }
}

struct InlineViewport:Hashable {
    let key:String
    let width,height,expanded:Double
    let enabled,visible:Bool
    var compact = InlinePresentationPolicy.bar
    var snapOnRelease = true
    static func snaps(_ rule:Int,tall:Bool) -> Bool {
        PlayerSurfacePolicy.rule(rule,tall:tall) != .paused
    }
    var range:Double {
        guard enabled,visible,expanded.isFinite,width.isFinite,height.isFinite,width > 0,height > 0,
              compact.isFinite,compact >= 0 else { return 0 }
        return max(0,expanded - compact)
    }
    static func toolbar(_ progress:Double) -> Double { min(1,max(0,(progress-0.55)/0.45)) }
    static func scrim(_ progress:Double) -> Double { min(1,max(0,progress))*0.42 }
    static func target(travel:Double,range:Double,velocity:Double) -> Double? {
        guard travel.isFinite,range.isFinite,range > 0,travel > 0,travel < range else { return nil }
        if velocity.isFinite,abs(velocity) >= 400 { return velocity > 0 ? range : 0 }
        return travel >= range / 2 ? range : 0
    }
}

// Both panes share the player displacement. Their own scroll positions exclude
// the space occupied by the player. No programmatic movement is a play command.
struct InlineTravel {
    private var state = InlineCollapseState()
    private(set) var viewport:InlineViewport?
    private(set) var generation = 0
    private var start:Double?
    private var previous = 0.0
    private var moved = false
    private var direction = 0.0
    private var velocity = 0.0
    var travel:Double { max(0,-state.offsetPx) }
    // Scroll position, velocity and drag tokens do not change the video frame.
    // An attach or an explicit restore always publishes a new layout snapshot.
    func differsInHeight(from displayed:Self) -> Bool { travel != displayed.travel }
    struct Finish:Equatable {
        let travel:Double
        let listOffset:Double
        let collapsed:Bool?
        let generation:Int
        var y:Double { travel + listOffset }
    }
    func display(_ size:InlineViewport) -> Double {
        guard size.enabled,size.visible,viewport?.key == size.key else { return 0 }
        var layout = state
        layout.reconcileLayout(collapseEnabled:size.enabled,collapseRangePx:size.range,
                               widthPx:size.width,heightPx:size.height,expandedHeightPx:size.expanded)
        return min(size.range,max(0,-layout.offsetPx))
    }
    mutating func attach(_ size:InlineViewport) {
        interrupt()
        if viewport?.key != size.key { state = InlineCollapseState() }
        viewport = size
        state.reconcileLayout(collapseEnabled:size.enabled,collapseRangePx:size.range,
                              widthPx:size.width,heightPx:size.height,expandedHeightPx:size.expanded)
    }
    mutating func interrupt() {
        generation &+= 1
        start = nil
        moved = false
        direction = 0
        velocity = 0
    }
    mutating func expand() {
        interrupt()
        state.restore()
    }
    mutating func begin(at y:Double) -> Int {
        interrupt()
        previous = y.isFinite ? max(0,y) : 0
        start = travel
        return generation
    }
    mutating func follow(_ token:Int,y:Double) -> Double? {
        guard generation == token,start != nil,y.isFinite,let viewport else { return nil }
        let next = max(0,y)
        let dy = next-previous
        if abs(dy) >= 0.75 {
            previous = next
            direction = dy
            if viewport.range > 0 {
                // Moving up first shrinks the player. Moving down reveals the
                // player only after the current list has reached its own top.
                let delta = dy > 0 ? -dy : max(0,travel-next)
                // VideoDetailScrollCoordinator checks the clamped movement
                // as well as the incoming delta before tracking a gesture.
                let consumed = min(travel,max(travel-viewport.range,delta))
                if abs(consumed) >= 0.75,state.consume(consumed) != 0 { moved = true }
            }
        }
        return max(0,next-travel)
    }
    mutating func release(_ token:Int,speed:Double) {
        guard token == generation,start != nil,speed.isFinite,direction != 0 else { return }
        velocity = direction > 0 ? abs(speed) : -abs(speed)
    }
    mutating func finish(_ token:Int,y:Double) -> Finish? {
        guard token == generation,let start,let viewport,let list = follow(token,y:y) else { return nil }
        let changed = moved
        let target = changed && viewport.snapOnRelease
            ? InlineViewport.target(travel:travel,range:viewport.range,velocity:velocity) : nil
        if let target { state.updateOffset(-target) }
        let collapsed:Bool?
        if changed && travel == viewport.range && start < travel { collapsed = true }
        else if changed && travel == 0 && start > 0 { collapsed = false }
        else { collapsed = nil }
        interrupt()
        return Finish(travel:travel,listOffset:list,collapsed:collapsed,generation:generation)
    }
}

// The playback item, command counter and generation must all survive until
// settlement. A manual pause, timer, interruption or new part invalidates resume.
struct InlinePauseOwner:Equatable {
    let key:String
    let command:Int
    enum Action { case pause, resume, none }
    static func action(active:Bool,collapsed:Bool,playing:Bool,requested:Bool,ended:Bool,
                       owner:Self?,current:Self) -> Action {
        guard active,!ended else { return .none }
        if collapsed { return playing && requested ? .pause : .none }
        return !playing && !requested && owner == current ? .resume : .none
    }
}
