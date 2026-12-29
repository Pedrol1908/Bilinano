// GPL-3.0 · PlayerEpisodeMenuPolicy, VideoInfoDisplayPolicy and OnlineCountPolling.
import Foundation

// CreatorTeamSection, FollowActionConfirmation and ActionRepository.
// The primary uploader uses the existing video relation. A contributor has a
// separate relation, keyed by the signed-in account and the contributor MID.
struct MemberFollow:Sendable {
    enum State:Equatable,Sendable {
        case unknown,loading,notFollowing,following,mutual,quiet,blocked,failed,writing
        fileprivate var unfollow:Bool? {
            switch self {
            case .notFollowing: return false
            case .following,.mutual: return true
            default: return nil
            }
        }
    }
    struct Key:Hashable,Sendable {
        let scope:HistoryScope
        let mid:Int
    }
    struct Target:Hashable,Sendable {
        let scope:HistoryScope
        let media:String
        let owner:Int
        let mid:Int
        var key:Key { Key(scope:scope,mid:mid) }
        init?(_ guide:EpisodeGuide,source:Media,mid:Int,scope:HistoryScope,offline:Bool) {
            guard !offline,source.kind == .video,source.episode == 0,source.cid > 0,
                  CacheJob.validBV(source.bv),scope.primary > 0,source.mid > 0,
                  mid > 0,mid != source.mid,mid != scope.primary,
                  guide.publication(for:source,online:true) != nil,
                  guide.team.first?.id == source.mid,guide.team.contains(where:{ $0.id == mid }) else { return nil }
            self.scope = scope
            self.media = source.key
            self.owner = source.mid
            self.mid = mid
        }
        func allowed(_ current:HistoryScope,account:Int?,locked:Bool,privateMode:Bool) -> Bool {
            !locked && !privateMode && scope.accepts(current,loggedIn:account)
        }
        var fields:[String:String] { ["fid":String(mid)] }
    }
    struct Action:Identifiable,Equatable,Sendable {
        let id:UUID
        let target:Target
        let unfollow:Bool
    }
    struct Token:Sendable {
        let id = UUID()
        let target:Target
        let action:Action?
        fileprivate init(_ target:Target,_ action:Action?) {
            self.target = target
            self.action = action
        }
        var form:[String:String]? {
            guard let action else { return nil }
            return ["fid":String(target.mid),"act":action.unfollow ? "2" : "1"]
        }
    }
    private struct Entry:Sendable {
        let target:Target
        let revision:UUID
        let state:State
    }
    private var entries:[Key:Entry] = [:]
    static func ownerKey(_ request:ActionTarget,scope:HistoryScope) -> Key? {
        let mid = request.video.mid
        guard request.session == scope.session,scope.primary > 0,request.owner == scope.primary,
              mid > 0,mid != request.owner,request.video.cid > 0,
              CacheJob.validBV(request.video.bv) else { return nil }
        return Key(scope:scope,mid:mid)
    }
    mutating func invalidate(_ key:Key) {
        entries[key] = nil
    }
    func state(_ target:Target) -> State {
        guard let entry = entries[target.key],entry.target == target else { return .unknown }
        return entry.state
    }
    func action(_ target:Target) -> Action? {
        guard let entry = entries[target.key],entry.target == target,
              let unfollow = entry.state.unfollow else { return nil }
        return Action(id:entry.revision,target:target,unfollow:unfollow)
    }
    // A fresh query also retires the last confirmation. A query from a
    // superseded video may complete late, but cannot publish over this token.
    mutating func beginRead(_ target:Target) -> Token? {
        guard entries[target.key]?.state != .writing,state(target) != .loading else { return nil }
        if entries.count >= 256,let old = entries.first(where:{
            $0.value.target.media != target.media && $0.value.state != .writing && $0.value.state != .loading
        }) { entries[old.key] = nil }
        let token = Token(target,nil)
        entries[target.key] = Entry(target:target,revision:token.id,state:.loading)
        return token
    }
    mutating func beginWrite(_ request:Action,confirmed:Bool) -> Token? {
        let target = request.target
        guard action(target) == request,!request.unfollow || confirmed else { return nil }
        let token = Token(target,request)
        entries[target.key] = Entry(target:target,revision:token.id,state:.writing)
        return token
    }
    @discardableResult
    mutating func finish(_ token:Token,result:State?) -> Bool {
        let target = token.target
        guard let current = entries[target.key],current.target == target,current.revision == token.id else { return false }
        let value:State
        switch result ?? .failed {
        case .notFollowing,.following,.mutual,.quiet,.blocked:
            if let action = token.action,result?.unfollow != !action.unfollow { value = .failed }
            else { value = result ?? .failed }
        default: value = .failed
        }
        // Interrupted or ambiguous writes require a fresh query. Never
        // authorize another toggle with the pre-write relationship.
        entries[target.key] = Entry(target:target,revision:UUID(),state:value)
        return true
    }
    static func checkResponse(_ root:Wire) throws {
        guard let code = VideoMutation.responseCode(root) else { throw Failure("关注操作返回无效") }
        guard code == 0 else { throw Failure("关注操作未确认",code) }
    }
    static func relation(_ root:Wire,mid:Int) throws -> State {
        try checkResponse(root)
        let row = root["data"]
        guard mid > 0,row["mid"].actionCount.intValue == mid,
              let raw = row["attribute"].actionCount.intValue else { throw Failure("无法核对创作成员的关注状态") }
        switch raw {
        case 0: return .notFollowing
        case 2: return .following
        case 6: return .mutual
        case 1: return .quiet
        case 128: return .blocked
        default: throw Failure("当前关系不支持在播放页修改")
        }
    }
}

// CollectionSubscriptionButton, ActionRepository and SettingsManager.
// Only a verified response can authorize a toggle. The on-disk hint is for
// display while opening the page and never determines a write by itself.
struct CollectionSubscription:Sendable {
    struct Target:Equatable,Sendable {
        let scope:HistoryScope
        let id:Int
        let key:String
        let bv:String
        let aid:Int
        init?(_ guide:EpisodeGuide,source:Media,scope:HistoryScope,offline:Bool) {
            guard !offline,scope.primary > 0,guide.collectionID > 0,
                  source.cid > 0,CacheJob.validBV(source.bv),guide.collectionPosition(source) != nil
            else { return nil }
            self.scope = scope
            id = guide.collectionID
            key = source.key
            bv = source.bv
            aid = source.aid
        }
        var storageKey:String { "\(scope.primary)_\(id)" }
        var relationFields:[String:String] {
            var fields = ["bvid":bv]
            if aid > 0 { fields["aid"] = String(aid) }
            return fields
        }
        func command(subscribe:Bool) -> (Endpoint,[String:String]) {
            (subscribe ? .favoriteSeason : .unfavoriteSeason,["platform":"web","season_id":String(id)])
        }
        func allowed(_ current:HistoryScope,account:Int?,locked:Bool,privateMode:Bool) -> Bool {
            !privateMode && !locked && scope.accepts(current,loggedIn:account)
        }
    }
    static func relation(_ root:Wire) throws -> Wire {
        guard let code = VideoMutation.responseCode(root) else { throw Failure("互动状态无效") }
        guard code == 0 else { throw Failure("查询互动状态失败",code) }
        guard root["data"].valueMap != nil else { throw Failure("互动状态不完整") }
        return root["data"]
    }
    static func confirm(_ relation:Wire,previous:Bool?) throws -> Bool {
        guard let value = flag(relation),previous != value else { throw Failure("无法核对最新合集订阅状态") }
        return value
    }
    static func flag(_ relation:Wire) -> Bool? {
        switch relation["season_fav"].text {
        case "1","true": return true
        case "0","false": return false
        default: return nil
        }
    }
    struct Token:Equatable,Sendable {
        let nonce = UUID()
        let target:Target
        // nil is a read, otherwise the previously confirmed value.
        let expected:Bool?
    }
    private(set) var pending:[String:Token] = [:]
    private var confirmed:[String:Bool] = [:]
    private var revisions:[String:UUID] = [:]
    func value(_ target:Target) -> Bool? { confirmed[target.storageKey] }
    func revision(_ target:Target) -> UUID? { revisions[target.storageKey] }
    mutating func receive(_ value:Bool?,for target:Target,since revision:UUID?) -> Bool {
        let key = target.storageKey
        guard let value,pending[key] == nil,revisions[key] == revision else { return false }
        confirmed[key] = value
        revisions[key] = UUID()
        return true
    }
    mutating func begin(_ target:Target,expected:Bool?) -> Token? {
        let key = target.storageKey
        guard pending[key] == nil,expected == value(target) else { return nil }
        let token = Token(target:target,expected:expected)
        pending[key] = token
        revisions[key] = token.nonce
        return token
    }
    @discardableResult
    mutating func finish(_ token:Token,result:Bool?) -> Bool {
        let key = token.target.storageKey
        guard pending[key] == token else { return false }
        pending[key] = nil
        revisions[key] = UUID()
        // An interrupted write may have reached the server. Require a fresh
        // relation read before permitting any further write.
        confirmed[key] = result
        return true
    }
}

struct EpisodeGuide:Sendable {
    struct Row:Identifiable,Sendable {
        let id, number, title, cover:String
        let item:Media
        var access = ""
        var views:Int?
        var bullets:Int?
        var part = false
        var episodeIndex = 0
        var parentID:String?
        var partTitle = ""
        var outerDuration = 0
        var publishedAt = 0
        var anchor:String { parentID ?? id }
        fileprivate var publication:Int { item.date > 0 ? item.date : Int.max }
        func matches(_ query:String) -> Bool {
            query.isEmpty || number.localizedCaseInsensitiveContains(query)
                || title.localizedCaseInsensitiveContains(query) || item.bv.localizedCaseInsensitiveContains(query)
        }
    }
    enum Order:String,CaseIterable,Sendable {
        case ascending = "正序",descending = "倒序",recent = "最近观看"
    }
    struct Card:Identifiable,Sendable {
        let id:String
        let first:Row
        var rows:[Row]
        func contains(_ current:Row?) -> Bool { rows.contains { $0.id == current?.id } }
    }
    static func boundaries(_ groups:[Group],nested:Bool) -> (first:String,last:String)? {
        guard let first = groups.first?.rows.first,let last = groups.last?.rows.last else { return nil }
        return (nested ? first.anchor : first.id,nested ? last.anchor : last.id)
    }
    struct Group:Identifiable,Sendable {
        let id:Int
        let name:String
        var rows:[Row]
        func cards(nested:Bool) -> [Card] {
            var cards = [Card]()
            for row in rows {
                if nested,let parent = row.parentID,cards.last?.id == parent,
                   cards.last?.first.item.bv == row.item.bv {
                    cards[cards.count-1].rows.append(row)
                } else {
                    cards.append(Card(id:nested ? row.anchor : row.id,first:row,rows:[row]))
                }
            }
            return cards
        }
    }
    struct Contributor:Identifiable,Sendable {
        let author:Media
        let role:String
        let appearance:CreatorAppearance
        var id:Int { author.mid }

        // VideoStaff. Treat a missing verification as missing, never type 0.
        // The avatar, role and fallback mark come from the same MID.
        private static func member(_ row:Wire,mid:Int,owner:Media? = nil) -> Self? {
            guard mid > 0,owner == nil || owner?.mid == mid,
                  let appearance = CreatorAppearance.staff(row,owner:mid) else { return nil }
            func text(_ key:String) -> String { (row.valueMap?[key] as? String)?.trimmed ?? "" }
            let role = text("title").plain.or(owner == nil ? "创作成员" : "UP 主")
            let name = (owner?.name.trimmed ?? "").or(text("name"))
            let face = (owner?.avatar.trimmed ?? "").or(CreatorAppearance.image(text("face"))?.absoluteString ?? "")
            guard var author = Media.author(mid,name,face),author.mid == mid else { return nil }
            if author.name.isEmpty {
                author.name = "UID \(mid)"
                author.title = author.name
            }
            return Self(author:author,role:role,appearance:appearance)
        }

        // resolveCreatorTeamMembers. Prefer the owner's established profile,
        // then preserve first occurrence order. A repeated MID cannot replace
        // another row's name, role or badge. Never derive follow state here.
        static func resolve(_ raw:Wire,media:Media) -> (members:[Self],fallback:CreatorAppearance?) {
            let staff = raw["staff"].list
            guard !staff.isEmpty,media.kind == .video,media.episode == 0,media.mid > 0,
                  !raw["bvid"].exists || CardVideoID(raw["bvid"].text)?.bvid == media.bv,
                  !raw["owner"]["mid"].exists || raw["owner"]["mid"].actionCount.intValue == media.mid
            else { return ([],nil) }
            var seen = Set<Int>()
            var lead:Wire?
            var members:[Self] = []
            for row in staff {
                guard let mid = row["mid"].actionCount.intValue,mid > 0,seen.insert(mid).inserted else { continue }
                if mid == media.mid { lead = row }
                else if let contributor = member(row,mid:mid) { members.append(contributor) }
            }
            guard lead != nil || !members.isEmpty,
                  let owner = member(lead ?? Wire(["mid":media.mid]),mid:media.mid,owner:media)
            else { return ([],nil) }
            members.insert(owner,at:0)
            return (members,lead == nil ? nil : owner.appearance)
        }
    }
    // Shared by the portrait pager and regular collection sheet.
    static func toggling(_ id:Int,in current:[Int]) -> [Int] {
        guard id > 0 else { return current }
        if current.contains(id) { return current.filter { $0 != id } }
        return Array(current.suffix(127)) + [id]
    }
    static func exactPart(online:Bool,portrait:Bool,explicit:Bool,selected:Bool = false) -> Bool {
        online || ((portrait || selected) && explicit)
    }
    var groups:[Group] = []
    private var collectionBV = ""
    private var collectionCount = 0
    private var collectionPositions:[Int:Int] = [:]
    func collectionPosition(_ item:Media) -> String? {
        guard hasCollection,item.kind == .video,item.episode == 0,!collectionBV.isEmpty,
              item.bv == collectionBV,let position = collectionPositions[max(0,item.cid)] ?? collectionPositions[0]
        else { return nil }
        return "\(position)/\(collectionCount)"
    }
    private(set) var collectionID = 0
    private(set) var collectionShare:URL?
    private(set) var collectionExclusive = false
    private(set) var published:[Row] = []
    var title = ""
    var intro = ""
    private(set) var creatorAppearance:CreatorAppearance?
    var team:[Contributor] = []
    var badges:[String] = []
    private(set) var allowsShareDrag = false
    private var publication:VideoPublication?
    func publication(for media:Media,online:Bool) -> VideoPublication? {
        guard online,media.kind == .video,media.episode == 0,publication?.bv == media.bv else { return nil }
        return publication
    }
    var coinLimit = 2
    var descriptionText = AttributedString()
    var hasParts:Bool { groups.first?.id == -1 }
    var hasCollection:Bool { groups.contains { $0.id >= 0 } }
    var available:Bool { !groups.isEmpty }

    init() {}
    init(_ raw:Wire, media:Media, parts:[Part]) {
        descriptionText = VideoInfoPolicy.richDescription(raw["desc_v2"].list,fallback:media.details)
        publication = VideoPublication(raw,media:media)
        allowsShareDrag = publication != nil && VideoPreviewDrag.permits(raw["rights"])
        coinLimit = raw["copyright"].int == 2 ? 1 : 2
        if raw["is_upower_exclusive"].yes {
            badges.append(raw["is_upower_preview"].yes ? "充电专属 · 可试看" : "充电专属")
        } else if publication != nil,media.interactive == true {
            badges.append("互动视频")
        }
        let contributors = Contributor.resolve(raw,media:media)
        team = contributors.members
        creatorAppearance = contributors.fallback
        if raw["rights"]["is_cooperation"].yes || !team.isEmpty { badges.append("联合投稿") }
        if parts.count > 1 {
            let rows = parts.enumerated().map { index, p -> Row in
                var item = media
                item.cid = p.id
                item.duration = p.duration
                item.progress = 0
                item.viewedAt = 0
                let preview = EpisodeSheetPolicy.Preview(p,index:index)
                return Row(id:"p-\(p.id)",number:"P\(preview.number)",title:preview.title,
                           cover:p.cover,item:item,part:true)
            }
            groups.append(Group(id:-1,name:"分 P",rows:rows))
        }
        let season = raw["ugc_season"]
        collectionBV = media.bv
        collectionID = max(0,season["id"].int)
        collectionShare = EpisodeSheetPolicy.share(mid:season["mid"].int,season:collectionID)
        collectionExclusive = raw["is_upower_exclusive"].yes || raw["is_upower_exclusive_with_qa"].yes
        if collectionID == 0 {
            collectionID = season["sections"].list.lazy.map { $0["season_id"].int }.first { $0 > 0 } ?? 0
        }
        title = season["title"].text.trimmed.or("合集")
        intro = season["intro"].text.trimmed.or(season["desc"].text.trimmed)
        for (section,group) in season["sections"].list.enumerated() {
            var rows:[Row] = []
            for (index,episode) in group["episodes"].list.enumerated() {
                collectionCount += 1
                if episode["bvid"].text == collectionBV {
                    if collectionPositions[0] == nil { collectionPositions[0] = collectionCount }
                    let cid = episode["cid"].int
                    if cid > 0,collectionPositions[cid] == nil { collectionPositions[cid] = collectionCount }
                }
                guard var video = Media(episode) else { continue }
                let arc = episode["arc"]
                video.aid = episode["aid"].int > 0 ? episode["aid"].int : arc["aid"].int
                video.title = episode["title"].text.trimmed.or(arc["title"].text.trimmed).or("第\(index+1)集")
                video.cover = arc["pic"].text.or(season["cover"].text)
                let publishedAt = max(0,arc["pubdate"].int)
                video.date = publishedAt > 0 ? publishedAt : max(0,arc["ctime"].int)
                let views = Self.count(arc["stat"]["view"])
                let dm = Self.count(arc["stat"]["danmaku"])
                video.views = views ?? 0
                video.danmaku = dm ?? 0
                let known = collectionExclusive && EpisodeSheetPolicy.matches(bv:video.bv,aid:video.aid,
                    detailBV:raw["bvid"].text,detailAid:raw["aid"].int)
                let access = known ? "充电专属" : EpisodeSheetPolicy.label(episode,arc)
                let pages = episode["pages"].list
                var seen = Set<Int>()
                // A page without its own CID cannot be selected. Do not let it
                // inherit the outer CID and shadow a later, playable part.
                let validPages = pages.enumerated().filter { $0.element["cid"].int > 0 }
                let children = validPages.isEmpty ? [(offset:0,element:Wire())] : validPages
                for (offset,page) in children {
                    var target = video
                    if page["cid"].int > 0 { target.cid = page["cid"].int }
                    if video.bv == collectionBV,target.cid > 0,collectionPositions[target.cid] == nil {
                        collectionPositions[target.cid] = collectionCount
                    }
                    guard seen.insert(target.cid).inserted else { continue }
                    let n = page["page"].int > 0 ? page["page"].int : offset+1
                    let multipart = pages.count > 1 && !validPages.isEmpty
                    let label = multipart ? "\(index+1) · P\(n)" : "\(index+1)"
                    let suffix = multipart ? " · " + page["part"].text.trimmed.or("第\(n)P") : ""
                    target.duration = max(0,validPages.isEmpty ? arc["duration"].int : page["duration"].int)
                    rows.append(Row(id:"s-\(section)-\(index)-\(offset)",number:label,title:video.title+suffix,
                        cover:page["first_frame"].text.or(video.cover),item:target,access:access,views:views,bullets:dm,episodeIndex:index,
                        parentID:multipart ? "season-\(section)-\(index)" : nil,
                        partTitle:"P\(n)" + (page["part"].text.trimmed.isEmpty ? "" : " · " + page["part"].text.trimmed),
                        outerDuration:max(0,arc["duration"].int),publishedAt:publishedAt))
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
    func swipeTarget(current:Media,forward:Bool,reverseSeason:Bool,reverseParts:Bool = false) -> Row? {
        guard current.kind == .video,current.episode == 0,!current.bv.isEmpty,
              current.interactive != true else { return nil }
        let step = forward ? 1 : -1
        if let pages = groups.first(where:{ $0.id == -1 })?.rows,pages.count > 1 {
            guard let index = pages.firstIndex(where:{ $0.item.key == current.key }) else { return nil }
            if let next = VideoPartOrderPolicy.next(index,count:pages.count,forward:forward,reversed:reverseParts) {
                return pages[next]
            }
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
    // CollectionEpisodePolicy.resolveCurrentUgcEpisodeIndex may scroll to
    // the same BV even when its selected page isn't listed. isCurrentUgcEpisode
    // must not disable a different, explicitly identified CID in that case.
    func focus(_ media:Media,collection:Bool) -> (current:Row?,location:Row?) {
        guard !media.id.isEmpty else { return (nil,nil) }
        var fallback:Row?
        var unspecified:Row?
        for group in groups where (group.id >= 0) == collection {
            for row in group.rows where row.item.id == media.id {
                if row.item.cid == media.cid { return (row,row) }
                if fallback == nil && collection { fallback = row }
                if unspecified == nil && collection && row.item.cid <= 0 { unspecified = row }
            }
        }
        // External queues and episodes without explicit page identities
        // still use the existing video-level match.
        let current = media.cid <= 0 || published.isEmpty ? fallback : unspecified
        return (current,fallback)
    }
    func current(_ media:Media,collection:Bool) -> Row? {
        focus(media,collection:collection).current
    }
    func location(_ media:Media,collection:Bool) -> Row? {
        focus(media,collection:collection).location
    }
    // The committed page remains selected during switchPage. Bind the
    // provisional status to the exact outgoing BV and requested CID.
    struct PartStatus:Sendable {
        enum Mark:String,Sendable { case loading = "正在载入",failed = "上次切换失败" }
        let bv:String
        let cid:Int
        let mark:Mark
        init?(source:Media?,pending:Int?,failed:Int?) {
            guard let source,source.kind == .video,source.episode == 0,!source.bv.isEmpty,
                  let target = pending ?? failed,target > 0,target != source.cid else { return nil }
            bv = source.bv
            cid = target
            mark = pending != nil ? .loading : .failed
        }
        func marker(for item:Media) -> Mark? {
            item.kind == .video && item.episode == 0 && item.bv == bv && item.cid == cid ? mark : nil
        }
    }
    func visible(collection:Bool,query:String,reversed:Bool,recent:Bool = false,current:Row? = nil) -> [Group] {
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
            if collection,!published.isEmpty,recent {
                // RECENT means current episode first, other entries in source
                // order. No history lookup and no reordering of nested pages.
                if let current {
                    let head = copy.rows.filter { $0.anchor == current.anchor }
                    if !head.isEmpty { copy.rows = head + copy.rows.filter { $0.anchor != current.anchor } }
                }
            } else if collection,!published.isEmpty {
                copy.rows.sort { lhs,rhs in
                    let a = (lhs.publication,lhs.episodeIndex)
                    let b = (rhs.publication,rhs.episodeIndex)
                    return reversed ? a > b : a < b
                }
            } else if reversed { copy.rows.reverse() }
            return copy
        }
    }
    func menuGroups(reverseSeason:Bool,recent:Bool = false,current:Row? = nil,reverseParts:Bool = false) -> [Group] {
        visible(collection:false,query:"",reversed:reverseParts) +
            visible(collection:true,query:"",reversed:reverseSeason,recent:recent,current:current)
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
}

// VideoHonorNavigationPolicyTest: use the explicit week, then the Bili
// URL, then the displayed text. Unknown redirects never open arbitrary hosts.
struct VideoHonor:Hashable,Sendable {
    enum Destination:Hashable,Sendable {
        case precious,weekly(Int?),ranking,popular,web(URL)
    }
    let text:String
    let destination:Destination

    private static func positive(_ text:String) -> Int? {
        guard let number = VideoActionCount.parse(text).intValue,number > 0,number <= Int(Int32.max) else { return nil }
        return number
    }
    private static func week(_ link:String,caption:String) -> Int? {
        if let url = URLComponents(string:link),let host = url.host?.lowercased(),
           url.user == nil,url.password == nil {
            let path = url.path.split(separator:"/").map(String.init)
            let app = url.scheme == "bilibili" && host == "popular" && path == ["weekly"]
            let web = link.biliLink != nil && ["www.bilibili.com","m.bilibili.com","bilibili.com"].contains(host)
                && path == ["v","popular","weekly"]
            if app || web {
                for key in ["number","num"] {
                    if let raw = url.queryItems?.first(where:{ $0.name == key })?.value,let number = positive(raw) {
                        return number
                    }
                }
            }
        }
        if let range = caption.range(of:#"第\s*[0-9]+\s*期"#,options:.regularExpression) {
            return positive(String(caption[range].filter { $0.isNumber }))
        }
        return nil
    }
    init?(_ data:Wire,aid:Int) {
        if let origin = data["aid"].actionCount.intValue,origin > 0,aid > 0,origin != aid { return nil }
        let name = data["honor_name"].text.plain.trimmed
            .replacingOccurrences(of:#"第\s*([0-9]+)\s*([期名])"#,with:"第$1$2",options:.regularExpression)
        let url = data["honor_url"].text.trimmed
        let detail = data["desc"].text.trimmed
        switch data["type"].actionCount.intValue ?? 0 {
        case 1: text = name.or("入站必刷收录"); destination = .precious
        case 2:
            let explicit = data["weekly_recommend_num"].actionCount.intValue.flatMap { Self.positive(String($0)) }
            let number = explicit ?? Self.week(url,caption:name + " " + detail)
            text = name.or(explicit.map { "第\($0)期每周必看" } ?? "每周必看")
            destination = .weekly(number)
        case 3:
            text = name.or(Self.positive(detail).map { "全站排行榜最高第\($0)名" } ?? "全站排行榜上榜作品")
            destination = .ranking
        case 4: text = name.or("热门"); destination = .popular
        default:
            guard !name.isEmpty,let safe = url.biliLink,safe.user == nil,safe.password == nil else { return nil }
            text = name
            destination = .web(safe)
        }
    }
}

// Title and stats use precise local time. News also includes a relative
// label for recent publications, never a duplicate abbreviated date.
struct VideoPublishTime:Equatable,Sendable {
    let label:String
    let highlighted:Bool
    private static let areas = ["资讯","热点","环球","社会","新闻","时政"]
    private static let words = ["时政","新闻","快讯","发布会","记者会","回应","通报","局势","突发","声明","公告",
        "联合国","白宫","国务院","外交部","国防部","两会","俄乌","巴以","选举"]

    init?(stamp:Int,partition:String,title:String,now:Date = .now,zone:TimeZone = .current) {
        guard (1...253_402_300_799).contains(stamp),now.timeIntervalSince1970.isFinite else { return nil }
        let date = Date(timeIntervalSince1970:Double(stamp))
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let components = calendar.dateComponents([.year,.month,.day,.hour,.minute],from:date)
        guard let year = components.year,let month = components.month,let day = components.day,
              let hour = components.hour,let minute = components.minute else { return nil }
        let clock = String(format:"%02d:%02d",hour,minute)
        let precise = String(format:"%04d-%02d-%02d ",year,month,day) + clock
        highlighted = Self.areas.contains { partition.contains($0) } || Self.words.contains { title.contains($0) }
        guard highlighted else { label = precise; return }
        let elapsed = max(0,now.timeIntervalSince(date))
        let relative:String
        if elapsed < 60 { relative = "刚刚" }
        else if elapsed < 3600 { relative = "\(Int(elapsed / 60))分钟前" }
        else if elapsed < 86400 { relative = "\(Int(elapsed / 3600))小时前" }
        else {
            let days = calendar.dateComponents([.day],from:calendar.startOfDay(for:date),to:calendar.startOfDay(for:now)).day ?? 4
            if days == 1 { relative = "昨天 " + clock }
            else if (2...3).contains(days) { relative = "\(days)天前" }
            else { relative = "" }
        }
        label = "发布时间 " + (relative.isEmpty ? "" : relative + "  ·  ") + precise
    }
}

struct VideoPublication:Sendable {
    let bv:String
    let partition:String
    let area:Int?
    let time:VideoPublishTime?
    let honors:[VideoHonor]
    let declarations:[String]
    init?(_ raw:Wire,media:Media) {
        guard media.kind == .video,media.episode == 0,media.bv.count == 12,
              raw["bvid"].text == media.bv else { return nil }
        bv = media.bv
        let name = raw["tname"].text.plain.trimmed
        partition = name
        let id = raw["tid"].actionCount.intValue ?? 0
        area = !name.isEmpty && (1...Int(Int32.max)).contains(id) ? id : nil
        time = VideoPublishTime(stamp:raw["pubdate"].actionCount.intValue ?? 0,partition:name,title:media.title)
        var found = Set<VideoHonor>()
        honors = raw["honor_reply"]["honor"].list.compactMap { row -> VideoHonor? in
            guard let item = VideoHonor(row,aid:media.aid),found.insert(item).inserted else { return nil }
            return item
        }
        let message = raw["argue_info"]["argue_msg"].text.plain.trimmed
        let warning = "未经作者授权，请勿转载"
        var lines = message.isEmpty ? [] : [message]
        if raw["rights"]["no_reprint"].actionCount.intValue == 1,message != warning { lines.append(warning) }
        declarations = lines
    }
}

// OnlineCountPolling and VideoOnlineCountVisibilityEffect. One consumer
// leaving cannot cancel a different consumer of the same playing media.
struct WatchingSession {
    struct Visit:Equatable,Sendable {
        let media:WatchingNow
        let scope:HistoryScope
        let generation:UUID
    }
    private(set) var visit:Visit?
    private(set) var consumers = Set<UUID>()
    private(set) var refused = false
    var active:Visit? { consumers.isEmpty || refused ? nil : visit }
    mutating func attach(_ owner:UUID,to next:Visit?) {
        if let next {
            if next != visit {
                visit = next
                refused = false
                consumers.removeAll()
            }
            consumers.insert(owner)
        } else { consumers.remove(owner) }
    }
    mutating func refuse(_ current:Visit) {
        guard current == active else { return }
        refused = true
    }
}

struct WatchingNow:Equatable,Sendable {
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
