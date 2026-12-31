// GPL-3.0 · GamepadControlEngine and GamepadAxisNormalizer (711).
import Foundation

struct PlayerPadPolicy {
    static let stepKey = "playerPadSeekStep"
    static func step(_ value:Int,legacy:Int) -> Int {
        if (3...60).contains(value) { return value }
        return (5...60).contains(legacy) ? legacy : 10
    }
    typealias Slot = PlayerPadConfig.Slot
    enum Direction:Equatable { case left,right,up,down }
    enum Action:Equatable {
        case key(PlayerKeyAction),back,boost(Bool),light(Double),legend
    }
    struct Frame:Sendable {
        var buttons = Set<PlayerPadConfig.Button>()
        var left = 0.0,right = 0.0
        var dx = 0.0,dy = 0.0
        var x = 0.0,y = 0.0
    }
    struct Layout {
        let slots:[PlayerPadConfig.Button:Slot]
        let step:Int
        let deadzone:Double
        init(_ config:PlayerPadConfig,controller:String,step:Int) {
            var mapped:[PlayerPadConfig.Button:Slot] = [:]
            for slot in Slot.allCases {
                if let key = config.button(slot,controller:controller),mapped[key] == nil { mapped[key] = slot }
            }
            slots = mapped
            self.step = min(60,max(3,step))
            deadzone = config.deadzone
        }
    }
    private(set) var armed = false
    private var down = Set<Slot>()
    private var left = false,right = false
    private var heldSince:Double?
    private var direction:Direction?
    private var repeatAt:Double = 0
    private var lastStep:Double?
    private var lastFrame:Double?
    private var stickActive = false
    var needsFrames:Bool {
        armed && (heldSince != nil || direction != nil || stickActive || right)
    }
    static func trigger(_ value:Double,was:Bool) -> Bool {
        value.isFinite && value >= (was ? 0.30 : 0.55)
    }
    static func stick(_ x:Double,_ y:Double,deadzone:Double) -> (Double,Double) {
        guard x.isFinite,y.isFinite,deadzone.isFinite,abs(x) <= 1,abs(y) <= 1 else { return (0,0) }
        let radius = hypot(x,y),dead = min(0.45,max(0.05,deadzone))
        guard radius > dead else { return (0,0) }
        let scale = min(1,(radius-dead)/(1-dead))/radius
        return (x*scale,y*scale)
    }
    static func dpad(_ x:Double,_ y:Double) -> Direction? {
        guard x.isFinite,y.isFinite,max(abs(x),abs(y)) >= 0.5 else { return nil }
        // GameController's positive Y points up, unlike Android HAT_Y.
        if abs(x) >= abs(y) { return x < 0 ? .left : .right }
        return y > 0 ? .up : .down
    }
    mutating func update(_ frame:Frame,layout:Layout,now:Double,expanded:Bool,locked:Bool) -> [Action] {
        guard now.isFinite,now >= 0,now >= (lastFrame ?? 0) else {
            let restore = right
            self = Self()
            return restore ? [.boost(false)] : []
        }
        let dt = min(0.05,max(0,now-(lastFrame ?? now)))
        lastFrame = now
        let keys = Set(frame.buttons.compactMap { layout.slots[$0] })
        let hat = Self.dpad(frame.dx,frame.dy)
        let (x,y) = Self.stick(frame.x,frame.y,deadzone:layout.deadzone)
        // No held command may cross a sheet, controller change, or new CID.
        guard armed else {
            armed = keys.isEmpty && hat == nil && frame.left < 0.30 && frame.right < 0.30 &&
                (!expanded || (x == 0 && y == 0))
            return []
        }
        let pressed = keys.subtracting(down)
        let released = down.subtracting(keys)
        down = keys
        left = Self.trigger(frame.left,was:left)
        let toggleLock = expanded && (pressed.contains(.lock) || (left && pressed.contains(.hud)))
        if toggleLock || locked {
            let stop = right
            right = false
            heldSince = nil
            direction = nil
            stickActive = false
            var actions:[Action] = stop ? [.boost(false)] : []
            if toggleLock { actions.append(.key(.slot(.lock))) }
            return actions
        }
        if pressed.contains(.back) {
            let stop = right
            self = Self()
            return stop ? [.boost(false),.back] : [.back]
        }
        var actions:[Action] = []
        let boost = Self.trigger(frame.right,was:right)
        if boost != right {
            right = boost
            actions.append(.boost(boost))
        }
        if pressed.contains(.fullscreen) { heldSince = now }
        if let start = heldSince {
            if now >= start+0.52 {
                heldSince = nil
                actions.append(.key(.slot(.triple)))
                return actions
            } else if released.contains(.fullscreen) {
                heldSince = nil
                actions.append(.key(.slot(.fullscreen)))
                return actions
            }
        }
        if pressed.contains(.play) || pressed.contains(.confirm) { actions.append(.key(.slot(.play))) }
        if pressed.contains(.danmaku) { actions.append(.key(.slot(.danmaku))) }
        if pressed.contains(.mute) { actions.append(.key(.slot(.mute))) }
        if pressed.contains(.hud) { actions.append(.legend) }
        if pressed.contains(.like) { actions.append(.key(.slot(.like))) }
        let prev = pressed.contains(.backward),next = pressed.contains(.forward)
        if prev != next {
            if left { actions.append(.key(.slot(next ? .next : .previous))); return actions }
            actions.append(.key(.step(next ? layout.step : -layout.step)))
        }
        if let hat,hat != direction || now >= repeatAt {
            repeatAt = now + (hat == direction ? 0.095 : 0.320)
            switch hat {
            case .left,.right:if prev == next { actions.append(.key(.step(hat == .left ? -5 : 5))) }
            case .up,.down:actions.append(.key(.volume(hat == .up ? 1 : -1)))
            }
        }
        direction = hat
        stickActive = expanded && (x != 0 || y != 0)
        if stickActive && hat == nil && prev == next {
            if abs(y) >= abs(x) {
                let level = y*dt*0.75
                if abs(level) > 0.004 { actions.append(.light(level)) }
            } else if now >= (lastStep ?? -1)+0.320 {
                lastStep = now
                actions.append(.key(.step(x > 0 ? 5 : -5)))
            }
        }
        return actions
    }
}
