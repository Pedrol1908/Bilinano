// GPL-3.0 · PlayerEpisodeMenuPolicy, VideoInfoDisplayPolicy and OnlineCountPolling.
import Foundation

struct EpisodeGuide:Sendable {
    struct Row:Identifiable,Sendable {
        let id, number, title, cover:String
        let item:Media
        var access = ""
        var views:Int?
        var bullets:Int?
        var part = false
        var episodeIndex = 0
        fileprivate var publication:Int { item.date > 0 ? item.date : Int.max }
        func matches(_ query:String) -> Bool {
            query.isEmpty || number.localizedCaseInsensitiveContains(query)
                || title.localizedCaseInsensitiveContains(query) || item.bv.localizedCaseInsensitiveContains(query)
        }
    }
    struct Group:Identifiable,Sendable {
        let id:Int
        let name:String
        var rows:[Row]
    }
    struct Contributor:Identifiable,Sendable {
        let author:Media
        let role:String
        var id:Int { author.mid }
    }
    var groups:[Group] = []
    private(set) var collectionID = 0
    private(set) var published:[Row] = []
    var title = ""
    var intro = ""
    var team:[Contributor] = []
    var badges:[String] = []
    var coinLimit = 2
    var descriptionText = AttributedString()
    var hasParts:Bool { groups.first?.id == -1 }
    var hasCollection:Bool { groups.contains { $0.id >= 0 } }
    var available:Bool { !groups.isEmpty }

    init() {}
    init(_ raw:Wire, media:Media, parts:[Part]) {
        descriptionText = VideoInfoPolicy.richDescription(raw["desc_v2"].list,fallback:media.details)
        coinLimit = raw["copyright"].int == 2 ? 1 : 2
        if raw["is_upower_exclusive"].yes {
            badges.append(raw["is_upower_preview"].yes ? "充电专属 · 可试看" : "充电专属")
        }
        let staff = raw["staff"].list
        if raw["rights"]["is_cooperation"].yes || !staff.isEmpty { badges.append("联合投稿") }
        if !staff.isEmpty {
            let owner = staff.first { $0["mid"].int == media.mid }
            if let author = Media.author(media.mid,media.name,media.avatar) {
                team.append(Contributor(author:author,role:(owner?["title"].text.trimmed ?? "").or("UP 主")))
            }
            var included:Set<Int> = [media.mid]
            for row in staff {
                let mid = row["mid"].int
                guard mid > 0,included.insert(mid).inserted,
                      let author = Media.author(mid,row["name"].text,row["face"].text) else { continue }
                team.append(Contributor(author:author,role:row["title"].text.trimmed.or("创作成员")))
            }
        }
        if parts.count > 1 {
            let rows = parts.enumerated().map { index, p -> Row in
                var item = media
                item.cid = p.id
                item.duration = p.duration
                item.progress = 0
                item.viewedAt = 0
                let label = "P\(p.number > 0 ? p.number : index + 1)"
                let title = p.title.hasPrefix(label + " ") ? String(p.title.dropFirst(label.count)).trimmed : p.title
                return Row(id:"p-\(p.id)",number:label,title:title.or("第\(index+1)P"),cover:p.cover,item:item,part:true)
            }
            groups.append(Group(id:-1,name:"分 P",rows:rows))
        }
        let season = raw["ugc_season"]
        collectionID = max(0,season["id"].int)
        if collectionID == 0 {
            collectionID = season["sections"].list.lazy.map { $0["season_id"].int }.first { $0 > 0 } ?? 0
        }
        title = season["title"].text.trimmed.or("合集")
        intro = season["intro"].text.trimmed.or(season["desc"].text.trimmed)
        for (section,group) in season["sections"].list.enumerated() {
            var rows:[Row] = []
            for (index,episode) in group["episodes"].list.enumerated() {
                guard var video = Media(episode) else { continue }
                let arc = episode["arc"]
                video.aid = episode["aid"].int > 0 ? episode["aid"].int : arc["aid"].int
                video.title = episode["title"].text.trimmed.or(arc["title"].text.trimmed).or("第\(index+1)集")
                video.cover = arc["pic"].text.or(season["cover"].text)
                video.date = arc["pubdate"].int > 0 ? arc["pubdate"].int : max(0,arc["ctime"].int)
                let views = Self.count(arc["stat"]["view"])
                let dm = Self.count(arc["stat"]["danmaku"])
                video.views = views ?? 0
                video.danmaku = dm ?? 0
                let access = Self.access(episode,arc)
                let pages = episode["pages"].list
                var seen = Set<Int>()
                for (offset,page) in (pages.isEmpty ? [Wire()] : pages).enumerated() {
                    var target = video
                    if page["cid"].int > 0 { target.cid = page["cid"].int }
                    guard seen.insert(target.cid).inserted else { continue }
                    let n = page["page"].int > 0 ? page["page"].int : offset+1
                    let label = pages.count > 1 ? "\(index+1) · P\(n)" : "\(index+1)"
                    let suffix = pages.count > 1 ? " · " + page["part"].text.trimmed.or("第\(n)P") : ""
                    target.duration = max(0,pages.isEmpty ? arc["duration"].int : page["duration"].int)
                    rows.append(Row(id:"s-\(section)-\(index)-\(offset)",number:label,title:video.title+suffix,
                        cover:page["first_frame"].text.or(video.cover),item:target,access:access,views:views,bullets:dm,episodeIndex:index))
                }
            }
            if !rows.isEmpty {
                groups.append(Group(id:section,name:group["title"].text.trimmed.or("分区 \(section+1)"),rows:rows))
            }
        }
        // PiliPlaybackOrder puts unknown dates last, retaining the server
        // order for ties. Nested pages share one outer episode.
        var videos = Set<String>()
        published = groups.filter { $0.id >= 0 }.flatMap(\.rows)
            .filter { videos.insert($0.item.id).inserted }
            .sorted { $0.publication < $1.publication }
    }

    var canSwipe:Bool { hasParts || published.count > 1 }

    // For a center swipe, traverse valid parts first. Never wrap, borrow
    // another list or silently open the first unrelated recommendation.
    func swipeTarget(current:Media,forward:Bool,reverseSeason:Bool) -> Row? {
        guard current.kind == .video,current.episode == 0,!current.bv.isEmpty,
              current.interactive != true else { return nil }
        let step = forward ? 1 : -1
        if let pages = groups.first(where:{ $0.id == -1 })?.rows,pages.count > 1 {
            guard let index = pages.firstIndex(where:{ $0.item.key == current.key }) else { return nil }
            if pages.indices.contains(index + step) { return pages[index + step] }
        }
        guard let index = published.firstIndex(where:{ $0.item.id == current.id }) else { return nil }
        let neighbor = index + (reverseSeason ? -step : step)
        return published.indices.contains(neighbor) ? published[neighbor] : nil
    }

    static func playlist(_ media:[Media]) -> Self {
        var guide = Self()
        guard media.count > 1 else { return guide }
        guide.title = "播放列表"
        let rows = media.enumerated().map { index,item in
            Row(id:"q-\(index)",number:String(index+1),title:item.title,cover:item.cover,item:item)
        }
        guide.groups = [Group(id:0,name:guide.title,rows:rows)]
        return guide
    }
    func current(_ media:Media,collection:Bool) -> Row? {
        var fallback:Row?
        for group in groups where (group.id >= 0) == collection {
            for row in group.rows where row.item.id == media.id {
                if row.item.cid == media.cid { return row }
                if fallback == nil && collection { fallback = row }
            }
        }
        return fallback
    }
    func visible(collection:Bool,query:String,reversed:Bool) -> [Group] {
        let term = query.trimmed
        return groups.compactMap { group -> Group? in
            guard (group.id >= 0) == collection else { return nil }
            var copy = group
            if !term.isEmpty && !group.name.localizedCaseInsensitiveContains(term) {
                copy.rows = copy.rows.filter { $0.matches(term) }
            }
            guard !copy.rows.isEmpty else { return nil }
            // CollectionSheet sorts the active section. Keep each video's
            // nested pages together and in page order even in descending mode.
            if collection,!published.isEmpty {
                copy.rows.sort { lhs,rhs in
                    let a = (lhs.publication,lhs.episodeIndex)
                    let b = (rhs.publication,rhs.episodeIndex)
                    return reversed ? a > b : a < b
                }
            } else if reversed { copy.rows.reverse() }
            return copy
        }
    }
    func menuGroups(reverseSeason:Bool) -> [Group] {
        visible(collection:false,query:"",reversed:false) +
            visible(collection:true,query:"",reversed:reverseSeason)
    }

    // Each collection entry represents a whole BV, including the final P.
    // An explicit queue can contain separate entries for individual CIDs.
    static func playbackIndex(of source:Media,in entries:[Media],external:Bool) -> Int? {
        if external { return PlayerRemoteSession.playlistIndex(of:source,in:entries) }
        guard !source.id.isEmpty else { return nil }
        return entries.firstIndex { $0.id == source.id }
    }

    // The player already advances multipart videos. Use just one playlist entry per video.
    func continuation(_ media:Media,reversed:Bool = false) -> [Media] {
        let items = published.isEmpty ? groups.filter { $0.id >= 0 }.flatMap(\.rows).map(\.item).distinct()
                                      : published.map(\.item)
        guard items.count > 1,items.contains(where:{ $0.id == media.id }) else { return [] }
        return reversed ? Array(items.reversed()) : items
    }
    private static func count(_ field:Wire) -> Int? {
        guard let n = Int(field.text),n >= 0 else { return nil }
        return n
    }
    private static func access(_ episode:Wire,_ arc:Wire) -> String {
        for value in [episode,arc] {
            let flags = value["rights"]
            if value["is_upower_exclusive"].yes || value["is_upower_exclusive_with_qa"].yes ||
                value["is_charging_arc"].yes || value["elec_arc_type"].int == 1 ||
                flags["ugc_pay"].int > 0 || flags["ugc_pay_preview"].int > 0 { return "充电专属" }
            if flags["pay"].int > 0 || flags["arc_pay"].int > 0 { return "付费" }
        }
        return String(episode["badge"].text.trimmed.prefix(18))
    }
}

struct WatchingNow:Equatable {
    let bv:String
    let cid:Int
    init?(_ item:Media,enabled:Bool,active:Bool,ready:Bool,offline:Bool) {
        guard enabled,active,ready,!offline,item.kind == .video,item.episode == 0,
              item.bv.hasPrefix("BV"),item.cid > 0 else { return nil }
        bv = item.bv
        cid = item.cid
    }
    static func label(_ data:Wire) -> String? {
        let value = data["total"].text.trimmed
        guard !value.isEmpty,value.count <= 20,value.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
        return value + " 人正在看"
    }
}
