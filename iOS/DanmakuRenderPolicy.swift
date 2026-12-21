// GPL-3.0 · DanmakuDensity, RenderClock, DanmakuController and DanmakuOverlayViewPolicy.
import Foundation

struct DanmakuRenderPolicy {
    // Authored coordinates are relative to the video in the content overlay.
    // AVKit can finish fitting the video after the last paused SwiftUI update.
    struct Placement:Equatable {
        let rect:CGRect
        let overlay:CGSize
        init?(_ rect:CGRect,overlay:CGSize) {
            guard rect.origin.x.isFinite,rect.origin.y.isFinite,rect.width.isFinite,rect.height.isFinite,
                  overlay.width.isFinite,overlay.height.isFinite,rect.width > 1,rect.height > 1,
                  overlay.width > 1,overlay.height > 1,!rect.isNull,!rect.isInfinite else { return nil }
            self.rect = rect
            self.overlay = overlay
        }
    }

    // Compare submission order, never media time. A new playhead can move
    // backwards and the same segment revision can be drawn with new filters.
    struct FrameOrder {
        private var newest:UInt64 = 0
        mutating func accept(_ issued:UInt64) -> Bool {
            guard issued >= newest else { return false }
            newest = issued
            return true
        }
    }

    enum Load:Equatable { case idle, active, sparse }
    enum Preference:Int,Equatable { case automatic, saving, smooth }
    enum Thermal:Equatable { case normal, elevated, critical }
    private(set) var load = Load.idle
    private var sparseSince:Double?
    private var elapsed = 0.0
    private var last:Double?

    // Use monotonic wall time only while playing. Neither a 2x rate nor time spent
    // paused counts twice towards the three-second sparse window.
    mutating func running(_ playing:Bool,now:Double) {
        guard now.isFinite else { return }
        if let last { elapsed += max(0,now - last) }
        last = playing ? max(now,last ?? now) : nil
    }
    mutating func reset() { self = Self() }
    mutating func draw(visible:Int,now:Double,delay:Int = 0) {
        running(true,now:now)
        if visible == 0 && delay != 0 {
            if delay < 0 || delay >= 3000 {
                load = .idle
                sparseSince = nil
            } else if load == .idle {
                load = .active
                sparseSince = nil
            }
            return
        }
        if visible >= 6 {
            sparseSince = nil
            load = .active
            return
        }
        guard load != .sparse else { return }
        load = .active
        if visible > 3 { sparseSince = nil }
        else if let sparseSince {
            if elapsed - sparseSince >= 3000 { load = .sparse }
        } else { sparseSince = elapsed }
    }

    // Times in the filtered timeline are seconds. The rendering scheduler uses
    // wall milliseconds and resumes half a 160 ms interval before the next row.
    static func delay(visible:Int,time:Double,next:Double?,speed:Double) -> Int {
        guard visible == 0 else { return 0 }
        guard let next,next.isFinite,time.isFinite else { return -1 }
        let rate = speed.isFinite && speed > 0 ? speed : 1
        let millis = (next - time) * 1000 / rate
        guard millis > 160 else { return 0 }
        guard let valid = Int(exactly:millis.rounded(.down)) else { return -1 }
        return valid > 160 ? valid - 80 : 0
    }

    static func target(load:Load,playing:Bool,peak:Double,fps:Double,speed:Double,
                       preference:Preference = .automatic,thermal:Thermal = .normal,
                       supports90:Bool = false,jank:Bool = false) -> Double {
        guard playing,peak.isFinite,peak > 1,load != .idle || preference != .automatic else { return 0 }
        let rate = speed.isFinite && speed > 0 ? speed : 1
        let effective = fps.isFinite && fps > 1 ? min(240,max(1,fps * rate)) : 0
        switch thermal {
        case .critical: return min(30,peak)
        case .elevated: return min((1...31).contains(effective) ? 30 : 60,peak)
        case .normal: break
        }
        switch preference {
        case .saving: return min(60,peak)
        case .smooth: return peak
        case .automatic:
            if jank { return min(60,peak) }
            if load == .sparse,supports90,(1...90).contains(effective) {
                let multiple = 90 / effective
                if abs(multiple - multiple.rounded()) < 0.02 { return min(90,peak) }
            }
            return peak
        }
    }

    // A notification for the same AVPlayerItem can be delivered after a loop,
    // seek or replay. Only latch an end that is still true at delivery time.
    static func terminal(paused:Bool,position:Double,duration:Double) -> Bool {
        guard paused,position.isFinite,duration.isFinite,duration > 0 else { return false }
        return position >= duration - min(0.2,duration * 0.2)
    }

    // A held preference does not mean the display link should still fire.
    // Repeated empty draws must never extend the original release deadline.
    struct Hold {
        private(set) var rate = 0.0
        private(set) var deadline:Double?
        mutating func update(request:Double,immediate:Bool,now:Double) {
            if immediate || !now.isFinite {
                self = Self()
            } else if request.isFinite && request > 0 {
                rate = request
                deadline = nil
            } else if rate > 0 {
                if let deadline {
                    if now >= deadline { self = Self() }
                } else { deadline = now + 5000 }
            }
        }
    }
}
