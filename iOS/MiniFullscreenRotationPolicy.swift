// GPL-3.0 · FullscreenPlayerOverlay.kt / shouldWaitForFullscreenLandscapeRotation.
import Foundation

// ContinuousPlayerTransitionPolicy / VideoDetailBackPolicy. The existing
// AVKit controller stays in the fullscreen slot until the window has rotated.
struct InlineRotationReturn:Equatable,Sendable {
    enum Phase:Equatable,Sendable { case inline,waitingForPortrait,collapsing }
    private(set) var phase:Phase = .inline
    private(set) var revision:UUID?
    var consumesBack:Bool { phase != .inline }
    mutating func begin() {
        guard phase == .inline else { return }
        revision = UUID()
        phase = .waitingForPortrait
    }
    mutating func collapse(_ ticket:UUID,landscape:Bool,timeout:Bool = false) -> Bool {
        guard ticket == revision,phase == .waitingForPortrait,!landscape || timeout else { return false }
        phase = .collapsing
        return true
    }
    mutating func finish(_ ticket:UUID) {
        guard ticket == revision,phase == .collapsing else { return }
        self = Self()
    }
}

// PlayerAutoRotateObserver and PlayerRotationSensitivity (700).
// Accelerometer samples are consumed in memory only by the visible detail.
struct PlayerRotation:Equatable,Sendable {
    static let enabledKey = "auto_rotate_enabled"
    static let holdKey = "landscape_hold_enabled"
    static let sensitivityKey = "player_rotation_sensitivity"

    enum Target:Sendable { case upright,topLeft,topRight }
    enum Sensitivity:Int,CaseIterable,Sendable {
        case standard,steady,sensitive
        var title:String { ["标准","稳重","灵敏"][rawValue] }
        var thresholds:(snap:Int,enter:Int,keep:Int) {
            switch self {
            case .standard:return (25,60,40)
            case .steady:return (15,70,50)
            case .sensitive:return (35,50,35)
            }
        }
        func candidate(_ degrees:Int,expanded:Bool) -> Target? {
            guard degrees != -1 else { return nil }
            let angle = (degrees % 360 + 360) % 360
            let t = thresholds
            if angle <= t.snap || angle >= 360 - t.snap { return .upright }
            let edge = expanded ? t.keep : t.enter
            if (edge...(180-edge)).contains(angle) { return .topRight }
            if ((180+edge)...(360-edge)).contains(angle) { return .topLeft }
            return nil // upside down can be the midpoint of a side-to-side flip
        }
    }
    static func degrees(x:Double,y:Double,z:Double) -> Int? {
        guard x.isFinite,y.isFinite,z.isFinite else { return nil }
        let plane = x*x + y*y
        guard plane > 0.16,(0.49...1.69).contains(plane + z*z) else { return nil }
        return (Int((atan2(x,-y) * 180 / Double.pi).rounded()) + 360) % 360
    }
    static func wholeWindow(_ size:CGSize,screen:CGSize) -> Bool {
        let a = min(size.width,size.height),b = max(size.width,size.height)
        let x = min(screen.width,screen.height),y = max(screen.width,screen.height)
        guard [a,b,x,y].allSatisfy({ $0.isFinite && $0 > 1 }) else { return false }
        return !(a + 4 < x && a < x * 0.94 || b + 4 < y && b < y * 0.94)
    }

    // The sensor and the deferred UIKit orientation request share this
    // identity. It contains neither a device name nor a persistent route ID.
    struct Source:Equatable,Sendable {
        let detail,playback,route:UUID
        let window:ObjectIdentifier
        init?(detail:UUID,playback:UUID,route:UUID,window:ObjectIdentifier,
              foreground:Bool,focused:Bool,picture:Bool,receiver:Bool,interrupted:Bool) {
            guard foreground,focused,!picture,!receiver,!interrupted else { return nil }
            self.detail = detail
            self.playback = playback
            self.route = route
            self.window = window
        }
    }

    // PhoneAutoRotateSensorEffect retires both settle timestamps when
    // observation stops. Manual portrait / fullscreen holds live separately.
    mutating func restartObservation() {
        last = nil
        appliedAt = nil
        manualAt = nil
        deferred = nil
    }
    private var waitForUpright = false
    private var waitForLandscape = false
    private var last:Target?
    private var appliedAt:Double?
    private var manualAt:Double?
    private struct Deferred:Equatable,Sendable {
        let sample:Int
        let until:Double
    }
    private var deferred:Deferred?
    mutating func manual(expanding:Bool,now:Double? = nil) {
        waitForUpright = !expanding
        waitForLandscape = expanding
        last = nil
        appliedAt = nil
        manualAt = now.flatMap { $0.isFinite ? $0 : nil }
        deferred = nil
    }
    mutating func cancelPending() { deferred = nil }
    // Only the current scene's sensor loop can consume a deferred reading.
    mutating func reconsider(expanded:Bool,hold:Bool,sensitivity:Sensitivity,now:Double) -> Target? {
        guard let request = deferred,now.isFinite,now >= request.until else { return nil }
        deferred = nil
        guard now-request.until <= 0.3 else { return nil }
        return update(request.sample,expanded:expanded,hold:hold,sensitivity:sensitivity,now:now)
    }
    mutating func update(_ sample:Int,expanded:Bool,hold:Bool,sensitivity:Sensitivity,now:Double) -> Target? {
        deferred = nil
        // A manual expansion can rotate the window before the phone moves.
        guard now.isFinite,let target = sensitivity.candidate(sample,expanded:expanded && !waitForLandscape)
        else { return nil }
        if waitForUpright {
            if target == .upright { waitForUpright = false }
            return nil
        }
        if target == .upright {
            guard expanded,!waitForLandscape,!hold else { return nil }
        } else { waitForLandscape = false }
        if let manualAt,now >= manualAt,now < manualAt+0.5,
           (target == .upright) == expanded {
            deferred = .init(sample:sample,until:manualAt+0.5)
            return nil
        }
        manualAt = nil
        if let last,let appliedAt,now >= appliedAt {
            let sameAxis = (last == .upright) == (target == .upright)
            if !sameAxis && now < appliedAt+0.5 {
                deferred = .init(sample:sample,until:appliedAt+0.5)
                return nil
            }
            if target == last,expanded == (target != .upright) { return nil }
        }
        last = target
        appliedAt = now
        return target
    }
}

enum MiniFullscreenRotationPolicy {
    static let timeoutMS = 450
    // Compare the scene and its own display in points. The axes can change
    // in different layout passes during a rotation. iPad never requests a
    // phone orientation, including Stage Manager and split windows.
    static func shouldWait(expanding:Bool,request:PhoneExpansion?,portrait:Bool,
                           window:CGSize,screen:CGSize,timedOut:Bool = false) -> Bool {
        guard expanding,!timedOut,request == .horizontal,portrait,
              window.width.isFinite,window.height.isFinite,screen.width.isFinite,screen.height.isFinite,
              window.height > window.width,window.width > 1 else { return false }
        let short = min(screen.width,screen.height),long = max(screen.width,screen.height)
        guard short > 1,short < 600 else { return false }
        return abs(window.width - short) <= 1 && abs(window.height - long) <= 1
    }
}
