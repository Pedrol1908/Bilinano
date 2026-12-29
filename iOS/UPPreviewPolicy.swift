// GPL-3.0 · UpPreviewSheetPolicy.kt, UpPreviewSheet.kt and PortraitVideoPager.kt.
import Foundation

enum UPPreviewPolicy {
    static let fraction = 0.64
    static func dismiss(offset:Double,velocity:Double) -> Bool {
        guard offset.isFinite,offset > 0 else { return false }
        return offset >= 96 || (velocity.isFinite && velocity >= 1200)
    }
    static func fit(height:Double,picture:Double) -> Double {
        guard height.isFinite,height > 0,picture.isFinite,picture > 1 else { return 0.58 }
        return min(1,max(0.32,max(1,height * (1 - fraction)) * 0.92 / picture))
    }
    static func count(_ text:String) -> Int? {
        guard let value = Int(text),value >= 0 else { return nil }
        return value
    }
    static func relative(_ timestamp:Int,now:Int) -> String {
        guard timestamp > 0 else { return "" }
        let days = (max(timestamp,now) - timestamp) / 86400
        switch days {
        case 0:return "今天"
        case 1:return "昨天"
        case 2..<30:return "\(days) 天前"
        case 30..<365:return "\(days / 30) 个月前"
        default:return "\(days / 365) 年前"
        }
    }
    static func videos(_ source:[Media],author:Media,excluding:String? = nil,limit:Int = 12) -> [Media] {
        guard author.kind == .user,author.mid > 0,limit > 0 else { return [] }
        var seen = Set<String>()
        var result:[Media] = []
        for var item in source where item.kind == .video && item.episode == 0 &&
            item.interactive != true && item.episodeRestriction == nil {
            guard item.mid == author.mid || (excluding == nil && item.mid == 0),
                  let video = CardVideoID(item.bv.trimmed),video.bvid != excluding,
                  seen.insert(video.bvid).inserted else { continue }
            item.bv = video.bvid
            item.cid = max(0,item.cid)
            item.mid = author.mid
            if item.name.trimmed.isEmpty { item.name = author.name }
            if item.avatar.trimmed.isEmpty { item.avatar = author.avatar }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }

    // LandscapeUpVideosDrawerContent. Pagination is scoped to the account,
    // visible player and creator. It never advances the portrait feed.
    struct Uploads {
        static let pageSize = 20
        private(set) var rows:[Media] = []
        private(set) var next:Int? = 1
        private(set) var total:Int?
        private var seen = Set<String>()

        func fields(for author:Media,page:Int) -> [String:String]? {
            guard author.kind == .user,author.mid > 0,page == next,page > 0 else { return nil }
            return ["mid":String(author.mid),"pn":String(page),"ps":String(Self.pageSize),"order":"pubdate"]
        }
        func prefetch(after index:Int) -> Bool {
            next != nil && rows.indices.contains(index) && rows.count-index <= 4
        }
        mutating func receive(_ data:Wire,author:Media,page:Int) -> Bool {
            guard fields(for:author,page:page) != nil,data["list"]["vlist"].exists else { return false }
            if let returned = Int(data["page"]["pn"].text),returned != page { return false }
            let raw = data["list"]["vlist"].list
            let parsed = UPPreviewPolicy.videos(raw.compactMap { Media($0) },author:author,limit:Self.pageSize)
            guard raw.isEmpty || !parsed.isEmpty else { return false }
            let previous = rows.count
            for item in parsed where seen.insert(item.bv).inserted { rows.append(item) }
            total = UPPreviewPolicy.count(data["page"]["count"].text) ?? total
            let more = total.map { rows.count < $0 } ?? (raw.count >= Self.pageSize)
            next = more && rows.count > previous && page < Int.max ? page+1 : nil
            return true
        }
        func canSelect(_ item:Media,source:Media,author:Media) -> Bool {
            author.mid > 0 && item.mid == author.mid && source.mid == author.mid && source.bv != item.bv &&
                rows.contains(item) && PortraitDetailPolicy.playable(item)
        }
    }
}
