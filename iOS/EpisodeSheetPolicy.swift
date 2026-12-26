// GPL-3.0 · EpisodeSheetLayoutPolicy and PlayerEpisodeMenuPolicy.
import Foundation

enum EpisodeSheetPolicy {
    // The caller passes the current safe content rect, never UIScreen.main.
    static func height(_ available:CGFloat,landscape:Bool) -> CGFloat {
        guard available.isFinite,available > 0 else { return 0 }
        return min((available.rounded(.down) * (landscape ? 0.85 : 0.6)).rounded(),
                   landscape ? 480 : 560)
    }
    struct Frame:Equatable {
        let width,height:CGFloat
        let side:Bool
    }
    static func frame(_ size:CGSize,fullscreen:Bool,detailWidth:CGFloat,playerHeight:CGFloat) -> Frame {
        let width = size.width,height = size.height
        guard width.isFinite,height.isFinite,width > 0,height > 0 else {
            return Frame(width:0,height:0,side:false)
        }
        let wide = width > height
        if !fullscreen,wide,detailWidth.isFinite,detailWidth > 0,detailWidth < width {
            return Frame(width:detailWidth,height:height,side:true)
        }
        if fullscreen,wide {
            return Frame(width:min((width / 2).rounded(.down),500),height:height,side:true)
        }
        let covered = !fullscreen && playerHeight.isFinite ? max(0,playerHeight) : 0
        let room = max(0,height - covered)
        return Frame(width:width,height:min(room,Self.height(height,landscape:wide)),side:false)
    }
    static func section(_ groups:[EpisodeGuide.Group],chosen:Int?,current:EpisodeGuide.Row?) -> Int? {
        if let chosen,groups.contains(where:{ $0.id == chosen }) { return chosen }
        if let current,let active = groups.first(where:{ $0.rows.contains { $0.id == current.id } }) {
            return active.id
        }
        return groups.first?.id
    }
    static func share(mid:Int,season:Int) -> URL? {
        guard mid > 0,season > 0 else { return nil }
        return URL(string:"https://space.bilibili.com/\(mid)/channel/collectiondetail?sid=\(season)")
    }
    // CollectionEpisodeAccessPolicy: different pages of the same video
    // share an access label, unrelated videos in the same season do not.
    static func matches(bv:String,aid:Int,detailBV:String,detailAid:Int) -> Bool {
        if !bv.trimmed.isEmpty,!detailBV.trimmed.isEmpty {
            return bv == detailBV && (aid <= 0 || detailAid <= 0 || aid == detailAid)
        }
        return aid > 0 && aid == detailAid
    }
    static func label(_ episode:Wire,_ arc:Wire) -> String {
        var paid = false
        for value in [episode,arc] {
            let flags = value["rights"]
            if value["is_upower_exclusive"].yes || value["is_upower_exclusive_with_qa"].yes ||
                value["is_charging_arc"].yes || value["elec_arc_type"].int == 1 ||
                flags["ugc_pay"].int > 0 || flags["ugc_pay_preview"].int > 0 { return "充电专属" }
            if flags["pay"].int > 0 || flags["arc_pay"].int > 0 { paid = true }
        }
        if paid { return "付费" }
        let badge = episode["badge"].text.trimmed
        switch badge {
        case "课程":return "课堂"
        case "充电":return "充电专属"
        default:return String(badge.prefix(18))
        }
    }
}
