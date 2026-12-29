// GPL-3.0 · VideoRepository, VideoCatalogRepository, WatchLaterRepository,
// SearchRepository, HistoryRepository, BangumiRepository and LiveRepository.
import Foundation

struct Update: Identifiable, Sendable {
    let id: String
    let name: String
    let avatar: String
    let text: String
    let image: String
    let date: Int
    let video: Media?
    let raw: Wire
    var mid: Int { raw["modules"]["module_author"]["mid"].int }
    var subject: Subject { Subject(dynamic: raw) }
    var topic: Wire { raw["modules"]["module_dynamic"]["topic"] }
    var stat: Wire { raw["modules"]["module_stat"] }
    // DynamicAdditional.vote holds the poll; older link cards keep it under major.vote.
    var voteSummary: (id: Int, title: String)? {
        let module = raw["modules"]["module_dynamic"]
        let row = module["additional"]["vote"].exists ? module["additional"]["vote"] : module["major"]["vote"]
        let id = row["vote_id"].int
        return id > 0 ? (id, row["title"].text) : nil
    }
    var images: [String] {
        pictures.map(\.url)
    }
    // resolveDynamicEditDraft: draw items carry no size, opus pics do; dedupe by url.
    var pictures: [DynamicPicture] {
        let major = raw["modules"]["module_dynamic"]["major"]
        var rows = [DynamicPicture]()
        for item in major["draw"]["items"].list {
            let url = item.first("src","url")
            guard !url.isEmpty else { continue }
            rows.append(DynamicPicture(url:url,width:item["width"].int,height:item["height"].int,size:0))
        }
        for item in major["opus"]["pics"].list {
            let url = item.first("url","src")
            guard !url.isEmpty else { continue }
            rows.append(DynamicPicture(url:url,width:item["width"].int,height:item["height"].int,
                                       size:item["size"].real))
        }
        var seen = Set<String>()
        return rows.filter { seen.insert($0.url).inserted }
    }
    init?(_ raw: Wire) {
        self.raw = raw
        let author = raw["modules"]["module_author"]
        let body = raw["modules"]["module_dynamic"]
        let major = body["major"]
        id = raw["id_str"].text
        name = author["name"].text
        avatar = author["face"].text
        date = author["pub_ts"].int
        let title = major["opus"]["title"].text.or(major["article"]["title"].text)
        let summary = body["desc"]["text"].text.or(major["opus"]["summary"]["text"].text).or(major["article"]["desc"].text)
        text = [title, summary].filter { !$0.isEmpty }.joined(separator: "\n")
        image = (major["opus"]["pics"].list.first?["url"].text ?? "").or(major["draw"]["items"].list.first?["src"].text ?? "")
        if var item = Media(major["archive"]) {
            item.name = name
            item.avatar = avatar
            item.date = date
            video = item
        } else { video = nil }
        if id.isEmpty || (text.isEmpty && image.isEmpty && video == nil && !raw["orig"].exists) { return nil }
    }
}

struct CollectionFolder: Identifiable {
    let id: Int
    let name: String
    let count: Int
    var season = false
    var intro = ""
    var cover = ""
    var hidden = false
}

extension Service {
    func channel(_ section: HomeSection, index: Int) async throws -> [Media] {
        let page = String(index + 1)
        switch section {
        case .recommend:
            var query = Pai.desktop
            query["fresh_idx"] = String(index)
            query["fresh_type"] = index == 0 ? "0" : "4"
            let response = try await request(.getRecommendParams, query, signed: true)
            return response["item"].list.filter { ["","av"].contains($0["goto"].text) }.compactMap { Media($0) }
        case .follow:
            return try await updates(videoOnly: true).compactMap(\.video)
        case .popular:
            return try await request(.getPopularVideos, ["ps":"20","pn":page])["list"].list.compactMap { Media($0) }
        case .game, .knowledge, .tech:
            let rid = section == .game ? "4" : (section == .knowledge ? "36" : "188")
            let data = try await request(.getRegionVideos, ["rid":rid,"pn":page,"ps":"30"])
            let rows = data["archives"].list.compactMap { Media($0) }
            if rows.isEmpty && index == 0 {
                return try await request(.getRankingVideos, ["rid":rid,"type":"all"])["list"].list.compactMap { Media($0) }
            }
            return rows
        case .live:
            if index == 0, let recommended = try? await request(.getLiveRecommendList, ["platform":"web","web_location":"333.1007"]) {
                let entries = recommended["recommend_room_list"].list.compactMap { Media($0, kind: .live) }
                if !entries.isEmpty { return entries }
            }
            let rooms = try await request(.getLiveList, ["parent_area_id":"0","area_id":"0","page":page,"page_size":"30","sort_type":"online"])
            return rooms["list"].list.compactMap { Media($0, kind: .live) }
        case .anime:
            let data = try await request(.getBangumiIndex, [
                "season_type":"1", "st":"1", "page":page, "pagesize":"20", "order":"3",
                "season_version":"-1", "spoken_language_type":"-1", "area":"-1", "is_finish":"-1",
                "copyright":"-1", "season_status":"-1", "season_month":"-1","sort":"0","type":"1"
            ])
            return data["list"].list.compactMap { Media($0, kind: .season) }
        }
    }

    func updates(videoOnly: Bool = false) async throws -> [Update] {
        let data = try await request(.getDynamicFeed, [
            "type": videoOnly ? "video" : "all", "offset":"", "features":Pai.features, "timezone_offset":"-480","platform":"web"
        ])
        return data["items"].list.compactMap(Update.init)
    }

    func search(_ text: String, kind: SearchKind, order: String, page: Int, duration: Int = 0, region: Int = 0,
                begin: Int = 0, end: Int = 0) async throws -> [Media] {
        var fields = ["keyword":text, "search_type":kind.rawValue,"page":"\(page)","page_size":"30"]
        if kind == .video {
            fields["order"] = order
            if (1...4).contains(duration) { fields["duration"] = String(duration) }
            if region > 0 { fields["tids"] = String(region) }
            if begin > 0 { fields["pubtime_begin_s"] = String(begin) }
            if end > 0 { fields["pubtime_end_s"] = String(end) }
        }
        let root = try await request(.search, fields, signed: true)
        let list = root["result"]
        let rows = list["live_room"].exists ? list["live_room"].list : list.list
        return rows.compactMap { Media($0, kind: kind.kind) }
    }

    func entries(for parent: Media, page: Int = 1) async throws -> [Media] {
        if parent.kind == .user {
            let data = try await request(.getSpaceVideos, ["mid":"\(parent.mid)","pn":"\(page)","ps":"30","order":"pubdate"], signed: true)
            return data["list"]["vlist"].list.compactMap { row in
                guard var item = Media(row) else { return nil }
                item.duration = Format.seconds(row["length"].text)
                return item
            }
        }
        throw Failure("该条目不是用户投稿列表")
    }

    // BangumiRepository: the main response owns the metadata and progress.
    // A missing section array is different from an explicit empty one.
    func seasonCatalog(_ parent:Media, scope:HistoryScope) async throws -> SeasonCatalog {
        guard parent.kind == .season,parent.season > 0 else { throw Failure("番剧编号无效") }
        let fields = ["season_id":String(parent.season)]
        let detail = try await seasonRequest(.getSeasonDetail,fields,scope:scope)
        try Task.checkCancellation()
        guard SeasonCatalog.matches(detail,parent:parent) else { throw Failure("详情与当前番剧不符，请重试") }
        var extra = Wire()
        var incomplete = false
        if SeasonCatalog.needsSupplement(detail) {
            do {
                let response = try await seasonRequest(.getSeasonSections,fields,scope:scope)
                if SeasonCatalog.matches(response,parent:parent) { extra = response }
                else { incomplete = true }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                incomplete = true
            }
        }
        try Task.checkCancellation()
        return SeasonCatalog(parent:parent,detail:detail,extra:extra,incomplete:incomplete)
    }

    func history() async throws -> [Media] {
        let data = try await request(.getHistoryList, ["ps":"30","type":"archive"])
        return data["list"].list.compactMap { Media($0) }.distinct()
    }
    func folders(mid: Int) async throws -> [CollectionFolder] {
        let data = try await request(.getFavFolders, ["up_mid":"\(mid)"])
        return data["list"].list.map { CollectionFolder(id: $0["id"].int, name: $0["title"].text, count: $0["media_count"].int, intro:$0["intro"].text,cover:$0["cover"].text,hidden:($0["attr"].int & 1) != 0) }
    }
    func favorites(id: Int, page: Int, season: Bool = false) async throws -> [Media] {
        if season {
            let data = try await request(.getFavoriteSeasonList,["season_id":String(id),"pn":String(page),"ps":"20"])
            return data["medias"].list.compactMap { Media($0) }
        }
        let data = try await request(.getFavoriteList, ["media_id":"\(id)", "pn":"\(page)", "ps":"20","type":"0","order":"mtime"])
        return data["medias"].list.compactMap { Media($0) }
    }
    func later() async throws -> [Media] {
        try await request(.getWatchLaterList)["list"].list.compactMap { Media($0) }.distinct()
    }
    func setLater(_ item: Media, add: Bool, owner:Int) async throws {
        var aid = item.aid
        if aid <= 0 { aid = try await videoDetail(item.bv).media.aid }
        guard aid > 0 else { throw Failure("视频编号不可用") }
        _ = try await owned(add ? .addToWatchLater : .deleteFromWatchLater, ["aid":"\(aid)"],user:owner)
    }
    func related(_ bv:String,scope:HistoryScope) async throws -> [Media] {
        let data = try await scopedRequest(.getRelatedVideos,["bvid":bv],scope:scope)
        guard data.isList else { throw Failure("相关推荐响应格式错误") }
        return RelatedVideoPolicy.dedupe(data.list.compactMap { Media($0) }.filter { $0.bv != bv })
    }
}

struct SeasonSection: Identifiable, Equatable, Sendable {
    let id:Int
    let title:String
    let items:[Media]
    var playlist:[Media] { items.filter { $0.episode > 0 && $0.cid > 0 && $0.episodeRestriction == nil } }

    private enum Identity:Hashable {
        case id(Int), cid(Int), bv(String), title(String,String), section(Int,String)
        static func episode(_ row:Wire) -> Self {
            if let id = Int(row.first("id","ep_id")),id > 0 { return .id(id) }
            if row["cid"].int > 0 { return .cid(row["cid"].int) }
            if !row["bvid"].text.trimmed.isEmpty { return .bv(row["bvid"].text) }
            return .title(row["title"].text,row["long_title"].text)
        }
        static func group(_ row:Wire) -> Self {
            if row["id"].int > 0 { return .id(row["id"].int) }
            return .section(row["type"].int,row["title"].text.trimmed)
        }
    }

    static func read(_ data:Wire, parent:Media, extra:Wire = Wire()) -> [SeasonSection] {
        guard SeasonCatalog.matches(data,parent:parent) else { return [] }
        let supplement = SeasonCatalog.matches(extra,parent:parent) ? extra : Wire()
        func media(_ rows:[Wire]) -> [Media] {
            var seen = Set<Identity>()
            return rows.compactMap { row -> Media? in
                guard let item = Media(episodeRow:row,parent:parent,detail:data),
                      seen.insert(.episode(row)).inserted else { return nil }
                return item
            }
        }
        let main = media(data["episodes"].list + supplement["main_section"]["episodes"].list)
        var sections:[SeasonSection] = []
        if !main.isEmpty { sections.append(.init(id:0,title:"正片",items:main)) }
        // Append in wire order and only fill blanks from the supplementary response.
        var groups:[(id:Int,title:String,rows:[Wire])] = []
        var indices:[Identity:Int] = [:]
        for row in data["section"].list + supplement["section"].list {
            let key = Identity.group(row)
            let title = row["title"].text.plain
            if let i = indices[key] {
                if groups[i].title.isEmpty { groups[i].title = title }
                groups[i].rows += row["episodes"].list
            } else {
                indices[key] = groups.count
                let id = row["id"].int > 0 ? row["id"].int : -(groups.count+1)
                groups.append((id,title,row["episodes"].list))
            }
        }
        for (index,group) in groups.enumerated() {
            let items = media(group.rows)
            if !items.isEmpty {
                sections.append(.init(id:group.id,title:group.title.or("扩展内容 \(index + 1)"),items:items))
            }
        }
        return sections
    }
}

// BangumiResumePolicy / BangumiSeasonActionPolicy. Only the tiny playback
// identity crosses the detail/player boundary, not the response or the account.
struct SeasonPlayback:Equatable,Sendable {
    let season:Int
    let episode:Int
    init?(_ item:Media) {
        guard item.kind == .video,item.season > 0,item.episode > 0,item.cid > 0,
              item.episodeRestriction == nil else { return nil }
        season = item.season
        episode = item.episode
    }
}

struct SeasonCatalog:Sendable {
    let parent:Media
    let data:Wire
    let sections:[SeasonSection]
    let incomplete:Bool
    let seasons:[Media]
    let metadata:[String]
    let restrictions:[String]
    var canReview:Bool { data["media_id"].int > 0 && Self.permits(data["rights"],"allow_review") }

    static func needsSupplement(_ detail:Wire) -> Bool {
        detail["episodes"].list.isEmpty || !detail["section"].exists
    }
    static func matches(_ detail:Wire,parent:Media) -> Bool {
        parent.kind == .season && parent.season > 0 && detail.valueMap != nil &&
            (detail["season_id"].int <= 0 || detail["season_id"].int == parent.season)
    }
    private static func permits(_ rights:Wire,_ field:String) -> Bool {
        !rights[field].exists || rights[field].int != 0
    }
    private static func unique(_ values:[String]) -> [String] {
        var seen = Set<String>()
        return values.map(\.plain).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    init(parent:Media,detail:Wire,extra:Wire = Wire(),incomplete:Bool = false) {
        let info = Self.matches(detail,parent:parent) ? detail : Wire()
        data = info
        self.incomplete = incomplete
        var season = parent
        season.title = info["title"].text.plain.or(parent.title)
        season.cover = info["cover"].text.or(parent.cover)
        self.parent = season
        sections = SeasonSection.read(info,parent:season,extra:extra)
        seasons = info["seasons"].list.compactMap { row -> Media? in
            guard var next = Media(row,kind:.season) else { return nil }
            next.title = row.first("season_title","title").plain.or("季度 \(next.season)")
            return next
        }.distinct()
        var tags = [info["season_type_name"].text,info["publish"].first("pub_time_show","pub_time")]
        tags += info["areas"].list.map { $0["name"].text.plain }.filter { !$0.isEmpty }.prefix(2)
        tags += info["styles"].list.map { $0.text.plain }.filter { !$0.isEmpty }.prefix(3)
        tags.append(info["new_ep"]["desc"].text)
        metadata = Self.unique(tags)
        let rights = info["rights"]
        var labels:[String] = []
        if rights["is_preview"].yes { labels.append("试看") }
        if rights["area_limit"].yes { labels.append("地区受限") }
        if !Self.permits(rights,"allow_download") { labels.append("不可下载") }
        if !Self.permits(rights,"allow_review") { labels.append("暂不可点评") }
        if !Self.permits(rights,"allow_dm") { labels.append("无弹幕") }
        let payment = info["payment"]
        if !payment["tip"].text.trimmed.isEmpty { labels.append(payment["tip"].text) }
        else if !payment["price"].text.trimmed.isEmpty { labels.append("付费 " + payment["price"].text) }
        else if !payment["vip_price"].text.trimmed.isEmpty { labels.append("大会员 " + payment["vip_price"].text) }
        else { labels.append(payment.first("promotion","vip_promotion")) }
        if info["user_status"]["vip"].yes { labels.append("大会员") }
        restrictions = Self.unique(labels)
    }

    func group(for episode:Int) -> SeasonSection? {
        guard episode > 0 else { return nil }
        return sections.first { group in group.items.contains { $0.episode == episode } }
    }
    func current(playing:SeasonPlayback?,local:[Media],remember:Bool,cloud:Bool) -> Media? {
        let all = sections.flatMap(\.items)
        if let playing,playing.season == parent.season,
           let item = all.first(where:{ $0.episode == playing.episode }) { return item }
        if parent.episode > 0,let item = all.first(where:{ $0.episode == parent.episode }) { return item }
        if remember {
            if let saved = local.first(where:{ entry in
                entry.season == parent.season && entry.episode > 0 && all.contains { $0.key == entry.key }
            }),let item = all.first(where:{ $0.key == saved.key }) { return item }
            let last = data["user_status"]["progress"]["last_ep_id"].int
            if cloud,last > 0,let item = all.first(where:{ $0.episode == last }) { return item }
        }
        return all.first
    }

    // Cloud last_time is in seconds. Never apply it to another explicitly
    // selected episode, a different history account, or after a local replay.
    func resume(_ item:Media,local:[Media],remember:Bool,cloud:Bool) -> Int {
        guard remember,item.season == parent.season,item.episode > 0,item.episodeRestriction == nil else { return 0 }
        let progress = data["user_status"]["progress"]
        let seconds:Int
        if let record = local.first(where:{ $0.key == item.key && $0.season == item.season }) {
            seconds = record.progress
        } else if cloud,progress["last_ep_id"].int == item.episode {
            seconds = progress["last_time"].int
        } else { return 0 }
        return PlayerRestart.position(Double(max(0,seconds)),duration:Double(item.duration)) ?? 0
    }
}

// SharedContentRepository.detail and VideoLoadPolicy. Only unselected metadata is cached.
struct VideoMetadata: Sendable {
    let media: Media
    let parts: [Part]
    let guide:EpisodeGuide
    init(_ data:Wire, expected:String) throws {
        guard data["redirect_url"].text.trimmed.isEmpty else { throw Failure("该内容请在番剧详情页打开") }
        guard var item = Media(data), item.bv == expected else { throw Failure("视频信息不可用") }
        if data["stat"].valueMap != nil { item.actionStats = VideoActionStats(data["stat"]) }
        // Never assume a feed item or an old cache authorizes media export.
        item.clipAllowed = PlayerClipPermission.permits(data["rights"]) ? true : nil
        var seen = Set<Int>()
        let pages = data["pages"].list.compactMap { page -> Part? in
            let cid = page["cid"].int
            guard cid > 0, seen.insert(cid).inserted else { return nil }
            let number = page["page"].int > 0 ? page["page"].int : seen.count
            let label = page["part"].text.trimmed.or("第\(number)P")
            return Part(id:cid,title:"P\(number)  \(label)",duration:max(0,page["duration"].int),
                        number:number,cover:page["first_frame"].text)
        }
        guard item.cid > 0 || !pages.isEmpty else { throw Failure("分集编号不可用",playback:.missingCID) }
        media = item
        parts = pages
        guide = EpisodeGuide(data,media:item,parts:pages)
    }

    // VideoDetailSessionPolicy. Only playback may repair an obsolete season
    // CID. A download or a switch from a saved file must keep its exact part.
    func playbackSelection(_ request:Media,requireExact:Bool) throws -> (item:Media,obsolete:Media?) {
        guard !request.bv.trimmed.isEmpty,request.bv == media.bv,request.episode == 0,
              request.kind == .video else { throw Failure("视频信息不匹配") }
        let resolved = resolve(request)
        guard request.cid > 0 else { return (resolved,nil) }
        let offered = parts.contains { $0.id == request.cid }
        let changed = media.cid > 0 && media.cid != request.cid && !offered
        if changed && !requireExact && request.interactive != true && media.interactive != true {
            var replacement = media
            if let part = parts.first(where:{ $0.id == media.cid }),part.duration > 0 {
                replacement.duration = part.duration
            }
            replacement.progress = 0
            replacement.viewedAt = 0
            return (replacement,request)
        }
        guard resolved.cid == request.cid,!requireExact || !changed else {
            throw Failure("所选分 P 已不在当前列表，请重新选集")
        }
        return (resolved,nil)
    }

    func resolve(_ requested:Media) -> Media {
        var full = media
        if requested.cid > 0 && (parts.isEmpty || parts.contains(where:{ $0.id == requested.cid })) {
            full.cid = requested.cid
        } else if full.cid <= 0, let first = parts.first {
            full.cid = first.id
        }
        if let part = parts.first(where:{ $0.id == full.cid }), part.duration > 0 { full.duration = part.duration }
        if requested.cid <= 0 || requested.cid == full.cid {
            full.progress = requested.progress
            full.viewedAt = requested.viewedAt
        }
        return full
    }
}

struct VideoDetailCache {
    private var entries:[String:(time:TimeInterval, value:VideoMetadata)] = [:]
    func cached(_ bv:String, now:TimeInterval = ProcessInfo.processInfo.systemUptime) -> VideoMetadata? {
        guard let entry = entries[bv], now >= entry.time, now - entry.time < 120 else { return nil }
        return entry.value
    }
    mutating func insert(_ item:VideoMetadata, now:TimeInterval = ProcessInfo.processInfo.systemUptime) {
        entries[item.media.bv] = (now,item)
        if entries.count > 48, let oldest = entries.min(by:{ $0.value.time < $1.value.time }) {
            entries[oldest.key] = nil
        }
    }
}

// CdnUrlClassifier. Keep the platform-provided fallback URLs intact.
enum MediaRoute {
    static func isPeer(_ url:URL) -> Bool {
        guard let raw = url.host?.lowercased() else { return true }
        let host = raw.trimmingCharacters(in:CharacterSet(charactersIn:"."))
        if host.contains("mcdn") || host.contains("pcdn") || host.contains("gotcha") { return true }
        if ["szbdyd.com","mountaintoys.cn","qrstuvwxyzab.com","zhenidc.cn"].contains(where:{ host == $0 || host.hasSuffix("."+$0) }) { return true }
        if host.range(of:#"^\d{1,3}(\.\d{1,3}){3}$"#,options:.regularExpression) != nil { return true }
        if url.query?.split(separator:"&").contains("os=mcdn") == true { return true }
        return url.port.map { $0 != 80 && $0 != 443 } ?? false
    }
    static func ordered(_ urls:[URL]) -> [URL] {
        var regular:[URL] = [], others:[URL] = []
        for url in urls {
            if isPeer(url) { others.append(url) } else { regular.append(url) }
        }
        return regular + others
    }
}

extension Service {
    // VideoRepository.getInitialPlayback includes the same audioLang on
    // every WBI read. Language changes never fall through to legacy HTML5
    // playback, which could silently install the original sound.
    func voiceTracks(for item:Media,quality:Int,language:String,scope:HistoryScope,
                     revision:Int,preference:TrackPreference,allCodecs:Bool = false) async throws -> Streams {
        guard revision == playbackRevision else { throw CancellationError() }
        guard let fields = AdaptiveVideoPolicy.VoiceDirectory.fields(for:item,quality:quality,language:language)
        else { throw AdaptiveVideoPolicy.MissingVoice() }
        let data = try await scopedRequest(.getPlayUrl,fields,scope:scope,signed:true)
        guard revision == playbackRevision else { throw CancellationError() }
        try Streams.requireAccess(data)
        guard AdaptiveVideoPolicy.VoiceDirectory.matches(data,item:item,language:language) else {
            throw AdaptiveVideoPolicy.MissingVoice()
        }
        let result = try Streams(data,preference:preference,
                                 available:allCodecs ? Set(VideoCodec.allCases) : VideoCodec.available,
                                 requestedLanguage:language)
        guard result.isDash,result.language == language else { throw AdaptiveVideoPolicy.MissingVoice() }
        return result
    }

    func voiceDirectory(for item:Media,target:Int,language:String,scope:HistoryScope,
                        revision:Int,preference:TrackPreference,allowed:Set<VideoCodec>,
                        vivid:Bool) async throws -> AdaptiveVideoPolicy.VoiceDirectory {
        let initial:Streams
        if target == 129,vivid {
            // Only an existing, authorized Vivid selection uses the HD
            // endpoint. The discovery value 129 alone is not an opt-in.
            initial = try await fetchVideoTier(item,quality:129,language:language,scope:scope,
                                               revision:revision,preference:preference)
        } else {
            initial = try await voiceTracks(for:item,quality:Streams.initialQuality(target),language:language,
                                             scope:scope,revision:revision,preference:preference,allCodecs:true)
        }
        guard !initial.sounds.isEmpty else { throw AdaptiveVideoPolicy.MissingVoice() }
        let supplement:@Sendable (Int) async throws -> Streams = { tier in
            try await self.voiceTracks(for:item,quality:tier,language:language,scope:scope,
                                       revision:revision,preference:preference)
        }
        let resolved:Streams?
        var background:Int?
        if initial.compatible(with:allowed) == nil {
            resolved = try await initial.resolvingCodec(allowed,fetch:supplement)
        } else {
            switch initial.supplement(target:target) {
            case .beforeStart(let tier):
                let merged = try await initial.enriched(at:tier,fetch:supplement)
                resolved = merged.compatible(with:allowed)
            case .background(let tier):
                background = tier
                resolved = initial.compatible(with:allowed)
            case .none:
                resolved = initial.compatible(with:allowed)
            }
        }
        try Task.checkCancellation()
        guard revision == playbackRevision else { throw CancellationError() }
        guard let resolved else { throw Failure("所选配音没有设备可用的视频编码，已保留原音轨") }
        return .init(streams:resolved,backgroundTier:background)
    }

    // The supplement is one signed request. Never try a legacy source or
    // reuse another account's response when the server refuses a tier.
    func supplement(for media:Media,quality:Int,revision:Int,preference:TrackPreference) async throws -> Streams {
        try Task.checkCancellation()
        guard media.episode == 0,media.cid > 0,media.bv.hasPrefix("BV"),quality > 0,
              revision == playbackRevision else { throw CancellationError() }
        let fields = ["bvid":media.bv,"cid":String(media.cid),"qn":String(quality),
                      "fnver":"0","fnval":"4048","fourk":"1","voice_balance":"1"]
        let response = try await request(.getPlayUrl,fields,signed:true)
        try Task.checkCancellation()
        guard revision == playbackRevision else { throw CancellationError() }
        return try Streams(response,preference:preference)
    }
    func streams(for media:Media,quality:Int,language:String = "",preference:TrackPreference = .saved(),
                 discovering:Bool = false) async throws -> Streams {
        var params = ["cid":String(media.cid),"qn":String(quality),"fnver":"0","fnval":"4048","fourk":"1"]
        if let reason = media.episodeRestriction { throw Failure(reason) }
        if media.episode > 0 {
            guard media.cid > 0 else { throw Failure("缺少分集编号") }
            params["ep_id"] = String(media.episode)
            params["fnval"] = "12240"
            let primary = try await request(.getBangumiPlayUrl, params)
            try Streams.requireAccess(primary)
            if let playable = try? Streams(primary,preference:preference) { return playable }
            return try await Streams(request(.getBangumiPlayUrlLegacy,params),preference:preference)
        }
        params["bvid"] = media.bv
        params["voice_balance"] = "1"
        if !language.isEmpty {
            guard Translation.valid(language) else { throw Failure("音轨语言无效") }
            params["cur_language"] = language
        }
        let primary = try await request(.getPlayUrl,params,signed:true)
        try Streams.requireAccess(primary)
        if !language.isEmpty {
            let translated = try Streams(primary,preference:preference,requestedLanguage:language)
            guard translated.language == language, !translated.sounds.isEmpty else { throw AdaptiveVideoPolicy.MissingVoice() }
            return translated
        }
        if let playable = try? Streams(primary,preference:preference) { return playable }
        // A response containing only unsupported formats still carries
        // the lower-tier directory and the original audio.
        if discovering,quality > 32,
           let unfiltered = try? Streams(primary,preference:preference,available:Set(VideoCodec.allCases)) {
            let revision = playbackRevision
            let playable = try await unfiltered.resolvingCodec(VideoCodec.available) { missing in
                try await self.supplement(for:media,quality:missing,revision:revision,preference:preference)
            }
            guard revision == playbackRevision,!Task.isCancelled else { throw CancellationError() }
            if let playable { return playable }
        }
        params["platform"] = "html5"
        params["fnval"] = "16"
        params["high_quality"] = "1"
        return try await Streams(request(.getPlayUrlLegacy,params),preference:preference)
    }

    func livePlayback(room:Int,quality:Int = Live.defaultQuality(video:80)) async throws -> LiveResolved {
        let data = try await request(.getLivePlayUrl, [
            "room_id":"\(room)","protocol":"0,1","format":"0,1,2","codec":"0,1","platform":"web","qn":"\(quality)","ptype":"8"
        ])
        guard let resolved = Live.read(data,requestedQn:quality) else { throw Failure("该直播间未提供可用的播放地址") }
        return resolved
    }
    // The candidate list keeps protocol, format and codec order so the room can
    // switch lines and quality without another signed request.
    func liveURL(room: Int) async throws -> URL {
        let resolved = try await livePlayback(room:room)
        guard let path = resolved.hlsURL,let url = path.secureURL else {
            throw Failure("该直播间未提供 HLS 播放地址")
        }
        return url
    }

    // LiveRepository vote panel and history: both endpoints return data.vote_info
    // or data.history; LiveVoteRules applies the same optional-field rules as upstream.
    func liveVotePanel(room:Int) async throws -> LiveVoteInfo? {
        LiveVoteRules.panel(try await request(.getLiveVotePanel, ["room_id":String(room)]))
    }
    func liveVoteHistory(room:Int) async throws -> [LiveVoteInfo] {
        LiveVoteRules.history(try await request(.getLiveVoteHistory, ["room_id":String(room)]))
    }
    func liveVoteSnapshot(room:Int) async throws -> LiveVoteSnapshot {
        let current = try await liveVotePanel(room:room)
        let history = try await liveVoteHistory(room:room)
        return LiveVoteSnapshot(current:current,history:history)
    }

    // VideoNoteRepository: parameters come from the pinned ApiClient. Responses stay
    // Wire so the note screen can read whichever fields it needs; the playback page
    // still writes local notes, so no user path reaches these yet.
    func videoNoteForbid(aid:Int) async throws -> Bool {
        VideoNote.forbid(try await request(.getVideoNoteForbidState,["aid":String(aid)]))
    }
    func videoNoteArchive(aid:Int,csrf:String) async throws -> Wire {
        try await request(.getPrivateVideoNoteIds,["oid":String(aid),"oid_type":"0","csrf":csrf])
    }
    func videoNoteInfo(aid:Int,noteID:String) async throws -> Wire {
        try await request(.getPrivateVideoNoteInfo,["oid":String(aid),"oid_type":"0","note_id":noteID])
    }
    func publicVideoNotes(aid:Int,page:Int) async throws -> Wire {
        try await request(.getPublicVideoNoteList,["oid":String(aid),"oid_type":"0","ps":"10","pn":String(max(1,page))])
    }
    func publicVideoNote(cvid:Int) async throws -> Wire {
        try await request(.getPublicVideoNoteInfo,["cvid":String(cvid)])
    }
    func saveVideoNote(_ payload:VideoNotePayload,csrf:String) async throws -> String {
        guard payload.valid else { throw Failure("笔记内容为空") }
        let data = try await request(.saveVideoNote,Dictionary(payload.fields(csrf:csrf),uniquingKeysWith:{ $1 }))
        let code = data["code"].int
        if code != 0 { throw VideoNoteError.classify(code:code,message:data["message"].text) }
        let saved = data["data"]["note_id"].text
        return saved.isEmpty ? (payload.noteID ?? "") : saved
    }
    func deleteVideoNote(aid:Int,noteID:String,csrf:String) async throws {
        let data = try await request(.deleteVideoNote,["oid":String(aid),"note_id":noteID,"csrf":csrf])
        let code = data["code"].int
        if code != 0 { throw VideoNoteError.classify(code:code,message:data["message"].text) }
    }

    // DynamicVoteRepository: the poll payload is resolved through the shared rules.
    // Submitting a vote needs a JSON body POST, which this client does not send yet.
    func dynamicVote(voteID:Int) async throws -> DynamicVote? {
        let data = try await request(.getVoteInfo,["vote_id":String(voteID)])
        let code = data["code"].int
        if code != 0 {
            let message = data["message"].text
            throw Failure(message.isEmpty ? "投票信息加载失败" : message)
        }
        return DynamicVoteRules.payload(data["data"]).resolved
    }

    // submitVote posts the JSON body and returns the refreshed poll.
    func submitVote(_ request:DynamicVoteRequest) async throws -> DynamicVote {
        guard !request.csrf.trimmed.isEmpty else { throw Failure("请先登录",-101) }
        let data = try await requestJSON(.doVote,["csrf":request.csrf],body:request.body())
        guard let vote = DynamicVoteRules.payload(data["data"]).resolved else { throw Failure("投票结果为空") }
        return vote
    }

    // DynamicCreateRepository.edit: a text-only edit signs the same query WBI uses.
    func editDynamic(dynamicID:String,text:String,title:String,csrf:String,mid:Int,
                     pictures:[DynamicPicture] = [], topic:DynamicEditTopic? = nil,
                     option: DynamicEditOption? = nil,
                     voteID:Int = 0, voteTitle:String = "") async throws {
        guard !csrf.trimmed.isEmpty else { throw Failure("请先登录",-101) }
        let upload = DynamicEdit.uploadID(mid:mid,seconds:Int(Date.now.timeIntervalSince1970),
                                          random:Int.random(in:1000...9999))
        let body = try DynamicEdit.body(dynamicID:dynamicID,text:text,title:title,uploadID:upload,
                                        pictures:pictures,topic:topic,option:option,voteID:voteID,voteTitle:voteTitle)
        _ = try await requestJSON(.editFeedDynamic,DynamicEdit.query(csrf:csrf,uploadID:upload),
                                  body:body,signed:true)
    }

    func updateBangumiFollowStatus(seasonID:Int,status:Int,scope:HistoryScope) async throws {
        guard seasonID > 0,BangumiFollowStatus(rawValue: status) != nil else { throw Failure("追番状态无效") }
        _ = try await seasonRequest(.updateBangumiFollowStatus,
                                    ["season_id":String(seasonID),"status":String(status)],scope:scope)
    }
    func updateBangumiFollowStatusBatch(seasonIDs:[Int],status:Int) async throws {
        guard BangumiFollowStatus(rawValue: status) != nil else { throw Failure("追番状态无效") }
        let ids = seasonIDs.filter { $0 > 0 }
        guard !ids.isEmpty else { throw Failure("请选择番剧") }
        _ = try await request(.updateBangumiFollowStatusBatch,
                              ["season_id":ids.map(String.init).joined(separator:","),
                               "status":String(status),"csrf":csrf])
    }
    func followGroups() async throws -> [FollowGroup] {
        try FollowGroupOrder.items(try await request(.getSortableFollowGroups))
    }
    func updateFollowGroupOrder(_ ids:[Int],csrf:String) async throws {
        _ = try await request(.updateFollowGroupOrder,FollowGroupOrder.fields(ids,csrf:csrf))
    }

    // BangumiReviewRepository: short and long review pages plus the write actions.
    func bangumiReviews(mediaID:Int,type:BangumiReviewType,cursor:String,sort:Int) async throws -> BangumiReviewPage {
        let data = try await request(type.endpoint,["media_id":String(mediaID),"ps":"20",
            "sort":String(sort),"cursor":cursor,"web_location":"666.19"])
        return BangumiReviewRules.page(data["data"],cursor:cursor)
    }
    func postBangumiReview(mediaID:Int,score:Int,content:String,shareFeed:Bool,csrf:String) async throws {
        _ = try await request(.postBangumiShortReview,
            BangumiReviewRules.postFields(mediaID:mediaID,score:score,content:content,
                                          shareFeed:shareFeed,csrf:csrf))
    }
    func modifyBangumiReview(mediaID:Int,reviewID:Int,score:Int,content:String,csrf:String) async throws {
        _ = try await request(.modifyBangumiShortReview,
            BangumiReviewRules.modifyFields(mediaID:mediaID,reviewID:reviewID,score:score,
                                            content:content,csrf:csrf))
    }
    func deleteBangumiReview(mediaID:Int,reviewID:Int,csrf:String) async throws {
        _ = try await request(.deleteBangumiShortReview,
            BangumiReviewRules.deleteFields(mediaID:mediaID,reviewID:reviewID,csrf:csrf))
    }
    func reactBangumiReview(mediaID:Int,reviewID:Int,like:Bool,csrf:String) async throws {
        let endpoint = like ? Endpoint.likeBangumiReview : .dislikeBangumiReview
        _ = try await request(endpoint,
            BangumiReviewRules.likeFields(mediaID:mediaID,reviewID:reviewID,csrf:csrf))
    }

    // PersonalFavoriteRepository: four non-video favourite categories plus their
    // form-based removal. Article removal needs favoriteOpusAction and is not ported.
    func favoriteArticles(page:Int) async throws -> (items:[FavoriteCategoryItem],more:Bool) {
        FavoriteCategory.articles(try await request(.getFavoriteArticles,
            ["page_size":String(FavoriteSection.article.pageSize),"page":String(max(1,page))])["data"])
    }
    func favoriteNotes(page:Int,published:Bool,csrf:String) async throws -> (items:[FavoriteCategoryItem],more:Bool) {
        let endpoint = published ? Endpoint.getPublishedFavoriteNotes : .getFavoriteNotes
        let data = try await request(endpoint,["pn":String(max(1,page)),
            "ps":String(FavoriteSection.note.pageSize),"csrf":csrf])
        return FavoriteCategory.notes(data["data"],published:published)
    }
    func favoriteTopics(page:Int) async throws -> (items:[FavoriteCategoryItem],more:Bool) {
        FavoriteCategory.topics(try await request(.getFavoriteTopics,
            ["page_size":String(FavoriteSection.topic.pageSize),"page_num":String(max(1,page)),
             "web_location":"333.1387"])["data"])
    }
    func favoriteCourses(mid:Int,page:Int) async throws -> (items:[FavoriteCategoryItem],more:Bool) {
        FavoriteCategory.courses(try await request(.getFavoriteCourses,
            ["mid":String(mid),"ps":String(FavoriteSection.course.pageSize),
             "pn":String(max(1,page)),"web_location":"333.1387"])["data"])
    }
    func removeFavorite(_ item:FavoriteCategoryItem,csrf:String) async throws {
        guard !csrf.trimmed.isEmpty else { throw Failure("请先登录",-101) }
        switch item.section.removal {
        case .opus?:
            let body = try FavoriteCategory.opusBody(item.id,favorite:false)
            _ = try await requestJSON(.favoriteOpusAction,["csrf":csrf],body:body)
        case .form(let endpoint,let field)?:
            _ = try await request(endpoint,[field:String(item.id),"csrf":csrf])
        case nil:
            throw Failure("该分类暂不支持移除")
        }
    }

    // reportPrivateMessage posts the form the dialog builds; the endpoint lives on
    // api.vc.bilibili.com and needs the session csrf.
    func reportMessage(_ report:MessageReport,csrf:String) async throws {
        guard report.canSubmit else { throw Failure("请填写举报原因") }
        guard !csrf.trimmed.isEmpty else { throw Failure("请先登录",-101) }
        _ = try await request(.reportPrivateMessage,report.fields(csrf:csrf))
    }

    // createVote / updateVote share one body; the dialog validates before this call.
    func createVote(_ vote:DynamicCreateVote,csrf:String) async throws -> Int {
        guard vote.valid else { throw Failure("投票内容不完整") }
        guard !csrf.trimmed.isEmpty else { throw Failure("请先登录",-101) }
        let data = try await requestJSON(.createVote,["csrf":csrf],body:vote.body())
        return data["data"]["vote_id"].int
    }
    func updateVote(_ vote:DynamicCreateVote,csrf:String) async throws -> Int {
        guard vote.valid else { throw Failure("投票内容不完整") }
        guard !csrf.trimmed.isEmpty else { throw Failure("请先登录",-101) }
        let data = try await requestJSON(.updateVote,["csrf":csrf],body:vote.body())
        return data["data"]["vote_id"].int
    }

    func cacheDetails(for item:Media,duration:Int,wifi:Bool) async throws -> (tracks:[CaptionTrack],chapters:[Chapter]) {
        #if DEBUG && targetEnvironment(simulator)
        if SampleTransfer.enabled, item.key == SampleTransfer.sample.key {
            let chapters = Chapter.normalized([
                Wire(["from":0,"to":8,"content":"开场"]), Wire(["from":8,"to":20,"content":"中段"]),
                Wire(["from":20,"to":30,"content":"结尾"])
            ],duration:Double(duration))
            return (CaptionTrack.read([
                Wire(["id":1,"lan":"zh-Hans","lan_doc":"中文","subtitle_url":"https://i0.hdslb.com/subtitle/sample-zh.json"]),
                Wire(["id":2,"lan":"en-US","lan_doc":"English","subtitle_url":"https://i0.hdslb.com/subtitle/sample-en.json"])
            ]),chapters)
        }
        #endif
        let data = try await request(.getPlayerInfo,["bvid":item.bv,"cid":String(item.cid)],signed:true,wifi:wifi)
        let chapters = Chapter.normalized(data["view_points"].list,duration:Double(duration))
        return (CaptionTrack.read(data["subtitle"]["subtitles"].list),chapters)
    }

    // DanmakuRepository.getWebMask. No account cookies on CDN requests.
    func maskFile(_ source:OfficialMask.Source) async throws -> MaskReader {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        let client = URLSession(configuration:config,delegate:SameOrigin(),delegateQueue:nil)
        defer { client.invalidateAndCancel() }
        var request = URLRequest(url:source.url)
        request.setValue(Self.ua,forHTTPHeaderField:"User-Agent")
        request.setValue(Self.site,forHTTPHeaderField:"Referer")
        let (stream,response) = try await client.bytes(for:request)
        guard let http = response as? HTTPURLResponse,http.statusCode == 200,
              let url = http.url,url.host == source.url.host,OfficialMask.address(url.absoluteString) == url,
              response.expectedContentLength <= Int64(OfficialMask.limit) else { throw Failure("官方蒙版暂不可用") }
        var data = Data()
        for try await byte in stream {
            guard data.count < OfficialMask.limit else { throw Failure("官方蒙版文件过大") }
            if data.count % 8192 == 0 { try Task.checkCancellation() }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard let parsed = MaskReader(data,source:source) else { throw Failure("无法读取官方蒙版") }
        return parsed
    }

    func captionLines(_ track:CaptionTrack,wifi:Bool = false) async throws -> [Subtitle] {
        guard let url = track.url, CaptionTrack.trusted(url) else { throw Failure("字幕地址无效") }
        #if DEBUG && targetEnvironment(simulator)
        if SampleTransfer.enabled {
            let body = track.chinese ?
                #"{"body":[{"from":1,"to":28,"content":"上游样本 · 双语字幕测试","words":[{"word":"双语字幕","start":2,"end":22}]}]}"# :
                #"{"body":[{"from":1,"to":28,"content":"Bilingual subtitles"}]}"#
            return try CaptionDocument.decode(Data(body.utf8),name:"subtitle.json")
        }
        #endif
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.allowsCellularAccess = !wifi
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        let client = URLSession(configuration:config,delegate:SameOrigin(),delegateQueue:nil)
        defer { client.invalidateAndCancel() }
        var request = URLRequest(url:url)
        request.setValue(Self.ua,forHTTPHeaderField:"User-Agent")
        request.setValue(Self.site,forHTTPHeaderField:"Referer")
        let (file,response) = try await client.download(for:request)
        defer { try? FileManager.default.removeItem(at:file) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,let final = response.url,CaptionTrack.trusted(final) else {
            throw Failure("未能取得字幕文件")
        }
        guard http.statusCode == 200 else { throw CaptionCDNFailure(status:http.statusCode) }
        guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= CaptionDocument.limit else {
            throw Failure("未能取得字幕文件")
        }
        return try CaptionDocument.decode(Data(contentsOf:file),name:"subtitle.json")
    }
}
