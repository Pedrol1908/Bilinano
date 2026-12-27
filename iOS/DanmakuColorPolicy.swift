// GPL-3.0 · DanmakuTypeFilterPolicy, DanmakuComposerPolicy, DanmakuRepository,
// DanmakuProto, TextDrawItem, DanmakuViewportPolicy and PortraitVideoPager.
import Foundation

// Stored overrides use opaque ARGB. The two small values are modes,
// so custom #000000 and #000001 must always include their alpha byte.
struct DanmakuContrast:Equatable,Sendable {
    static let original = 0
    static let automatic = 1
    static let sampleWidth = 32
    static let sampleHeight = 18
    static let interval = 650
    static let defaultWidth = 1.0
    static func opaque(_ rgb:Int) -> Int { 0xFF000000 | (rgb & 0xFFFFFF) }
    static func normalize(_ raw:Int) -> Int? {
        guard (Int(Int32.min)...Int(UInt32.max)).contains(raw) else { return nil }
        return raw == original || raw == automatic ? raw : opaque(raw)
    }
    static func width(_ value:Double) -> Double {
        value.isFinite ? min(5,max(0,value)) : defaultWidth
    }
    static func preference(_ key:String,exists:(String) -> Bool) -> String {
        if exists(key) { return key }
        let suffix:String
        switch key {
        case "dmTextColor":suffix = "text_color"
        case "dmFontWeight":suffix = "font_weight"
        case "dmStrokeWidth":suffix = "stroke_width"
        case "dmLineHeight":suffix = "line_height"
        case "dmDarkBgAdaptiveStroke":return "danmaku_dark_bg_adaptive_stroke"
        default:return key
        }
        for prefix in ["danmaku_landscape_","danmaku_portrait_","danmaku_"] {
            if exists(prefix + suffix) { return prefix + suffix }
        }
        return key
    }
    static func sampleRows(_ height:Int,area:Double) -> Int {
        guard height > 0,height <= Int.max/2 else { return 0 }
        let fraction = area.isFinite ? min(1,max(0.125,area)) : 1
        return min(height,max(1,Int(Double(height)*fraction)))
    }
    static func luminance(_ rgba:[UInt8],width:Int,height:Int,area:Double) -> Double {
        guard width > 0,height > 0,width <= rgba.count/4,height <= rgba.count/4/width else { return 0 }
        let count = width * sampleRows(height,area:area)
        guard count > 0 else { return 0 }
        var sum = 0.0
        for index in stride(from:0,to:count*4,by:4) {
            let red = Double(rgba[index]),green = Double(rgba[index+1]),blue = Double(rgba[index+2])
            sum += 0.2126*red + 0.7152*green + 0.0722*blue
        }
        return min(1,max(0,sum/(Double(count)*255)))
    }
    static func light(_ luminance:Double,previous:Bool) -> Bool {
        guard luminance.isFinite else { return previous }
        return previous ? luminance > 0.48 : luminance >= 0.62
    }
    static func stroke(fill:Int,explicit:Int? = nil,base:Int,adaptive:Bool) -> Int {
        if let explicit { return explicit }
        guard adaptive else { return base }
        let red = (fill >> 16) & 255,green = (fill >> 8) & 255,blue = fill & 255
        let luma = 299*red + 587*green + 114*blue
        return luma < 61200 ? ((base & 0xFF000000) | 0xFFFFFF) : base
    }
    let configured:Int
    let adaptive:Bool
    let width:Double
    var light:Bool
    init(color:Int,adaptive:Bool,width:Double,light:Bool) {
        configured = Self.normalize(color) ?? Self.original
        self.adaptive = adaptive
        self.width = Self.width(width)
        self.light = light
    }
    var preservesGradient:Bool { configured == Self.original }
    var textOverride:Int {
        if configured != Self.automatic { return configured }
        return light ? 0xFF141414 : 0xFFFFFFFF
    }
    var baseStroke:Int { configured == Self.automatic && light ? 0xE6FFFFFF : 0xFF000000 }
    func ink(_ original:Int,explicit:Int? = nil) -> (fill:Int,stroke:Int) {
        let fill = configured == Self.original ? Self.opaque(original) : textOverride
        return (fill,Self.stroke(fill:fill,explicit:explicit,base:baseStroke,adaptive:adaptive))
    }
}

enum DanmakuColorPolicy {
    static let gradientOption = -1
    static let gradientCode = 60001
    static let stops = [0xFFD86F,0xFF80B5,0x8A9FFF]
    struct Option:Identifiable,Sendable {
        let id:Int
        let label:String
        init(_ id:Int,_ label:String) { self.id = id; self.label = label }
    }
    static let colors:[Option] = [
        .init(0xFFFFFF,"白色"),.init(0xFE0302,"红色"),.init(0xFF7204,"橙色"),
        .init(0xFFAA02,"金色"),.init(0xFFD302,"黄色"),.init(0xFFFF00,"亮黄"),
        .init(0xA0EE00,"黄绿"),.init(0x00CD00,"绿色"),.init(0x019899,"青色"),
        .init(0x4266BE,"蓝色"),.init(0x89D5FF,"天蓝"),.init(0xCC0273,"紫色"),
        .init(0x222222,"黑色"),.init(0x9B9B9B,"灰色")
    ]
    static func parse(_ hex:String) -> Int? { CaptionPalette.parse(hex.trimmed) }
    static func vip(_ nav:Wire,owner:Int) -> Bool {
        owner > 0 && nav["isLogin"].yes && nav["mid"].actionCount.intValue == owner &&
            nav["vip"]["status"].actionCount.intValue == 1
    }
    struct Post:Sendable,Equatable {
        let rgb:Int
        let gradient:Bool
        init?(_ selected:Int,vip:Bool) {
            gradient = selected == DanmakuColorPolicy.gradientOption
            guard gradient ? vip : (0...0xFFFFFF).contains(selected) else { return nil }
            rgb = gradient ? 0xFFFFFF : selected
        }
        var fields:[String:String] {
            var fields = ["color":String(rgb)]
            if gradient { fields["colorful"] = String(DanmakuColorPolicy.gradientCode) }
            return fields
        }
    }
}

struct PortraitDanmakuFrame:Sendable,Equatable {
    // Only the dedicated portrait pager supplies a frame. Coordinates are
    // already converted from the transformed AVKit child into the outer host.
    let video:CGRect
    let landscape:Bool
    let safeTop:Double
    enum Mode:Int { case video,above,full }
    struct Area:Equatable {
        let rect:CGRect
        let fill:Bool
    }
    func area(mode:Int,size:CGSize,top:Double,bottom:Double,line:Double) -> Area? {
        guard size.width.isFinite,size.height.isFinite,size.height > size.width,size.width > 0,
              line.isFinite,line > 0,safeTop.isFinite,top.isFinite,bottom.isFinite else { return nil }
        let start = max(0,top,safeTop)
        let end = min(size.height,bottom)
        guard end > start else { return nil }
        let canvas = CGRect(x:0,y:start,width:size.width,height:end-start)
        let choice = Mode(rawValue:mode) ?? .above
        if choice == .full { return Area(rect:canvas,fill:false) }
        guard !video.isInfinite,!video.isNull,video.width > 0,video.height > 0,
              video.minX.isFinite,video.maxX.isFinite,video.minY.isFinite,video.maxY.isFinite else { return nil }
        if choice == .above,landscape {
            let available = min(end,floor(video.minY))-start
            if available >= line {
                return Area(rect:CGRect(x:0,y:start,width:size.width,height:available),fill:true)
            }
        }
        let picture = video.intersection(canvas)
        guard !picture.isEmpty else { return nil }
        return Area(rect:picture,fill:false)
    }
}
