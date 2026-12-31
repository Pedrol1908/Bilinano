// GPL-3.0 · BpxChannelScreen, BpxModels and BpxSandboxRuntime (710).
import Foundation

enum BpxMediaChannelPolicy {
    enum Layout:String,CaseIterable {
        case list,grid,poster
        var title:String {
            switch self {
            case .list: return "列表"
            case .grid: return "网格"
            case .poster: return "竖版"
            }
        }
        var icon:String {
            switch self {
            case .list: return "list.bullet"
            case .grid: return "square.grid.2x2"
            case .poster: return "rectangle.portrait.split.2x1"
            }
        }
    }
    struct Category:Identifiable,Equatable {
        let id,title:String
    }
    struct Item:Identifiable,Hashable {
        let id = UUID()
        let raw:Wire
        let title,detailID:String
        let videoID:String?
        static func == (lhs:Self,rhs:Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher:inout Hasher) { hasher.combine(id) }
        init?(_ item:Wire) {
            guard item.valueMap != nil else { return nil }
            raw = item
            title = item["title"].text.trimmed.or("未命名媒体")
            let bv = item["bvid"].text.trimmed
            guard bv.isEmpty || bv.range(of:#"^BV[0-9A-Za-z]{10}\z"#,options:.regularExpression) != nil else { return nil }
            // A native result takes precedence even if a provider also
            // attached an external stream. Never include it in that queue.
            videoID = bv.isEmpty ? nil : bv
            detailID = bv.isEmpty ? item["detailId"].text.trimmed : ""
        }
        var nativeVideo:Media? {
            guard let videoID else { return nil }
            return Media(Wire(["bvid":videoID,"title":videoID]))
        }
        var live:Bool { raw["isLive"].yes || raw["mediaKind"].text.lowercased() == "live" }
        var playable:Bool {
            videoID == nil && detailID.isEmpty && (raw["playable"].yes || !raw["mediaId"].text.trimmed.isEmpty ||
                raw["streams"].list.contains { !$0["url"].text.trimmed.isEmpty })
        }
        // A detail favorite is only a local shelf identity. It must reopen
        // this source's detail mount and is never handed to the player.
        func favoriteEntry(_ source:BpxMediaSource) -> ExternalMediaEntry? {
            if !detailID.isEmpty {
                guard source.mounts.contains(where:{ $0.slot == "media.detail" }) else { return nil }
                return .init(provider:source.provider,id:detailID,title:title,subtitle:"",live:live,streams:[])
            }
            guard playable,!raw.first("mediaId","id").trimmed.isEmpty else { return nil }
            return BpxMediaRoutePolicy.groups(raw,source:source).first?.episodes.first
        }
        var subtitle:String {
            let now = raw["epgNow"].text.trimmed
            return now.isEmpty ? raw["subtitle"].text.trimmed : "正在播出 · " + now
        }
        var detailInput:[String:Any]? {
            guard !detailID.isEmpty else { return nil }
            var input:[String:Any] = ["detailId":detailID]
            for (key,field) in [("mediaId","mediaId"),("itemTitle","title"),("mediaKind","mediaKind")] {
                let value = raw[field].text.trimmed
                if !value.isEmpty { input[key] = value }
            }
            if let meta = raw["meta"].valueMap as? [String:String],!meta.isEmpty { input["meta"] = meta }
            return input
        }
        fileprivate var stableID:String? {
            if let videoID { return "bvid:" + videoID }
            for field in ["id","detailId","mediaId","bvid"] {
                let value = raw[field].text.trimmed
                if !value.isEmpty { return field + ":" + value }
            }
            return nil
        }
    }
    struct Program:Identifiable {
        let id:Int
        let title,time:String
        let current:Bool
        static func list(_ detail:Wire) -> [Self] {
            detail["epgList"].list.enumerated().compactMap { index,raw in
                let name = raw["title"].text.trimmed
                guard !name.isEmpty else { return nil }
                let time = ["startTime","endTime"].map { raw[$0].text.trimmed }
                    .filter { !$0.isEmpty }.joined(separator:" – ")
                return Self(id:index,title:name,time:time,current:raw["isCurrent"].yes)
            }
        }
    }
    // BpxExternalMediaStore / BpxChannelScreen. The local shelf deliberately
    // retains only opaque keys. Compare those keys forward against the current
    // provider's own metadata. Never put a record key into a BPX request.
    struct Saved:Equatable {
        let favorites,recent:[String]
        let keys:Set<String>
        let provider:String
        init(shelf:ExternalMediaPolicy.Shelf,provider:String,remember:Bool) {
            self.provider = provider
            let owner = ExternalMediaPolicy.key(provider,"")
            var seen = Set<String>()
            favorites = shelf.favorites.filter { $0.provider == owner && seen.insert($0.key).inserted }
                .prefix(200).map(\.key)
            seen.removeAll()
            recent = remember ? shelf.history.filter {
                $0.provider == owner && $0.seconds.isFinite && $0.seconds >= 5 &&
                    $0.seconds < Double(Int.max) && seen.insert($0.key).inserted
            }.prefix(10).map(\.key) : []
            keys = Set(favorites).union(recent)
        }
    }
    struct Match:Identifiable,Equatable {
        let id:String
        let row:UUID
        let title:String
        let episode,canResume:Bool
    }
    struct Location:Equatable {
        let group,index:Int
    }
    // Reject fallback title/index identifiers when reconstructing a queue.
    // A reordered series without stable IDs must be chosen manually.
    static func locations(_ raw:Wire,groups:[ExternalMediaPolicy.Group],provider:String) -> [String:Location] {
        var stable = Set<String>()
        let direct = raw.first("mediaId","id").trimmed
        if !direct.isEmpty { stable.insert(direct) }
        let parent = raw.first("id","detailId","mediaId")
        if !parent.trimmed.isEmpty {
            for group in raw["groups"].list {
                let id = group["id"].text
                guard !id.trimmed.isEmpty else { continue }
                let prefix = ExternalMediaPolicy.key(parent,id)
                for item in group["episodes"].list {
                    let child = item.first("id","mediaId")
                    if !child.trimmed.isEmpty { stable.insert(ExternalMediaPolicy.key(prefix,child)) }
                }
            }
        }
        var result = [String:Location]()
        var duplicate = Set<String>()
        for (g,group) in groups.enumerated() {
            for (i,entry) in group.episodes.enumerated() where entry.provider == provider && stable.contains(entry.id) {
                let identity = entry.identity
                if result[identity] != nil { duplicate.insert(identity) }
                result[identity] = .init(group:g,index:i)
            }
        }
        for key in duplicate { result[key] = nil }
        return result
    }
    struct Lookup {
        private(set) var saved:Saved?
        private(set) var matches:[String:Match] = [:]
        private(set) var checked = Set<UUID>()
        private(set) var failures = Set<UUID>()
        var missing:Int { max(0,(saved?.keys.count ?? 0)-matches.count) }
        mutating func sync(_ target:Saved,rows:[Item],source:BpxMediaSource) {
            let ids = Set(rows.map(\.id))
            matches = matches.filter { target.keys.contains($0.key) && ids.contains($0.value.row) }
            if !target.keys.isSubset(of:saved?.keys ?? []) {
                checked.removeAll()
                failures.removeAll()
            } else {
                checked.formIntersection(ids)
                failures.formIntersection(ids)
            }
            saved = target
            guard !target.keys.isEmpty else { return }
            for row in rows {
                let original = row.detailID.isEmpty ? row.raw.first("mediaId","id") : row.detailID
                guard !original.trimmed.isEmpty else { continue }
                let candidate = ExternalMediaPolicy.key(source.provider,original)
                guard target.keys.contains(candidate) || (original != original.trimmed &&
                      target.keys.contains(ExternalMediaPolicy.key(source.provider,original.trimmed))),
                      let entry = row.favoriteEntry(source) else { continue }
                let key = entry.identity
                guard target.keys.contains(key),matches[key] == nil else { continue }
                // A saved detail opens the detail screen, never a direct
                // resume with a coincidentally equal standalone media ID.
                guard row.detailID.isEmpty || target.favorites.contains(key) else { continue }
                if entry.live && !target.favorites.contains(key) { continue }
                matches[key] = Match(id:key,row:row.id,title:row.title,episode:false,
                                     canResume:row.detailID.isEmpty && !entry.live)
            }
        }
        mutating func include(_ raw:Wire,seed:Item,source:BpxMediaSource) {
            guard let saved,!seed.detailID.isEmpty else { return }
            checked.insert(seed.id)
            failures.remove(seed.id)
            let groups = BpxMediaRoutePolicy.groups(raw,source:source)
            for (key,position) in BpxMediaChannelPolicy.locations(raw,groups:groups,provider:source.provider)
                where saved.keys.contains(key) && matches[key] == nil {
                let entry = groups[position.group].episodes[position.index]
                if entry.live && !saved.favorites.contains(key) { continue }
                matches[key] = Match(id:key,row:seed.id,title:entry.title,episode:true,canResume:!entry.live)
            }
        }
        mutating func failed(_ row:UUID) {
            checked.insert(row)
            failures.insert(row)
        }
        mutating func retryFailures() {
            checked.subtract(failures)
            failures.removeAll()
        }
    }
    struct Request:Equatable {
        let channel,query,filter,cursor:String
        let page:Int
        var input:[String:Any] {
            var data:[String:Any] = ["page":page,"pageSize":20]
            if query.isEmpty {
                data["channelId"] = channel
                if !filter.isEmpty { data["filter"] = filter }
                if !cursor.isEmpty { data["cursor"] = cursor }
            } else { data["query"] = query }
            return data
        }
    }
    struct Feed {
        let channel,query:String
        private(set) var filter:String
        private(set) var categories:[Category] = []
        private(set) var layout:Layout = .list
        private(set) var rows:[Item] = []
        private(set) var page = 0
        private(set) var total:Int?
        private(set) var hint = ""
        private var more = true
        private var cursor = ""
        private var seenCursors = Set<String>()
        private var seen = Set<String>()
        init(channel:String,query:String = "",filter:String = "") {
            self.channel = channel
            self.query = query.trimmed
            self.filter = self.query.isEmpty ? filter : ""
        }
        var next:Request? {
            guard more,page < Int.max else { return nil }
            return Request(channel:channel,query:query,filter:filter,cursor:cursor,page:page+1)
        }
        // Replacements are applied only after a successful read. Keep the
        // existing category bar when a later response omits its metadata.
        func refreshing(filter:String? = nil) -> Self {
            var fresh = Self(channel:channel,query:query,filter:filter ?? self.filter)
            fresh.categories = categories
            fresh.layout = layout
            return fresh
        }
        // A secondary category carries only its next request and duplicate
        // ledger between turns. Do not keep an entire feed of stream URLs.
        fileprivate mutating func finishScanPage() {
            rows.removeAll()
            categories.removeAll()
        }
        fileprivate mutating func releaseRows() { rows.removeAll() }
        @discardableResult mutating func accept(_ raw:Wire,for request:Request) -> Bool {
            guard next == request,raw["items"].isList else { return false }
            if let style = Layout(rawValue:raw["layout"].text.trimmed.lowercased()) { layout = style }
            if query.isEmpty {
                var ids = Set<String>()
                let choices = raw["categories"].list.compactMap { raw -> Category? in
                    let id = raw["id"].text.trimmed
                    guard !id.isEmpty,ids.insert(id).inserted else { return nil }
                    return Category(id:id,title:raw["title"].text.trimmed.or(id))
                }
                if !choices.isEmpty {
                    categories = choices
                    if filter.isEmpty { filter = choices[0].id }
                }
                hint = raw["emptyHint"].text.trimmed.or("频道暂无内容")
            } else {
                if let count = raw["total"].actionCount.intValue,count >= 0 { total = count }
                hint = "未找到与「" + query + "」匹配的内容"
            }
            let before = rows.count
            for item in raw["items"].list.compactMap(Item.init) {
                if let id = item.stableID,!seen.insert(id).inserted { continue }
                rows.append(item)
            }
            page = request.page
            let token = query.isEmpty ? raw["nextCursor"].text : ""
            cursor = token.trimmed.isEmpty ? "" : token
            // Stop a cyclic cursor without losing new items from this page.
            // Page-number feeds can advance without a cursor.
            more = raw["hasMore"].yes && (cursor.isEmpty ? rows.count > before : seenCursors.insert(cursor).inserted)
            return true
        }
    }

    // BpxChannelScreen.launchFavoriteItem / launchResumeRecord (711).
    // Scope the search to one installed source. A mount title or position
    // is never part of the identity. A result lives only on its source page.
    struct Recovery {
        struct Result:Identifiable {
            let id = UUID()
            let entry:ExternalMediaEntry
            let folder:Item?
            let queue:[ExternalMediaEntry]
            let index:Int
            let group:String
        }
        let mount:BpxMediaSource.Mount
        let saved:Saved
        private(set) var feed:Feed
        private(set) var cards = [Result]()
        private(set) var details = [Item]()
        private(set) var selected:Item?
        private(set) var episodes = [Result]()
        private(set) var ambiguous = false
        init?(mount:BpxMediaSource.Mount,source:BpxMediaSource,saved:Saved) {
            guard mount.slot == "channel.feed",source.mounts.contains(mount),
                  saved.provider == source.provider,!saved.keys.isEmpty else { return nil }
            self.mount = mount
            self.saved = saved
            feed = Feed(channel:mount.id)
        }
        func refreshing(filter:String? = nil) -> Self? {
            guard filter == nil || feed.categories.contains(where:{ $0.id == filter }) else { return nil }
            var copy = self
            copy.feed = feed.refreshing(filter:filter)
            copy.clearPage()
            return copy
        }
        private mutating func clearPage() {
            cards.removeAll()
            details.removeAll()
            selected = nil
            episodes.removeAll()
            ambiguous = false
        }
        private func wanted(_ entry:ExternalMediaEntry,folder:Bool = false) -> Bool {
            let key = entry.identity
            return entry.provider == saved.provider && saved.keys.contains(key) &&
                ((!folder && !entry.live) || saved.favorites.contains(key))
        }
        mutating func receive(_ raw:Wire,for request:Request,source:BpxMediaSource) -> Bool {
            guard source.provider == saved.provider,source.mounts.contains(mount),
                  request.channel == mount.id,feed.accept(raw,for:request) else { return false }
            clearPage()
            feed.releaseRows()
            // Count before Feed's list de-duplication. A duplicated detail
            // cannot safely provide a seed, even if the card titles differ.
            let items = raw["items"].list.compactMap(Item.init)
            var counts = [String:Int]()
            var identified = [(Item,ExternalMediaEntry)]()
            for item in items where item.videoID == nil {
                let id = item.detailID.isEmpty ? item.raw.first("mediaId","id").trimmed : item.detailID
                guard !id.isEmpty else { continue }
                let key = ExternalMediaPolicy.key(source.provider,id)
                counts[key,default:0] += 1
                guard let entry = item.favoriteEntry(source),entry.identity == key else { continue }
                identified.append((item,entry))
            }
            var direct = [ExternalMediaEntry]()
            for (item,entry) in identified {
                guard counts[entry.identity] == 1 else { ambiguous = true; continue }
                if item.detailID.isEmpty { direct.append(entry) }
                else {
                    details.append(item)
                    if wanted(entry,folder:true) {
                        cards.append(Result(entry:entry,folder:item,queue:[],index:0,group:"详情收藏"))
                    }
                }
            }
            for (index,entry) in direct.enumerated() where wanted(entry) {
                cards.append(Result(entry:entry,folder:nil,queue:direct,index:index,group:entry.live ? "直播" : "单片"))
            }
            return true
        }
        mutating func receive(_ raw:Wire,detail seed:Item,source:BpxMediaSource) -> Bool {
            guard source.provider == saved.provider,source.mounts.contains(mount),details.contains(seed),
                  !seed.detailID.isEmpty,raw.valueMap != nil,
                  raw["detailId"].text.trimmed.or(seed.detailID) == seed.detailID else { return false }
            selected = seed
            episodes.removeAll()
            let groups = BpxMediaRoutePolicy.groups(raw,source:source)
            var positions = BpxMediaChannelPolicy.locations(raw,groups:groups,provider:source.provider)
            // Exclude ambiguous group or episode identifiers even when a
            // second copy lacks a playable route and groups() omitted it.
            let parent = raw.first("id","detailId","mediaId")
            let sourceGroups = raw["groups"].list
            let groupCounts = Dictionary(grouping:sourceGroups,by:{ $0["id"].text })
            for group in sourceGroups {
                let id = group["id"].text
                let prefix = ExternalMediaPolicy.key(parent,id)
                var seen = Set<String>()
                for episode in group["episodes"].list {
                    let child = episode.first("id","mediaId")
                    guard groupCounts[id]?.count == 1,seen.insert(child).inserted else {
                        let key = ExternalMediaPolicy.key(source.provider,ExternalMediaPolicy.key(prefix,child))
                        positions[key] = nil
                        continue
                    }
                }
            }
            let folderKey = ExternalMediaPolicy.key(source.provider,seed.detailID)
            for (groupIndex,group) in groups.enumerated() {
                var queue = [ExternalMediaEntry]()
                for (index,entry) in group.episodes.enumerated() {
                    let key = entry.identity
                    // A favorite for the folder alone is not a saved episode.
                    guard positions[key] == Location(group:groupIndex,index:index) else {
                        if saved.keys.contains(key) { ambiguous = true }
                        continue
                    }
                    if key != folderKey || saved.recent.contains(key) { queue.append(entry) }
                }
                for (index,entry) in queue.enumerated() where wanted(entry) {
                    episodes.append(Result(entry:entry,folder:nil,queue:queue,index:index,group:group.title))
                }
            }
            return true
        }
        func result(_ id:UUID,saved:Saved) -> Result? {
            guard saved == self.saved else { return nil }
            return cards.first { $0.id == id } ?? episodes.first { $0.id == id }
        }
    }

    // Android's BpxChannelScreen can re-open an extension's records even
    // outside the visible category. The iOS shelf stores only opaque hashes.
    // Use user-requested, read-only feed lookups to find the current media.
    struct Categories {
        struct Reference {
            let match:Match
            let request:Request
            let detail:String
            // Re-read the original page on tap. A renamed title, title
            // collision or moved item is never enough to select a stream.
            func locate(_ raw:Wire,source:BpxMediaSource) -> (Item,[Item])? {
                guard raw["items"].isList else { return nil }
                let rows = raw["items"].list.compactMap(Item.init)
                let valid = rows.filter { item in
                    guard item.videoID == nil,item.detailID == detail else { return false }
                    if match.episode { return !detail.isEmpty }
                    guard let entry = item.favoriteEntry(source) else { return false }
                    return entry.identity == match.id && (!match.canResume || !entry.live)
                }
                guard valid.count == 1,let seed = valid.first else { return nil }
                return (seed,rows)
            }
        }
        private let channel,selected:String
        private let choices:[Category]
        let saved:Saved
        private var queue:[Feed]
        private var pending:Request?
        private var page = Lookup()
        private var waiting:[Item] = []
        private var retry:[Request] = []
        private var failed:[Feed] = []
        private(set) var found:[String:Reference] = [:]
        private(set) var pages = 0
        init(_ visible:Feed,saved:Saved) {
            channel = visible.channel
            selected = visible.filter
            choices = visible.categories
            self.saved = saved
            queue = visible.query.isEmpty ? visible.categories.filter { $0.id != visible.filter }
                .map { Feed(channel:visible.channel,filter:$0.id) } : []
        }
        func valid(_ visible:Feed,saved:Saved) -> Bool {
            self.saved == saved && visible.query.isEmpty && channel == visible.channel &&
                visible.filter == selected && visible.categories == choices
        }
        var next:Request? { waiting.isEmpty ? queue.first?.next ?? retry.first : nil }
        var detail:Item? { waiting.first }
        var hasWork:Bool { next != nil || detail != nil || !failed.isEmpty }
        var hasFailures:Bool { !failed.isEmpty || !retry.isEmpty }
        func category(_ request:Request) -> String {
            choices.first { $0.id == request.filter }?.title ?? request.filter
        }
        mutating func retryPages() {
            queue.append(contentsOf:failed)
            failed.removeAll()
        }
        mutating func fail(_ request:Request) {
            guard request == next else { return }
            if queue.first?.next == request { failed.append(queue.removeFirst()) }
            else if retry.first == request {
                let previous = retry.removeFirst()
                retry.append(previous)
            }
        }
        mutating func receive(_ raw:Wire,for request:Request,source:BpxMediaSource) -> Bool {
            guard request == next else { return false }
            var rows:[Item]
            if var active = queue.first,active.next == request {
                guard active.accept(raw,for:request) else { return false }
                rows = active.rows
                queue.removeFirst()
                active.finishScanPage()
                if active.next != nil { queue.append(active) }
            } else {
                guard retry.first == request,raw["items"].isList else { return false }
                retry.removeFirst()
                rows = raw["items"].list.compactMap(Item.init)
            }
            pages += 1
            pending = request
            page = .init()
            page.sync(saved,rows:rows,source:source)
            waiting = source.mounts.contains { $0.slot == "media.detail" } ?
                rows.filter { !$0.detailID.isEmpty } : []
            collect(rows,request:request)
            return true
        }
        mutating func resolve(_ raw:Wire?,seed:Item,source:BpxMediaSource) {
            guard let pending,seed.id == detail?.id else { return }
            waiting.removeFirst()
            if let raw {
                page.include(raw,seed:seed,source:source)
                collect([seed],request:pending)
            } else if !retry.contains(pending) { retry.append(pending) }
        }
        private mutating func collect(_ rows:[Item],request:Request) {
            let ids = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
            for (key,match) in page.matches where found[key] == nil {
                if let row = ids[match.row] {
                    found[key] = Reference(match:match,request:request,detail:row.detailID)
                }
            }
        }
    }
}
