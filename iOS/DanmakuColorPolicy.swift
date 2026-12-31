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
    // DanmakuProto.DmColorfulStyle and TextDrawItem. All stops use ARGB,
    // including alpha from CSS rgba() and the server's eight-digit strings.
    static let stops = [0xFFF2509E,0xFF308BCD]
    struct GradientStyle:Sendable,Equatable {
        let fill:[Int]
        let stroke:Int?
        static let maxTypes = 64
        static let maxBytes = 65_536
        private static let rgb = try? NSRegularExpression(
            pattern:#"^rgba?\(\s*([0-9]{1,3})\s*,\s*([0-9]{1,3})\s*,\s*([0-9]{1,3})(?:\s*,\s*([0-9.]+))?\s*\)$"#,
            options:.caseInsensitive)
        static func component(_ raw:String) -> Int? {
            let value = raw.trimmed
            if value.hasPrefix("#") {
                let digits = value.dropFirst()
                guard [6,8].contains(digits.utf8.count),digits.allSatisfy({ $0.isHexDigit }),
                      let code = Int(digits,radix:16) else { return nil }
                if digits.count == 6 { return code | 0xFF000000 }
                if code & 255 == 255,code >> 24 != 255 { return 0xFF000000 | (code >> 8) }
                return code
            }
            let string = value as NSString
            guard let match = rgb?.firstMatch(in:value,range:NSRange(location:0,length:string.length)) else { return nil }
            var color = 0
            for group in 1...3 {
                guard let byte = Int(string.substring(with:match.range(at:group))) else { return nil }
                color = (color << 8) | min(255,byte)
            }
            let opacity = match.range(at:4)
            if opacity.location == NSNotFound { return 0xFF000000 | color }
            guard let alpha = Float(string.substring(with:opacity)),alpha.isFinite,alpha >= 0 else { return nil }
            let byte = alpha <= 1 ? Int(alpha*255+0.5) : Int(min(255,alpha))
            return (byte << 24) | color
        }
        private static func collect(_ node:Wire,depth:Int,into output:inout [Int]) {
            guard depth < 32,output.count < 128,node.exists else { return }
            if node.isList {
                for entry in node.list {
                    collect(entry,depth:depth+1,into:&output)
                    if output.count >= 128 { break }
                }
            } else if node.valueMap != nil {
                for key in ["colors","color_list","stops"] where node[key].isList {
                    collect(node[key],depth:depth+1,into:&output)
                    return
                }
                for key in ["start","from","start_color","middle","mid","end","to","end_color","color"] where node[key].exists {
                    collect(node[key],depth:depth+1,into:&output)
                }
            } else if let color = component(node.text) { output.append(color) }
        }
        private static func first(_ node:Wire,depth:Int = 0) -> Int? {
            guard depth < 32,node.exists else { return nil }
            if node.valueMap != nil {
                for key in ["color","start","value"] where node[key].exists {
                    if let value = first(node[key],depth:depth+1) { return value }
                    break
                }
            }
            var colors = [Int]()
            collect(node,depth:depth,into:&colors)
            return colors.first
        }
        // Styles are inline JSON only. URLs in a "src" field never cause a
        // media request, and an unknown style does not discard the segment.
        init?(_ raw:String) {
            guard raw.utf8.count <= Self.maxBytes,raw.trimmed.first == "{",
                  let json = try? Wire(data:Data(raw.utf8)) else { return nil }
            var colors = [Int]()
            Self.collect(json["fill_color"].exists ? json["fill_color"] : json["fillColor"],depth:0,into:&colors)
            guard colors.count >= 2 else { return nil }
            fill = colors
            stroke = Self.first(json["stroke_color"].exists ? json["stroke_color"] : json["strokeColor"])
        }
    }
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
