// GPL-3.0 · DanmakuTypeFilterPolicy, DanmakuComposerPolicy, DanmakuRepository,
// DanmakuProto, TextDrawItem, DanmakuViewportPolicy and PortraitVideoPager.
import Foundation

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
