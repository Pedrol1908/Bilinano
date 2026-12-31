// GPL-3.0 · VideoHistoryReportFields, HistoryPaginationPolicy and PersonalRecapPolicy.
import Foundation

enum VideoReport {
    static func parameters(_ item: Media, position: Double, duration: Double, start: Int,
                           now: Int = Int(Date.now.timeIntervalSince1970),background:Bool = false) -> [String:String]? {
        guard item.kind == .video, item.episode == 0, item.aid > 0, item.cid > 0,
              duration >= 1, duration < Double(Int.max), position.isFinite, position >= 0 else { return nil }
        return ["aid":String(item.aid),"cid":String(item.cid),"source":"player-old","duration":String(Int(duration)),
                "progress":position+5 >= duration ? "-1" : String(Int(position)),"type":"3","device_ts":String(now),
                "start_ts":String(start),"scene":background ? "background" : "front"]
    }
    static func page(_ data: Wire) -> Batch<Media> {
        let raw = data["list"].list
        let cursor = data["cursor"]
        let next = ["max":cursor["max"].text,"view_at":cursor["view_at"].text,"business":cursor["business"].text]
        let canLoad = !raw.isEmpty && (cursor["view_at"].int > 0 || cursor["max"].int > 0)
        return Batch(items:raw.compactMap { row in
            guard var item = Media(row) else { return nil }
            let nested = row["history"]["cid"].int
            if nested > 0 { item.cid = nested }
            return item
        }, next:canLoad ? next : nil)
    }
}
struct WatchRecap {
    let count, seconds, completed: Int
    let creators: [(name:String,count:Int)]
    init(_ rows: [Media], days: Int, now: Int = Int(Date.now.timeIntervalSince1970)) {
        let filtered = rows.filter { days <= 0 || $0.viewedAt >= now-days*86400 }
        count = filtered.count
        completed = filtered.filter { $0.progress == -1 || ($0.duration > 0 && Double($0.progress) >= Double($0.duration) * Pai.complete) }.count
        seconds = filtered.reduce(0) { total, row in
            let length = min(864000, max(0,row.duration))
            return total + (row.progress == -1 ? length : min(length, max(0,row.progress)))
        }
        let groups = Dictionary(grouping:filtered.filter { !$0.name.isEmpty },by: \.name)
        creators = groups.map { (name:$0.key,count:$0.value.count) }.sorted { a,b in
            if a.count == b.count { return a.name < b.name }
            return a.count > b.count
        }
    }
}
struct BulletFilter {
    // DanmakuKeywordFilterPolicy: keywords, re:/regex: rules and uid: rules share one list.
    private let matchers:[DanmakuRules.Matcher]
    let hideTop, hideBottom, hideScroll, hideColor: Bool
    init(_ words: String, top: Bool, bottom: Bool, scroll: Bool, color: Bool) {
        matchers = DanmakuRules.parse(words).compactMap(DanmakuRules.matcher)
        hideTop = top; hideBottom = bottom; hideScroll = scroll; hideColor = color
    }
    func allows(_ row: Bullet) -> Bool {
        // Only standard self posts bypass type and color preferences.
        // Keyword/author rules, BAS and advanced visibility remain in force.
        let own = row.isSelf && !row.special && (1...6).contains(row.mode)
        if !own,(hideTop && row.mode == 5 || hideBottom && row.mode == 4 || hideScroll && (row.mode <= 3 || row.mode == 6)) { return false }
        if hideColor,!own {
            let colored = row.bas?.isColorful(base:row.color,tint:row.basOverride) ??
                ((row.color & 0xFFFFFF) != 0xFFFFFF || (!row.special && row.vipGradient))
            if colored { return false }
        }
        return !matchers.contains { $0.matches(row.rawText,userHash:row.userID) }
    }
}

// WatchLaterRepository, WatchLaterPlaybackPolicy and FavoriteDetailPolicy
enum ShelfOrder:String,CaseIterable {
    case latest = "最近添加", earliest = "最早添加", short = "时长最短", long = "时长最长"
    case date = "投稿最新", views = "播放最多", random = "随机漫游"
    func display(_ items:[Media]) -> [Media] {
        switch self {
        case .short: return items.sorted { $0.duration < $1.duration }
        case .long: return items.sorted { $0.duration > $1.duration }
        case .date: return items.sorted { $0.date > $1.date }
        case .views: return items.sorted { $0.views > $1.views }
        default: return items
        }
    }
}

// WatchLaterPlaybackPolicy and PlaylistManager. The playlist is a snapshot
// of the filtered, displayed rows. Fetching the next page must not reorder it.
enum WatchPlayback {
    static func position(_ requested:Media, resolved:Media, remember:Bool, privateMode:Bool) -> Int {
        guard remember,!privateMode,requested.progress > 0,requested.bv == resolved.bv,
              requested.cid <= 0 || requested.cid == resolved.cid else { return 0 }
        return requested.progress
    }
    static func index(current:Int?,count:Int,direction:Int,wrap:Bool) -> Int? {
        guard count > 0, direction == 1 || direction == -1 else { return nil }
        guard let current else { return direction > 0 ? 0 : count - 1 }
        guard (0..<count).contains(current) else { return nil }
        let next = current + direction
        if (0..<count).contains(next) { return next }
        return wrap ? (direction > 0 ? 0 : count - 1) : nil
    }
}

struct ShelfQuery:Equatable {
    var folder:Int?
    var keyword = ""
    var unfinished = false
    var order = ShelfOrder.latest
    func fields(page:Int) -> [String:String] {
        let pn = String(max(1,page))
        if let folder {
            let sort = order == .views ? "view" : order == .date ? "pubtime" : "mtime"
            return ["media_id":String(folder),"pn":pn,"ps":"20","keyword":keyword.trimmed,
                    "type":"0","tid":"0","order":sort,"platform":"web"]
        }
        return ["pn":pn,"ps":"30","viewed":unfinished ? "2":"0","key":keyword.trimmed,
                "asc":order == .earliest ? "true":"false","need_split":"true","web_location":"333.881"]
    }
    func read(_ data:Wire,page:Int) -> ([Media],Bool) {
        if folder != nil {
            let list = data["medias"].list
            var rows = list.compactMap { row -> Media? in
                guard row["type"].int == 2, row["id"].int > 0,var video = Media(row) else { return nil }
                video.aid = row["id"].int
                video.views = row["cnt_info"]["play"].int
                video.danmaku = row["cnt_info"]["danmaku"].int
                return video
            }
            if order == .random { rows.shuffle() }
            return (rows, !list.isEmpty && (data["has_more"].exists ? data["has_more"].yes : list.count >= 20))
        }
        let list = data["list"].list
        let size = data["ps"].int > 0 ? data["ps"].int : min(30,max(1,list.count))
        let more = !list.isEmpty && max(1,page) <= (max(1,data["count"].int)-1) / size
        return (list.compactMap { Media($0) },more)
    }
}

// Match WatchLaterScreen.refreshLoadedPages. Keep the previous snapshot
// until every page of the refresh has passed the account and query checks.
struct ShelfPages {
    var items:[Media] = []
    var next:Int?
    var page = 0
    var total = 0
    var manual = false
    var sortable = true
    var request:ShelfQuery?
    func firstPage(for query:ShelfQuery,folderCount:Int) -> Int {
        query.folder != nil && query.order == .earliest ? (max(1,folderCount)-1)/20 + 1 : 1
    }
    func matches(_ query:ShelfQuery) -> Bool {
        guard let request else { return false }
        if query.folder != nil { return request == query }
        return request.fields(page:1) == query.fields(page:1)
    }
    mutating func append(_ data:Wire,query:ShelfQuery,number:Int) {
        let later = query.folder == nil
        let back = !later && query.order == .earliest
        var (batch,more) = query.read(data,page:number)
        if back { batch.reverse(); more = number > 1 }
        let old = items.count
        var seenIDs = Set(items.map(\.id))
        var seenAids = Set(items.map(\.aid).filter { $0 > 0 })
        for item in batch where !seenIDs.contains(item.id) {
            if later && item.aid > 0 && !seenAids.insert(item.aid).inserted { continue }
            seenIDs.insert(item.id)
            items.append(item)
        }
        if !later && (batch.count != data["medias"].list.count || items.count - old != batch.count) { sortable = false }
        page = number
        total = later ? max(data["count"].int,items.count) : items.count
        manual = items.count == old
        next = more && number < Int.max ? number + (back ? -1 : 1) : nil
        request = query
    }
}

enum ShelfEdit {
    case delete, copy, move, clearInvalid, clearWatched, clearAll
    func request(user:Int,source:Int?,target:Int?,ids:[Int]) throws -> (Endpoint,[String:String]) {
        guard user > 0,source.map({$0 > 0}) ?? true else { throw Failure("请重新打开列表") }
        if self == .clearInvalid || self == .clearWatched || self == .clearAll {
            guard ids.isEmpty,target == nil else { throw Failure("清理参数不正确") }
            if let source {
                guard self == .clearInvalid else { throw Failure("收藏夹只支持清理失效视频") }
                return (.cleanInvalidFavResource,["media_id":String(source)])
            }
            if self == .clearAll { return (.clearWatchLater,[:]) }
            return (.clearWatchLater,["clean_type":self == .clearInvalid ? "1":"2"])
        }
        guard !ids.isEmpty,ids.allSatisfy({$0 > 0}),Set(ids).count == ids.count else { throw Failure("所选视频已变化") }
        let joined = ids.map { source == nil ? String($0) : "\($0):2" }.joined(separator:",")
        if self == .delete {
            if let source { return (.batchDelFavResource,["media_id":String(source),"resources":joined]) }
            return (.deleteMultipleFromWatchLater,["aid":joined])
        }
        guard let target,target > 0,target != source else { throw Failure("请选择其他收藏夹") }
        var fields = ["tar_media_id":String(target),"resources":joined,"platform":"web"]
        if source != nil || self == .copy { fields["mid"] = String(user) }
        if let source {
            fields["src_media_id"] = String(source)
            return (self == .copy ? .copyFavResources : .moveFavResources,fields)
        }
        return (self == .copy ? .copyWatchLaterToFavorite : .moveWatchLaterToFavorite,fields)
    }

    static func reorder(_ original:[Int],_ draft:[Int]) throws -> String {
        guard original.count == draft.count,Set(original) == Set(draft),Set(original).count == original.count,
              draft.allSatisfy({$0 > 0}) else { throw Failure("顺序有变化，请重新加载") }
        var working = original, parts = [String]()
        for (index,id) in draft.enumerated() where working[index] != id {
            let previous = index == 0 ? "0:0" : "\(draft[index-1]):2"
            parts.append("\(previous):\(id):2")
            working.removeAll { $0 == id }
            working.insert(id,at:index)
        }
        return parts.joined(separator:",")
    }
}
