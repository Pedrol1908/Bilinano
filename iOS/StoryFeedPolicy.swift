// GPL-3.0 · StoryFeedPolicy.kt, StoryFeedSession.kt and StoryViewModel.kt.
import Foundation

enum StoryFeedPolicy {
    // Feed dimensions can be attached to the URI rather than the card.
    static func verticalURI(_ raw:String) -> Bool? {
        guard raw.contains("player_width"),let fields = URLComponents(string:raw)?.queryItems else { return nil }
        func int(_ name:String) -> Int32? { fields.last(where:{ $0.name == name })?.value.flatMap { Int32($0) } }
        guard let w = int("player_width"),let h = int("player_height"),w > 0,h > 0 else { return nil }
        return int("player_rotate") == 1 ? w > h : h > w
    }
    static func direct(_ item:Media,enabled:Bool,minimum:Double,scheduled:Bool) -> Bool {
        guard enabled,!scheduled,item.kind == .video,item.episode == 0,!item.bv.isEmpty,
              item.interactive != true,item.excludedFromBatch != true else { return false }
        if item.portrait { return true }
        guard let marker = item.cover.range(of:"@[0-9]+w_[0-9]+h",options:.regularExpression) else { return false }
        let pair = item.cover[marker].dropFirst().dropLast().split(separator:"_")
        guard pair.count == 2,let w = Int32(pair[0].dropLast()),let h = Int32(pair[1]),w > 0,h > 0 else { return false }
        return Double(h)/Double(w) > ratio(minimum)
    }
    enum Source:Sendable { case story, home }
    enum Step { case fetch, ready, exhausted }

    struct Cursor:Sendable {
        private(set) var source = Source.story
        private(set) var displayID = 1
        private(set) var homePage = 0
        private var empty = 0
        mutating func begin() { empty = 0 }
        init(source:Source = .story,displayID:Int = 1,homePage:Int = 0) {
            self.source = source
            self.displayID = max(1,displayID)
            self.homePage = max(0,homePage)
        }
        func fields(seed:String,aid:Int = 0) -> [String:String] {
            if source == .story {
                var query = ["display_id":String(displayID),"fnval":"4048","fnver":"0","force_host":"0",
                    "fourk":"1","qn":"32","ps":"20","pull":displayID <= 1 ? "true" : "false",
                    "channel":"master","disable_rcmd":"0","platform":"android","c_locale":"zh_CN","s_locale":"zh_CN"]
                if !seed.trimmed.isEmpty { query["bvid"] = seed.trimmed }
                if aid > 0 { query["aid"] = String(aid) }
                return query
            }
            var query = Pai.desktop
            query["fresh_idx"] = String(homePage)
            query["fresh_type"] = homePage == 0 ? "0" : "4"
            return query
        }
        mutating func fallback() {
            source = .home
            empty = 0
        }
        // A failed request never consumes a page. Even an all-duplicate success does.
        mutating func received(rawEmpty:Bool,appended:Bool,onlyVertical:Bool) -> Step {
            if source == .story { displayID += 1 } else { homePage += 1 }
            if appended { empty = 0; return .ready }
            empty += 1
            let limit = onlyVertical ? 6 : 3
            if source == .story && (rawEmpty || empty >= limit) { fallback() }
            else if empty >= limit { empty = 0; return .exhausted }
            return .fetch
        }
    }

    static func ratio(_ value:Double) -> Double {
        value.isFinite ? min(1.5,max(0.8,value)) : 1
    }
    static func vertical(_ dimensions:Wire,minimum:Double) -> Bool? {
        let width = dimensions["width"].int, height = dimensions["height"].int
        guard width > 0,height > 0 else { return nil }
        let rotation = dimensions["rotate"].int
        let swap = rotation == 1 || [90,270].contains((rotation % 360 + 360) % 360)
        return Double(swap ? width : height) / Double(swap ? height : width) > ratio(minimum)
    }

    static func aliases(_ bv:String,_ aid:Int,_ storyID:Int) -> [String] {
        var result:[String] = []
        if aid > 0 { result.append("aid:\(aid)") }
        if !bv.isEmpty { result.append("bvid:\(bv)") }
        if storyID > 0 { result.append("id:\(storyID)") }
        return result
    }
    struct Entry:Sendable {
        let media:Media
        var storyID = 0
        var keys:[String] { StoryFeedPolicy.aliases(media.bv,media.aid,storyID) }
    }

    // A Story card id is not a video aid. Only HOME items use id as an aid fallback.
    struct Candidate:Sendable {
        let row:Wire
        let bv:String
        let aid,cid,storyID:Int
        init?(_ row:Wire,source:Source) {
            guard ["","av","vertical_av"].contains(row["goto"].text.trimmed),
                  !row["ad_info"].exists,!row["business_info"].exists,!row["is_ad"].yes,
                  row["card_type"].text != "cm" else { return nil }
            self.row = row
            let args = row["player_args"]
            let id = row["id"].actionCount.intValue ?? 0
            let videoID = row["bvid"].text.trimmed.or(args["bvid"].text.trimmed)
            bv = videoID
            let av = source == .story ? [args["aid"],row["param"]] : [row["aid"],row["id"]]
            aid = av.compactMap { $0.actionCount.intValue }.first { $0 > 0 } ?? 0
            cid = (source == .story ? args["cid"] : row["cid"]).actionCount.intValue ?? 0
            storyID = source == .story ? id : aid
            guard (videoID.isEmpty ? aid > 0 : Media(Wire(["bvid":videoID])) != nil) else { return nil }
        }
        var keys:[String] { StoryFeedPolicy.aliases(bv,aid,storyID) }
        func lookup(minimum:Double?) -> [String:String]? {
            if let minimum,StoryFeedPolicy.vertical(row["dimension"],minimum:minimum) == false { return nil }
            if bv.isEmpty { return ["aid":String(aid)] }
            guard let minimum,StoryFeedPolicy.vertical(row["dimension"],minimum:minimum) == nil else { return nil }
            return ["bvid":bv]
        }
        func resolve(detail:Wire? = nil,minimum:Double?) -> Entry? {
            var fields = row.valueMap ?? [:]
            if let detail {
                guard detail["redirect_url"].text.trimmed.isEmpty,let full = Media(detail),
                      bv.isEmpty || bv == full.bv,
                      aid == 0 || aid == full.aid else { return nil }
                fields["bvid"] = full.bv
            } else {
                guard !bv.isEmpty else { return nil }
                fields["bvid"] = bv
            }
            guard var item = Media(Wire(fields)) else { return nil }
            let shape = StoryFeedPolicy.vertical(row["dimension"],minimum:minimum ?? 1) ??
                detail.flatMap { StoryFeedPolicy.vertical($0["dimension"],minimum:minimum ?? 1) }
            if minimum != nil && shape != true { return nil }
            item.portrait = shape == true
            item.aid = aid
            item.cid = cid
            item.duration = max(0,item.duration)
            return Entry(media:item,storyID:storyID)
        }
    }

    struct Queue {
        private(set) var items:[Entry] = []
        private(set) var watched:[String] = []
        private(set) var seen = Set<String>()
        private var furthest = -1
        var cursor = Cursor()
        var minimum:Double?
        init(minimum:Double? = nil) { self.minimum = minimum }
        mutating func retain(_ videos:Set<String>,minimum:Double?,home:Bool) {
            let saved = items.filter { videos.contains($0.media.bv) }
            let previous = cursor
            let history = watched
            self = Queue(minimum:minimum)
            cursor = Cursor(source:home ? .home : .story,displayID:previous.displayID,homePage:previous.homePage)
            append(saved)
            watched = history
            seen.formUnion(history)
            furthest = items.count-1
        }
        @discardableResult mutating func append(_ entries:[Entry]) -> Bool {
            let count = items.count
            for entry in entries where seen.isDisjoint(with:entry.keys) {
                items.append(entry)
                seen.formUnion(entry.keys)
            }
            return items.count > count
        }
        mutating func visit(_ id:String) {
            guard let index = items.firstIndex(where:{ $0.media.id == id }) else { return }
            furthest = max(furthest,index)
            let keys = items[index].keys
            watched.removeAll { keys.contains($0) }
            watched.append(contentsOf:keys)
            if watched.count > 900 { watched.removeFirst(watched.count - 900) }
        }
        func unread(minimum:Double?) -> Queue {
            var result = Queue(minimum:minimum)
            result.cursor = cursor
            result.watched = watched
            result.seen = Set(watched)
            if minimum == nil || (self.minimum ?? 0) >= (minimum ?? 0) {
                result.append(Array(items.dropFirst(furthest + 1).prefix(60)))
            }
            return result
        }
    }

    // Process-local only. A newer owner of the same feed supersedes the previous lease.
    struct Store {
        private var owner:HistoryScope?
        private var lease = UUID()
        private var saved:(queue:Queue,time:TimeInterval)?
        mutating func claim(scope:HistoryScope,minimum:Double?,now:TimeInterval) -> (UUID,Queue) {
            let previous = saved
            let matches = owner == scope
            owner = scope
            lease = UUID()
            saved = nil
            if matches,let previous,(0...1800).contains(now - previous.time) {
                return (lease,previous.queue.unread(minimum:minimum))
            }
            return (lease,Queue(minimum:minimum))
        }
        mutating func save(_ queue:Queue,lease:UUID,now:TimeInterval) {
            guard self.lease == lease else { return }
            saved = (queue.unread(minimum:queue.minimum),now)
        }
    }
    struct Page:Sendable {
        let rawEmpty:Bool
        let entries:[Entry]
    }
    struct StoryUnavailable:Error {}

    static func unavailable(_ error:Error) -> Bool {
        guard !denied(error) else { return false }
        if let failure = error as? Failure {
            return failure.code == 404 || (500...599).contains(failure.code)
        }
        guard let url = error as? URLError else { return false }
        return [.timedOut,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed,.networkConnectionLost].contains(url.code)
    }
    static func denied(_ error:Error) -> Bool {
        if error is CancellationError { return true }
        let code = (error as? Failure)?.code ?? (error as NSError).code
        return [NSURLErrorCancelled,NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication,
                401,403,412,429,451,-101,-102,-104,-352,-403,-412,-10403].contains(code)
    }
}

extension Service {
    func storyPage(_ cursor:StoryFeedPolicy.Cursor,scope:HistoryScope,seed:String,
                   minimum:Double?,seen:Set<String>,aid:Int = 0) async throws -> StoryFeedPolicy.Page {
        let story = cursor.source == .story
        let response:Wire
        do {
            let fields = cursor.fields(seed:seed,aid:aid)
            if story { response = try await scopedStory(fields,scope:scope) }
            else { response = try await scopedRequest(.getRecommendParams,fields,scope:scope,signed:true) }
        } catch let error where story && StoryFeedPolicy.unavailable(error) {
            // Only failure of the Story endpoint may select HOME. If a detail request fails
            // later, keep the original page for retry instead of discarding the entire batch.
            throw StoryFeedPolicy.StoryUnavailable()
        }
        let raw = response[story ? "items" : "item"].list
        return try await portraitEntries(raw,source:cursor.source,scope:scope,minimum:minimum,seen:seen)
    }
    func portraitEntries(_ raw:[Wire],source:StoryFeedPolicy.Source,scope:HistoryScope,
                         minimum:Double?,seen:Set<String>) async throws -> StoryFeedPolicy.Page {
        let candidates = raw.compactMap { StoryFeedPolicy.Candidate($0,source:source) }
            .filter { seen.isDisjoint(with:$0.keys) }
        var entries:[StoryFeedPolicy.Entry] = []
        // StoryFeedPolicy uses groups of eight. Preserve input order even if detail replies race.
        for start in stride(from:0,to:candidates.count,by:8) {
            try Task.checkCancellation()
            let batch = candidates[start..<min(start + 8,candidates.count)]
            let ordered = try await withThrowingTaskGroup(of:(Int,StoryFeedPolicy.Entry?).self) { group in
                for (index,candidate) in batch.enumerated() {
                    group.addTask {
                        var detail:Wire?
                        if let fields = candidate.lookup(minimum:minimum) {
                            do { detail = try await self.scopedRequest(.getVideoInfo,fields,scope:scope) }
                            catch let error as Failure where [404,-404].contains(error.code) { return (index,nil) }
                        }
                        return (index,candidate.resolve(detail:detail,minimum:minimum))
                    }
                }
                var result = [StoryFeedPolicy.Entry?](repeating:nil,count:batch.count)
                for try await (index,item) in group { result[index] = item }
                return result.compactMap { $0 }
            }
            entries.append(contentsOf:ordered)
        }
        try Task.checkCancellation()
        return StoryFeedPolicy.Page(rawEmpty:raw.isEmpty,entries:entries)
    }
}
