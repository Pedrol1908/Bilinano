// GPL-3.0 · ActionRepository, UserActionRepository, FavoriteFolderIdPolicy and VideoPlaybackPolicies.
import Foundation

struct ActionTarget:Identifiable,Equatable,Sendable {
    let owner:Int
    let video:Media
    let limit:Int
    let session:UUID?
    // Reactions belong to a video across its parts, but not across login sessions.
    var id:String { "\(session?.uuidString ?? "-")/\(owner)/\(video.aid)/\(video.bv)" }
    init?(_ video:Media,owner:Int?,limit:Int = 2,session:UUID? = nil) {
        guard let owner,owner > 0,video.kind == .video,video.episode == 0,video.aid > 0 else { return nil }
        self.owner = owner
        self.session = session
        self.video = video
        self.limit = limit == 1 ? 1 : 2
    }
    func matches(_ item:Media?,owner:Int?,session:UUID? = nil) -> Bool {
        session == self.session && owner == self.owner && item?.aid == video.aid && item?.bv == video.bv && item?.episode == 0
    }
    var relationFields:[String:String] { ["aid":String(video.aid),"bvid":video.bv] }
    var folderFields:[String:String] {
        ["up_mid":String(owner),"type":"2","rid":String(video.aid),"web_location":"333.1387"]
    }
}

enum VideoActionField: Sendable {
    case like, coin, favorite, share, reply
}

extension VideoActionStats {
    func text(for field:VideoActionField,fallback:String) -> String {
        let count:VideoActionCount
        switch field {
        case .like: count = like
        case .coin: count = coin
        case .favorite: count = favorite
        case .share: count = share
        case .reply: count = reply
        }
        guard let value = count.intValue else { return fallback }
        switch field {
        case .like, .coin, .favorite:
            return Format.stat(value)
        case .share:
            return value > 0 ? Format.stat(value) : fallback
        case .reply:
            return fallback + " " + Format.stat(value)
        }
    }
    mutating func add(_ delta:Int,to field:VideoActionField) {
        guard delta != 0 else { return }
        switch field {
        case .like: like = like.adding(delta)
        case .coin: coin = coin.adding(delta)
        case .favorite: favorite = favorite.adding(delta)
        case .share: share = share.adding(delta)
        case .reply: reply = reply.adding(delta)
        }
    }
}

struct VideoResponseState {
    let target:ActionTarget
    var liked:Bool?
    var disliked:Bool?
    var follows:Bool?
    var favorite:Bool?
    var subscribedSeason:Bool?
    var coins:Int?
    var stats:VideoActionStats?
    init(_ target:ActionTarget,_ data:Wire,stats:VideoActionStats? = nil) {
        self.target = target
        self.stats = stats ?? target.video.actionStats
        func flag(_ name:String) -> Bool? {
            let field = data[name]
            return ["0","1","true","false"].contains(field.text) ? field.yes : nil
        }
        liked = flag("like")
        disliked = flag("dislike")
        follows = flag("attention")
        subscribedSeason = CollectionSubscription.flag(data)
        favorite = flag("favorite")
        if let amount = data["coin"].actionCount.intValue,(0...2).contains(amount) { coins = amount }
    }
    mutating func applyLike(_ value:Bool) {
        if let previous = liked,previous != value { stats?.add(value ? 1 : -1,to:.like) }
        liked = value
        if value { disliked = false }
    }
    mutating func applyFavorite(_ value:Bool) {
        if let previous = favorite,previous != value { stats?.add(value ? 1 : -1,to:.favorite) }
        favorite = value
    }
    mutating func applyCoin(added:Int,personalTotal:Int,alsoLike:Bool) {
        // The callback reports the new personal total. Ignore repeated or stale completions.
        guard (1...target.limit).contains(added), personalTotal >= added, personalTotal <= target.limit,
              personalTotal > (coins ?? 0) else { return }
        let confirmed = min(added, personalTotal - (coins ?? 0))
        stats?.add(confirmed,to:.coin)
        coins = personalTotal
        if alsoLike { applyLike(true) }
    }
}

struct VideoFolders {
    struct Entry:Identifiable {
        let id:Int
        let name:String
        let count:Int
        let hidden:Bool
    }
    let target:ActionTarget
    let entries:[Entry]
    let original:Set<Int>
    var selected:Set<Int>
    var additions:Set<Int> { selected.subtracting(original) }
    var removals:Set<Int> { original.subtracting(selected) }
    var changed:Bool { original != selected }
    init(_ target:ActionTarget,_ raw:Wire) throws {
        self.target = target
        guard raw["list"].isList || raw["count"].text == "0" else { throw Failure("无法读取收藏夹，请重试") }
        var entries:[Entry] = []
        var original = Set<Int>()
        var seen = Set<Int>()
        for row in raw["list"].list {
            let primary = row["id"].actionCount.intValue
            let fallback = row["fid"].actionCount.intValue
            let owner = row["mid"].actionCount.intValue
            let id = (primary ?? 0) > 0 ? primary : fallback
            guard let id,id > 0,!row["id"].exists || primary != nil else { throw Failure("收藏夹编号不完整，请重新加载") }
            guard seen.insert(id).inserted,!row["mid"].exists || owner == 0 || owner == target.owner,
                  ["0","1"].contains(row["fav_state"].text) else { throw Failure("收藏状态不完整，请重新加载") }
            entries.append(Entry(id:id,name:row["title"].text.trimmed.or("收藏夹"),count:max(0,row["media_count"].int),
                                 hidden:row["attr"].int & 1 == 1))
            if row["fav_state"].yes { original.insert(id) }
        }
        self.entries = entries
        self.original = original
        selected = original
    }
    func changes(comparedWith current:Self) throws -> [String:String] {
        guard target.id == current.target.id,original == current.original,
              selected.union(original).isSubset(of:Set(current.entries.map(\.id))),
              additions.isDisjoint(with:removals),changed else { throw Failure("收藏状态已变化，请重新加载后再操作") }
        return ["type":"2","rid":String(target.video.aid),
                "add_media_ids":additions.sorted().map(String.init).joined(separator:","),
                "del_media_ids":removals.sorted().map(String.init).joined(separator:",")]
    }
}

extension Service {
    func playerRelation(_ target:ActionTarget) async throws -> VideoResponseState {
        let raw = try await owned(.getVideoRelation,target.relationFields,user:target.owner)
        var result = VideoResponseState(target,raw)
        if result.liked == nil, !Task.isCancelled,
           let value = try? await owned(.hasLiked,["aid":String(target.video.aid)],user:target.owner),
           ["0","1"].contains(value.text) {
            result.liked = value.int == 1
        }
        try Task.checkCancellation()
        return result
    }
    func videoFolders(_ target:ActionTarget) async throws -> VideoFolders {
        let raw = try await owned(.getFavFolders,target.folderFields,user:target.owner)
        return try VideoFolders(target,raw)
    }
}
