// GPL-3.0 · LargeScreenVideoLayoutPolicy, LargeScreenVideoLayout,
// TabletVideoLayoutPolicy and TabletVideoLayout (BiliPai 700).
import Foundation

// LargeScreenInWindowFullscreenMotion. The destination view is laid out
// once. Only its presentation scale, translation and corner radius change.
struct TabletFullscreenMotion:Equatable,Sendable,Identifiable {
    struct Frame:Equatable,Sendable {
        var x:CGFloat = 0
        var y:CGFloat = 0
        var sx:CGFloat = 1
        var sy:CGFloat = 1
        var radius:CGFloat = 0
        var chrome:CGFloat = 1
    }
    let id = UUID()
    let key:String
    let inline:CGRect
    let window:CGSize
    let entering:Bool
    init?(key:String,inline:CGRect,window:CGSize,entering:Bool,shared:Bool,reduced:Bool) {
        guard shared,!reduced,!key.isEmpty,window.width.isFinite,window.height.isFinite,
              window.width > 1,window.height > 1,inline.width > 1,inline.height > 1,
              inline.minX >= -1,inline.minY >= -1,inline.maxX <= window.width+1,
              inline.maxY <= window.height+1 else { return nil }
        self.key = key
        self.inline = inline
        self.window = window
        self.entering = entering
    }
    func frame(_ progress:CGFloat) -> Frame {
        guard progress.isFinite,progress < 0.999 else { return Frame() }
        let p = max(0,progress),left = 1-p
        let start = entering ? inline : CGRect(origin:.zero,size:window)
        let end = entering ? CGRect(origin:.zero,size:window) : inline
        return Frame(x:(start.midX-end.midX)*left,y:(start.midY-end.midY)*left,
                     sx:p + start.width/end.width*left,sy:p + start.height/end.height*left,
                     radius:entering ? 12*left : 0,chrome:entering ? 1 : max(0,(p-0.2)/0.8))
    }
}

struct LargeScreenDetailPolicy:Equatable,Sendable {
    enum Width:Int,CaseIterable,Sendable {
        case compact,standard,wide,ultraWide
        var scale:CGFloat {
            switch self {
            case .compact:return 0.85
            case .standard:return 1
            case .wide:return 1.15
            case .ultraWide:return 1.30
            }
        }
        var label:String {
            switch self {
            case .compact:return "紧凑"
            case .standard:return "标准"
            case .wide:return "加宽"
            case .ultraWide:return "超宽"
            }
        }
    }
    enum Mode:Equatable,Sendable {
        case phone,legacy,landscape,split,square,three
        var side:Bool { self != .phone }
        var separateFeed:Bool { self == .landscape || self == .split || self == .three }
        var hasIntroTab:Bool { self == .phone || self == .legacy || self == .split }
        var fullHeightSide:Bool { side && self != .square }
        // Preserve explicit choices across resizes. Never select an absent
        // tab or create a second recommendation list below the player.
        func section(_ requested:Int?,commentsFirst:Bool,comments:Bool) -> Int {
            if requested == 2 { return 2 }
            if requested == 1,comments { return 1 }
            if requested == 0,hasIntroTab { return 0 }
            if requested == 3,separateFeed { return 3 }
            if self == .square { return comments ? 1 : 2 }
            if separateFeed { return commentsFirst && comments ? 1 : 3 }
            return 0
        }
    }
    let mode:Mode
    let playerWidth,playerHeight,sideWidth,infoWidth:CGFloat
    static func scaled(_ standard:CGFloat,room:CGFloat,minimum:CGFloat,preset:Width) -> CGFloat {
        let floor = min(standard,280 * Width.compact.scale)
        return min(max(floor,room-minimum),max(floor,standard*preset.scale))
    }
    static func compactHeight(expanded:CGFloat,height:CGFloat) -> CGFloat {
        min(expanded,max(height * 0.25,56))
    }
    static func resolve(_ size:CGSize,enabled:Bool,vertical:Bool,preset:Width,legacy:CGFloat? = nil) -> Self {
        let w = size.width.isFinite ? max(0,size.width) : 0
        let h = size.height.isFinite ? max(0,size.height) : 0
        let fallback = Self(mode:.phone,playerWidth:w,playerHeight:min(w*9/16,h*0.58,max(h-280,h*0.5)),
                            sideWidth:0,infoWidth:w)
        guard enabled,w > 0,h > 0 else { return fallback }
        if let legacy {
            // Live chat, offline items and series keep their existing layout.
            guard w > h*1.15,h >= 320,legacy >= 280,legacy < w else { return fallback }
            return Self(mode:.legacy,playerWidth:w-legacy,playerHeight:h,sideWidth:legacy,infoWidth:0)
        }
        guard w >= 600 else { return fallback }
        let horizontal = w >= 1.2*h
        let full = w*9/16
        guard horizontal || full >= h*0.39 else { return fallback }
        func split(player:CGFloat,height:CGFloat,below:Bool,portrait:Bool) -> Self {
            let standard = w-player
            let side = scaled(standard,room:w,minimum:min(player,300),preset:preset)
            let width = w-side
            let preferred = portrait ? width*16/9 : width*9/16
            let stage = preset == .standard ? height : min(h,preferred)
            let intro = below && h-stage >= 96
            return Self(mode:intro ? .landscape : .split,playerWidth:width,playerHeight:stage,
                        sideWidth:side,infoWidth:intro ? width : 0)
        }
        if vertical {
            let player = h*9/16
            let space = w-player
            if space >= 560 {
                let side = scaled(space/2,room:space,minimum:280,preset:preset)
                return Self(mode:.three,playerWidth:player,playerHeight:h,sideWidth:side,infoWidth:space-side)
            }
            if space >= 280 { return split(player:player,height:h,below:false,portrait:true) }
        }
        if horizontal {
            let preferred = min(w*0.7,max(w*0.5,h*1.08))
            let player = w-min(425,max(280,w-preferred))
            let height = player*9/16
            if h-height < 96 {
                return split(player:min(h*16/9,w-280),height:h,below:false,portrait:vertical)
            }
            return split(player:player,height:height,below:true,portrait:false)
        }
        let side = scaled(w/2,room:w,minimum:280,preset:preset)
        let stage = vertical ? h*0.4 : min(h*0.58,max(h*0.4,full))
        return Self(mode:.square,playerWidth:w,playerHeight:stage,sideWidth:side,infoWidth:w-side)
    }
}
