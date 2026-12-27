// GPL-3.0 · EpisodeSheetLayoutPolicy and PlayerEpisodeMenuPolicy.
import Foundation

enum EpisodeSheetPolicy {
    // PagesSelector uses the original server numbering, including gaps.
    // Offline titles may have no number. Never derive a P number from a
    // reversed list or use a card's offset to select a new CID.
    struct Preview:Identifiable,Equatable {
        let id:Int
        let number:Int
        let title:String
        init(_ part:Part,index:Int) {
            id = part.id
            number = part.number > 0 ? part.number : index + 1
            let prefix = "P\(number) "
            let raw = part.title.trimmed
            let text = raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)).trimmed : raw
            title = text.or("第\(number)P")
        }

        static let width:CGFloat = 150
        static let spacing:CGFloat = 10

        // scrollTo aligns equal fractions of the cell and viewport.
        // Leave half a card before the active part when there is room.
        static func anchor(viewport:CGFloat) -> CGFloat {
            guard viewport.isFinite,viewport > width else { return 0 }
            return min(1,width / 2 / (viewport - width))
        }
    }

    struct PreviewPosition:Equatable {
        let source:String
        let ids:[Int]
        let current:Int
        let viewport:CGFloat
        var target:Int? {
            guard viewport.isFinite,viewport > 0,current > 0,ids.contains(current) else { return nil }
            return current
        }
        func animates(from old:Self?,reduced:Bool) -> Bool {
            guard !reduced,let old,old.source == source,old.ids == ids,
                  old.viewport == viewport,old.target != nil,target != nil else { return false }
            return old.current != current
        }
    }

    // A sort within a section keeps the selected card visible. Opening
    // a panel, searching or crossing sections should not slide the list.
    struct ListPosition:Equatable {
        let collection:Bool
        let section:Int?
        let order:EpisodeGuide.Order
        let flipped:Bool
        let search:Bool
        let target:String?

        func sortDirection(from previous:Self?,reduced:Bool) -> CGFloat? {
            guard !reduced,!search,target != nil,let previous,!previous.search,
                  collection == previous.collection,section == previous.section,
                  flipped != previous.flipped || order != previous.order else { return nil }
            return (order == .descending) != flipped ? -1 : 1
        }
    }

    // CollectionSheet uses pubdate alone for the absolute date. ctime
    // can sort the list but must never masquerade as a publication date.
    static func published(_ seconds:Int,zone:TimeZone = .current) -> String? {
        guard (1...253_402_300_799).contains(seconds) else { return nil }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year,.month,.day,.hour,.minute],
                                            from:Date(timeIntervalSince1970:Double(seconds)))
        guard let year = parts.year,let month = parts.month,let day = parts.day,
              let hour = parts.hour,let minute = parts.minute else { return nil }
        return String(format:"%04d-%02d-%02d %02d:%02d",year,month,day,hour,minute)
    }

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
