// GPL-3.0 · PortraitDetailVideoListPolicy, PortraitVideoPager and PortraitDetailSheet.
import Foundation

enum PortraitDetailPolicy {
    struct ListContent {
        let title:String
        let items:[Media]
        let fromLater:Bool
    }
    static func playable(_ item:Media) -> Bool {
        item.kind == .video && item.episode == 0 && CacheJob.validBV(item.bv) &&
            item.cid >= 0 && item.interactive != true && item.episodeRestriction == nil &&
            item.excludedFromBatch != true
    }
    // Detail rows are BV-level recommendations. Different parts of the
    // current video only belong in the explicit part/collection sections.
    static func list(current:String,later:[Media],feed:[Media],hidden:String = "",
                     authors:String = "",keywords:String = "") -> ListContent {
        func candidates(_ items:[Media]) -> [Media] {
            let available = RelatedVideoPolicy.visible(items,current:current,hiddenVideos:hidden,
                hiddenAuthors:authors,keywords:keywords,project:{ playable($0) ? $0 : nil })
            return Array(available.prefix(12))
        }
        let preferred = candidates(later)
        if !preferred.isEmpty { return .init(title:"稍后再看",items:preferred,fromLater:true) }
        return .init(title:"推荐视频",items:candidates(feed),fromLater:false)
    }
    static func watchLater(_ data:Wire) -> [Media]? {
        guard data["list"].isList else { return nil }
        var seen = Set<String>()
        return data["list"].list.compactMap { row -> Media? in
            guard var values = row.valueMap else { return nil }
            let code = row["bvid"].text.trimmed
            guard !code.isEmpty else { return nil }
            values["bvid"] = code
            guard let video = Media(Wire(values)),playable(video),seen.insert(video.bv).inserted else { return nil }
            return video
        }
    }
    static func tags(_ rows:[Wire]) -> [String] {
        var seen = Set<String>()
        return rows.compactMap { row -> String? in
            let name = row["tag_name"].text.trimmed
            guard !name.isEmpty,seen.insert(name).inserted else { return nil }
            return name
        }
    }
    static func selected(_ row:Media,current:Media) -> Bool {
        guard row.bv == current.bv else { return false }
        return row.cid <= 0 || current.cid <= 0 || row.cid == current.cid
    }
    static func authors(_ raw:String,mid:Int,blocked:Bool) -> String {
        guard mid > 0 else { return raw }
        var values = HomeNotInterested.mids(raw)
        if blocked { values.insert(mid) } else { values.remove(mid) }
        return values.sorted().map(String.init).joined(separator:",")
    }
}
