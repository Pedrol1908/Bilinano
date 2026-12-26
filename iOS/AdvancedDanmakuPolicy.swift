// GPL-3.0 · DanmakuPlaybackSyncPolicy, AdvancedDanmakuOverlay,
// SpecialDanmakuThermalPolicy (BiliPai 687).
import Foundation
import CoreGraphics

// Only ordinary rows are shifted by the user's offset. Next wake times from
// the two windows must be compared on the unshifted media timeline.
struct DanmakuPlaybackTime:Sendable {
    let media,offset:Double
    init(media:Double,offset:Double = 0) {
        self.media = media.isFinite ? max(0,media) : 0
        self.offset = offset.isFinite ? max(-60,min(60,offset)) : 0
    }
    // A positive delay must keep rows at timestamp zero pending.
    // Segment selection and tap ownership still use nonnegative media time.
    var ordinaryCursor:Double { media - offset }
    var standard:Double { max(0,ordinaryCursor) }
    func next(ordinary:Double?,advanced:Double?) -> Double? {
        let shifted = ordinary.map { $0+offset }
        if let shifted,let advanced { return min(shifted,advanced) }
        return shifted ?? advanced
    }
}

extension AdvancedDanmaku {
    // The upstream window includes both 100 ms shoulders. Progress clamps
    // independently for translation and alpha, including after a late delay.
    var displayWindow:(Double,Double) {
        let start = Double(startTimeMs)
        return ((start-100)/1000,(start+Double(durationMs)+100)/1000)
    }
    static func fontSize(scale:Double) -> CGFloat {
        25 * (scale.isFinite ? min(2,max(0.3,scale)) : 1)
    }
    struct Placement {
        let center:CGPoint
        let alpha,degrees:Double
    }
    func placement(media:Double,bounds:CGRect,text:CGSize) -> Placement? {
        let (start,end) = displayWindow
        guard media >= start,media <= end,
              let elapsed = Int(exactly:(media*1000 - Double(startTimeMs)).rounded(.down)) else { return nil }
        let point = position(at:elapsed)
        // graphicsLayer translates from the top left and rotates about the
        // center. Upstream keeps rotateY in the model without flattening text.
        let center = CGPoint(x:bounds.minX + point.x*bounds.width + text.width/2,
                             y:bounds.minY + point.y*bounds.height + text.height/2)
        return Placement(center:center,alpha:alpha(at:elapsed),degrees:rotateZ.truncatingRemainder(dividingBy:360))
    }
}

// One display link drives both canvases. Preserve every ordinary frame while
// holding only the mode 7 timestamp between permitted VSync boundaries.
struct DanmakuFramePulse {
    private(set) var serial:UInt = 0
    private var last:Double?
    private var generation:UInt?
    private var special:Double?

    static func interval(thermal:DanmakuRenderPolicy.Thermal,count:Int) -> Double {
        switch thermal {
        case .normal: return 0
        case .elevated: return count > 12 ? 0.029166667 : 0.014583333
        case .critical: return 0.029166667
        }
    }
    mutating func step(timestamp:Double,media:Double,jump:UInt,thermal:DanmakuRenderPolicy.Thermal,count:Int) {
        serial &+= 1
        guard count > 0,thermal != .normal,timestamp.isFinite,media.isFinite else {
            last = nil
            special = nil
            return
        }
        if generation == jump,let last,timestamp >= last,
           timestamp-last < Self.interval(thermal:thermal,count:count) { return }
        generation = jump
        last = timestamp
        special = media
    }
    func specialTime(moving:Bool,jump:UInt,media:Double) -> Double? {
        guard moving,jump == generation,let special,abs(special-media) < 0.25 else { return nil }
        return special
    }
}
