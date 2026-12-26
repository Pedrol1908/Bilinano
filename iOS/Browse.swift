// GPL-3.0 · BiliPai PartitionRankingRepository, WeeklySeriesViewModel,
// LiveAreaRoomsPolicy, FollowingListScreen, BangumiRepository and SpaceModels.
import Foundation

enum PeopleKind: String { case following = "关注", fans = "粉丝", blocked = "黑名单" }
enum Listing: Hashable {
    case area(Int, String), rank(Int, String), weekly(Int), precious, popularVideos, live(Int, Int, String), liveFollowing
    case people(Int, PeopleKind), liked(Int), following(Int, Int)
    case series(Int, Int, Bool, String)
    var title: String {
        switch self {
        case .area(_,let title),.live(_,_,let title),.series(_,_,_,let title): return title
        case .rank(_,let title): return title + "排行榜"
        case .weekly(let number): return "每周必看 · 第 \(number) 期"
        case .precious: return "入站必刷"
        case .popularVideos: return "综合热门"
        case .liveFollowing: return "关注的直播"
        case .people(_,let kind): return kind.rawValue
        case .liked: return "点赞视频"
        case .following(_,let type): return type == 1 ? "我的追番" : "我的追剧"
        }
    }
    var single: Bool {
        switch self {
        case .rank, .weekly, .precious: return true
        default: return false
        }
    }
}
struct SeriesListItem: Identifiable {
    let series: Int
    let season: Bool
    let title, cover: String
    let total: Int
    var id: String { "\(season)-\(series)" }
    init?(_ raw: Wire, season: Bool) {
        self.season = season
        let meta = raw["meta"]
        series = meta[season ? "season_id" : "series_id"].int
        guard series > 0 else { return nil }
        total = meta["total"].int
        title = meta["name"].text
        cover = meta["cover"].text.or(raw["archives"].list.first?["pic"].text ?? "")
    }
}
struct MatchRow: Identifiable {
    let id, room, time: Int
    let home, away, stage, season, score, replay: String
    init?(_ data: Wire) {
        id = data["id"].int
        guard id > 0 else { return nil }
        room = data["live_room"].int
        time = Int(data.first("start_time","stime")) ?? 0
        stage = data["game_stage"].text
        season = data["season"]["title"].text
        home = data["home"]["name"].text.or(data["home_team"]["title"].text).or("待定")
        away = data["away"]["name"].text.or(data["away_team"]["title"].text).or("待定")
        score = data["home_score"].exists && data["away_score"].exists ? "\(data["home_score"].int) : \(data["away_score"].int)" : "VS"
        replay = data.first("play_back","playback")
    }
    var roomItem: Media? {
        Media(Wire(["roomid":room,"title":"\(home) vs \(away)","uname":season]), kind: .live)
    }
}
extension Service {
    func browse(_ source: Listing, page: Int, followStatus: Int = 0) async throws -> [Media] {
        let pn = String(page)
        var kind = Media.Kind.video
        let rows: [Wire]
        switch source {
        case .area(let id,_):
            if let type = Pai.seasonTypes[id] {
                let st = String(type)
                let fields = ["season_type":st,"st":st,"page":pn,"pagesize":"20","order":"3","season_version":"-1",
                              "spoken_language_type":"-1","area":"-1","is_finish":"-1","copyright":"-1",
                              "season_status":"-1","season_month":"-1","sort":"0","type":"1"]
                rows = try await request(.getBangumiIndex, fields)["list"].list
                kind = .season
            } else {
                let params = ["rid":String(id),"pn":pn,"ps":"30"]
                let data = try await request(id == 202 ? .getLegacyRegionVideos : .getRegionVideos, params)
                rows = data["archives"].list
            }
        case .rank(let id,_):
            if let type = Pai.seasonTypes[id] {
                let data = try await request(type == 1 ? .getPgcRanking : .getPgcSeasonRanking,
                                             ["day":"3","season_type":String(type)], signed: true)
                rows = data["list"].list; kind = .season
            } else { rows = try await request(.getRankingVideos, ["rid":String(id),"type":"all"])["list"].list }
        case .weekly(let id):
            rows = try await request(.getWeeklySeriesVideos, ["number":String(id)])["list"].list
        case .popularVideos:
            return try await channel(.popular,index:max(0,page-1))
        case .precious:
            rows = try await request(.getPopularPreciousVideos)["list"].list
        case .live(let parent,let child,_):
            let data = try await request(.getLiveSecondAreaList, ["parent_area_id":String(parent),"area_id":String(child),
                "page":pn,"sort_type":"online","platform":"web"])
            rows = data["list"].list; kind = .live
        case .liveFollowing:
            let data = try await request(.getFollowedLive, ["page":pn,"page_size":"30","ignoreRecord":"1","hit_ab":"true"])
            rows = data["list"].list.filter { $0["live_status"].int == 1 }; kind = .live
        case .people(let mid,let category):
            var params = ["vmid":String(mid),"pn":pn,"ps":category == .fans ? "20" : "50"]
            let api: Endpoint
            switch category {
            case .blocked: api = .getRelationBlacks; params["vmid"] = nil
            case .following: api = .getFollowings; params["order_type"] = ""
            case .fans: api = .getFollowers; params["order_type"] = "attention"; params["order"] = "desc"
            }
            rows = try await request(api, params)["list"].list; kind = .user
        case .liked(let mid):
            let data = try await request(.getLikedVideos, ["vmid":String(mid),"pn":pn,"ps":"20"])
            rows = data["list"].list + data["item"].list
        case .following(let mid, let type):
            var params = ["vmid":String(mid),"type":String(type),"pn":pn,"ps":"30"]
            if followStatus > 0 { params["follow_status"] = String(followStatus) }
            rows = try await request(.getMyFollowBangumi, params)["list"].list
            kind = .season
        case .series(let mid,let id,let season,_):
            let params = season ? ["mid":String(mid),"season_id":String(id),"page_num":pn,"page_size":"30","sort_reverse":"false"] :
                ["mid":String(mid),"series_id":String(id),"pn":pn,"ps":"30","sort":"desc"]
            rows = try await request(season ? .getSeasonArchives : .getSeriesArchives, params)["archives"].list
        }
        return rows.compactMap { Media($0, kind: kind) }
    }
    func series(_ mid: Int, cursor: [String:String]) async throws -> Batch<SeriesListItem> {
        let page = Int(cursor["pn"] ?? "1") ?? 1
        let data = try await request(.getSeasonsSeriesList, ["mid": String(mid),"page_num":String(page),"page_size":"20"])["items_lists"]
        let seasons = data["seasons_list"].list.compactMap { SeriesListItem($0, season: true) }
        let series = data["series_list"].list.compactMap { SeriesListItem($0, season: false) }
        return Batch(items: seasons + series, next: seasons.count + series.count >= 20 ? ["pn":String(page+1)] : nil)
    }
    func matches(day: Date, game: Int, cursor: [String:String]) async throws -> Batch<MatchRow> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let start = Int(calendar.startOfDay(for: day).timeIntervalSince1970)
        let page = Int(cursor["pn"] ?? "1") ?? 1
        let data = try await request(.getLiveMatchSchedule, ["gid":String(game),"stime":String(start),
            "etime":String(start+86399),"pn":String(page),"ps":"30"])
        let rows = data["contests"].list.compactMap(MatchRow.init)
        return Batch(items: rows, next: data["page"]["total"].int > page * 30 ? ["pn":String(page+1)] : nil)
    }
}

enum BangumiBatchSelection {
    static func seasons(_ rows:[Media]) -> [Int] {
        var seen = Set<Int>()
        return rows.compactMap { row -> Int? in
            guard row.kind == .season, row.season > 0, seen.insert(row.season).inserted else { return nil }
            return row.season
        }
    }
    static func isAll(selected:Set<Int>,ids:[Int]) -> Bool {
        !ids.isEmpty && ids.allSatisfy { selected.contains($0) }
    }
    static func toggle(selected:Set<Int>,ids:[Int]) -> Set<Int> {
        isAll(selected:selected,ids:ids) ? [] : Set(ids)
    }
}
