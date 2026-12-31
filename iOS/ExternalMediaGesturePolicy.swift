// GPL-3.0 · ExternalMediaPlayerScreen.kt, VideoGestureMode (711).
import Foundation

enum ExternalMediaGesturePolicy {
    enum Tap:Equatable,Sendable {
        case toggle
        case seek(seconds:Int,target:Double)
    }
    enum Axis:Equatable,Sendable { case seek,brightness,volume }

    static func seekable(live:Bool,duration:Double) -> Bool {
        !live && duration > 0 && ExternalMediaPolicy.Handoff.valid(duration)
    }
    static func doubleTap(x:Double,width:Double,live:Bool,position:Double,duration:Double,
                          sides:Bool = true,backward:Int = 10,forward:Int = 10) -> Tap? {
        guard width.isFinite,width > 0,x.isFinite,x >= 0,x <= width else { return nil }
        guard sides,seekable(live:live,duration:duration) else { return .toggle }
        let delta:Int
        if x < width/3 { delta = -PlayerTap.seconds(backward,legacy:10) }
        else if x > width/3*2 { delta = PlayerTap.seconds(forward,legacy:10) }
        else { return .toggle }
        guard ExternalMediaPolicy.Handoff.valid(position) else { return nil }
        return .seek(seconds:delta,target:max(0,min(duration,min(position,duration)+Double(delta))))
    }
    static func boost(live:Bool,playing:Bool,rate:Float) -> Float? {
        guard !live,playing,rate.isFinite,rate > 0,rate <= 3 else { return nil }
        return max(2,rate)
    }

    // Keep iOS system edges and transport controls outside the gesture surface.
    static func accepts(x:Double,y:Double,width:Double,height:Double) -> Bool {
        x >= 24 && x <= width-24 && ScreenDrag.accepts(x:x,y:y,width:width,height:height)
    }
    static func axis(x:Double,width:Double,dx:Double,dy:Double,live:Bool,duration:Double) -> Axis? {
        guard [x,width,dx,dy].allSatisfy(\.isFinite),width > 0,x >= 24,x <= width-24 else { return nil }
        if abs(dx) > abs(dy) {
            return abs(dx) > 8 && seekable(live:live,duration:duration) ? .seek : nil
        }
        guard abs(dy) > 8 else { return nil }
        return x < width/2 ? .brightness : .volume
    }
    static func target(start:Double,dx:Double,width:Double,duration:Double,live:Bool) -> Double? {
        guard seekable(live:live,duration:duration),ExternalMediaPolicy.Handoff.valid(start) else { return nil }
        return ScreenDrag.target(start:min(start,duration),duration:duration,dx:dx,width:width,fixed:90)
    }
    static func level(_ axis:Axis,start:Double,dy:Double,height:Double) -> Double? {
        guard axis != .seek,start.isFinite,dy.isFinite,height.isFinite,height > 0 else { return nil }
        let minimum = axis == .brightness ? PlayerGestureLevel.Kind.brightness.minimum : 0
        return max(minimum,min(1,start-dy/height))
    }
}
