// GPL-3.0 · BiliPai 711 PrimaryMouseTouchScrollAdapter, VideoActivity and
// PullToRefreshMouseWheelRelease. Device-specific event handling stays in UIKit.
import Foundation

enum DetailMousePolicy {
    static func primary(pointer:Bool,contacts:Int,buttons:Int,ending:Bool = false) -> Bool {
        pointer && contacts == 1 && (buttons == 1 || (ending && buttons == 0))
    }
    static func vertical(_ movement:CGPoint) -> Bool {
        movement.x.isFinite && movement.y.isFinite && abs(movement.y) > abs(movement.x)
    }

    struct Drag {
        let owner:UUID
        let frame:InlineScrollFrame
        let origin:Double
        init?(owner:UUID?,frame:InlineScrollFrame?,offset:Double) {
            guard let owner,let frame,offset.isFinite,offset >= -0.5 else { return nil }
            self.owner = owner
            self.frame = frame
            origin = max(0,offset)
        }
        // Limit synthetic scrolling to the local list. Only a pull started
        // at the top can reach the comment refresh state; do not synthesize
        // UIScrollView momentum or redraw its refresh control past the edge.
        func offset(translation:Double,limit:Double,pull:Bool) -> Double? {
            guard translation.isFinite,limit.isFinite,limit >= 0 else { return nil }
            let y = origin-translation
            if y < 0,pull,origin <= 0.5 {
                let height = max(1,frame.height)
                return -height * (1-1/(1-y*0.55/height))
            }
            return min(limit,max(0,y))
        }
    }

    // UIKit supplies the actual pointer velocity and list deceleration rate.
    // Integrate the exponential independently of 60/120 Hz presentation.
    struct Coast {
        private(set) var speed:Double
        private let decay:Double
        init?(velocity:Double,rate:Double,reduced:Bool) {
            guard !reduced,velocity.isFinite,abs(velocity) >= 60,rate.isFinite,rate > 0,rate < 1 else { return nil }
            speed = min(10_000,max(-10_000,velocity))
            decay = log(rate)*1000
        }
        mutating func delta(seconds:Double) -> Double? {
            guard seconds.isFinite,seconds > 0,seconds <= 0.1,abs(speed) >= 8 else { return nil }
            let factor = exp(decay * seconds)
            defer { speed *= factor }
            return speed * (factor-1) / decay
        }
    }

    struct Wheel {
        static let delay = 200
        private(set) var ticket:UUID?
        private(set) var offset = 0.0
        mutating func event(pressed:Bool) {
            if pressed { cancel() }
            else { ticket = UUID() }
        }
        mutating func observe(_ y:Double) {
            guard ticket != nil else { return }
            // Smooth trackpad samples can continue after the last wheel tick.
            if y.isFinite,y < 0,y < offset { ticket = UUID() }
            offset = y.isFinite ? y : 0
        }
        mutating func take(_ id:UUID,enabled:Bool,refreshing:Bool) -> Double? {
            guard id == ticket else { return nil }
            defer { cancel() }
            return enabled && !refreshing && offset < 0 ? offset : nil
        }
        mutating func cancel() { ticket = nil; offset = 0 }
    }
}
