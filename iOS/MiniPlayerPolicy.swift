// GPL-3.0 · MiniPlayerManager, MiniPlayerOverlayLayout/Position/ChromePolicy.
import Foundation

enum MiniPlayerMode: Int, CaseIterable {
    case off, inApp, system, both
    var title:String { ["默认","应用内小窗","桌面画中画","小窗和画中画"][rawValue] }
    func allowsMini(active:Bool,navigating:Bool,stop:Bool,background:Bool,explicit:Bool) -> Bool {
        active && !navigating && (explicit || (!stop && background && (self == .inApp || self == .both)))
    }
    func preferSystem(supported:Bool) -> Bool {
        supported && (self == .system || self == .both)
    }
    func allowsSystem(active:Bool,stop:Bool,background:Bool) -> Bool {
        active && !stop && background && preferSystem(supported:true)
    }
}

// Only the session that handed off its output can re-open a detached detail.
enum PictureReturn {
    case refuse, keep, rebuild
    static func pauseAfterFailure(backgrounded:Bool,background:Bool,stop:Bool) -> Bool {
        backgrounded && (!background || stop)
    }
    static func target(current:Bool,authorized:Bool,attached:Bool,restoring:Bool,otherPresentation:Bool) -> Self {
        guard current,authorized,!restoring else { return .refuse }
        if attached { return .keep }
        return otherPresentation ? .refuse : .rebuild
    }
}

// A later detail or a second trip through the mini player invalidates delayed
// disappear, restore and close callbacks, even for the same BV and CID.
struct VideoSeat: Equatable {
    private(set) var detail:UUID?
    private(set) var floating:UUID?
    var ownsDetail:Bool { detail != nil && floating == nil }
    mutating func enter(_ token:UUID) {
        detail = token
        floating = nil
    }
    mutating func leave(_ token:UUID,to mini:UUID?) -> Bool {
        guard detail == token else { return false }
        detail = nil
        floating = mini
        return true
    }
    mutating func take(_ token:UUID,detail next:UUID?) -> Bool {
        guard floating == token else { return false }
        floating = nil
        detail = next
        return true
    }
}

struct MiniLayout {
    enum Side { case left, right }
    let width,height,minWidth,maxWidth,defaultWidth:Double
    let minX,maxX,minY,maxY,radius,handleWidth,handleHeight:Double

    private static func dimensions(_ ratio:Double,_ width:Double,_ base:Double) -> (w:Double,h:Double) {
        if ratio >= 1 {
            let w = max(120,width)
            return (w,w / ratio)
        }
        let scale = max(width / 220,0.5)
        let h = min(450,max(160,min(320,max(180,base * 1.55)) * scale))
        return (h * ratio,h)
    }
    init(screen:CGSize,aspect:Double,requested:Double?) {
        let w = screen.width.isFinite ? max(1,Double(screen.width)) : 1
        let h = screen.height.isFinite ? max(1,Double(screen.height)) : 1
        let defaults:(Double,Double,Double,Double,Double,Double,Double,Double)
        if w >= 1600 { defaults = (320,180,16,60,120,18,44,52) }
        else if w >= 840 { defaults = (300,168,14,56,110,17,42,50) }
        else if w >= 600 { defaults = (280,157,12,50,100,16,40,48) }
        else { defaults = (220,130,12,50,100,16,40,48) }
        let (base,tall,padding,top,bottom,r,handleW,handleH) = defaults
        let ratio = aspect.isFinite && aspect > 0 ? min(2.39,max(0.45,aspect)) : 16.0 / 9
        let spaceW = max(1,w - 2 * padding)
        let spaceH = max(1,h - 2 * padding - top - bottom)
        let reference = Self.dimensions(ratio,base,tall)
        let high = max(1,base * min(1.75,spaceW / reference.w,spaceH / reference.h))
        let low = min(high,max(168,base * 0.75))
        defaultWidth = base
        minWidth = low
        maxWidth = high
        let requestedWidth = requested.flatMap { $0.isFinite ? $0 : nil } ?? base
        let size = Self.dimensions(ratio,min(high,max(low,requestedWidth)),tall)
        let scale = min(1,spaceW / size.w,spaceH / size.h)
        width = size.w * scale
        height = size.h * scale
        minX = min(padding,max(0,w - width))
        minY = min(top + padding,max(0,h - height))
        maxX = max(minX,w - padding - width)
        maxY = max(minY,h - padding - bottom - height)
        radius = r
        handleWidth = handleW
        handleHeight = handleH
    }
    func clamp(_ point:CGPoint?) -> CGPoint {
        let x = point.map { Double($0.x) } ?? maxX,y = point.map { Double($0.y) } ?? maxY
        return CGPoint(x:x.isFinite ? min(maxX,max(minX,x)) : maxX,
                       y:y.isFinite ? min(maxY,max(minY,y)) : maxY)
    }
    func stash(_ x:Double,previous:Side?) -> Side? {
        guard x.isFinite else { return nil }
        if minX - x >= 28 * (previous == .left ? 0.65 : 1) { return .left }
        if x - maxX >= 28 * (previous == .right ? 0.65 : 1) { return .right }
        return nil
    }
    var close:Bool { width >= 96 }
    var expand:Bool { width >= (bottom ? 144 : 192) }
    var bottom:Bool { height >= 104 }
    var headerPlay:Bool { !bottom && width >= 144 }
    var seek:Bool { bottom && width >= 184 }
}
