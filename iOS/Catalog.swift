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
    var images: [String] {
        let major = raw["modules"]["module_dynamic"]["major"]
        let gallery = major["opus"]["pics"].list + major["draw"]["items"].list
        return gallery.map { $0.first("url","src") }.filter { !$0.isEmpty }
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

    func search(_ text: String, kind: SearchKind, order: String, page: Int, duration: Int = 0, region: Int = 0) async throws -> [Media] {
        var fields = ["keyword":text, "search_type":kind.rawValue,"page":"\(page)","page_size":"30"]
        if kind == .video {
            fields["order"] = order
            if (1...4).contains(duration) { fields["duration"] = String(duration) }
            if region > 0 { fields["tids"] = String(region) }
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
        let data = try await request(.getSeasonDetail, ["season_id":"\(parent.season)"])
        return data["episodes"].list.compactMap { row in
            guard var item = Media(row) else { return nil }
            item.episode = row["id"].int
            item.cuts = EpisodeCut.read(row["skip"])
            item.season = parent.season
            item.title = row.first("show_title","share_copy").or("第\(row["title"].text)集 " + row["long_title"].text)
            item.name = parent.title
            item.duration = row["duration"].int / 1000
            item.details = data["evaluate"].text
            return item
        }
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
    func related(_ bv: String) async throws -> [Media] {
        let data = try await request(.getRelatedVideos, ["bvid":bv])
        return data.list.compactMap { Media($0) }.filter { $0.bv != bv }.distinct()
    }
}

// SharedContentRepository.detail and VideoLoadPolicy. Only unselected metadata is cached.
struct VideoMetadata: Sendable {
    let media: Media
    let parts: [Part]
    init(_ data:Wire, expected:String) throws {
        guard data["redirect_url"].text.trimmed.isEmpty else { throw Failure("该内容请在番剧详情页打开") }
        guard let item = Media(data), item.bv == expected else { throw Failure("视频信息不可用") }
        var seen = Set<Int>()
        let pages = data["pages"].list.compactMap { page -> Part? in
            let cid = page["cid"].int
            guard cid > 0, seen.insert(cid).inserted else { return nil }
            return Part(id:cid,title:"P\(page["page"].int)  \(page["part"].text)",duration:max(0,page["duration"].int))
        }
        guard item.cid > 0 || !pages.isEmpty else { throw Failure("分集编号不可用") }
        media = item
        parts = pages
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

struct Streams: Sendable {
    struct Track: Identifiable, Sendable {
        let id: Int
        let urls: [URL]
        var url: URL { urls[0] }
        let bandwidth: Int
        let codec: String
        init?(_ raw: Wire) {
            let primary = [raw["baseUrl"],raw["base_url"],raw["url"]]
            let candidates = primary + raw["backupUrl"].list + raw["backup_url"].list
            var seen = Set<URL>()
            let valid = candidates.compactMap { $0.text.secureURL }.filter { seen.insert($0).inserted }
            guard !valid.isEmpty else { return nil }
            urls = Array(MediaRoute.ordered(valid).prefix(3))
            id = raw["id"].int
            bandwidth = raw["bandwidth"].int
            codec = raw["codecs"].text.lowercased()
        }
    }
    let choices: [Track]
    let audioURLs: [URL]
    var audio:URL? { audioURLs.first }
    let duration: Int

    init(_ root: Wire) throws {
        let info = root["video_info"].exists ? root["video_info"] : root
        let dash = info["dash"]
        let video = dash["video"].list.compactMap(Track.init).filter {
            $0.codec.isEmpty || ["avc1", "hvc1", "hev1"].contains(where: $0.codec.hasPrefix)
        }.sorted {
            if $0.id != $1.id { return $0.id > $1.id }
            if $0.codec.hasPrefix("avc1") != $1.codec.hasPrefix("avc1") { return $0.codec.hasPrefix("avc1") }
            return $0.bandwidth > $1.bandwidth
        }
        var seen = Set<Int>()
        if !video.isEmpty {
            choices = video.filter { seen.insert($0.id).inserted }
            audioURLs = dash["audio"].list.compactMap(Track.init).max { $0.bandwidth < $1.bandwidth }?.urls ?? []
            duration = dash["duration"].int
        } else if let raw = info["durl"].list.first, let single = Track(raw) {
            guard info["durl"].list.count == 1 else { throw Failure("暂不支持多段 FLV，请在官方页面打开") }
            choices = [single]
            audioURLs = []
            duration = raw["length"].int / 1000
        } else { throw Failure("未取得可用视频流，请检查账号权限或使用官方页面") }
    }

    func select(_ quality: Int) -> Track {
        choices.first { $0.id <= quality } ?? choices[choices.count-1]
    }
}

extension Service {
    func streams(for media: Media, quality: Int) async throws -> Streams {
        var params = ["cid":String(media.cid), "qn":String(quality),"fnver":"0","fnval":"4048","fourk":"1"]
        if media.episode > 0 {
            params["ep_id"] = String(media.episode)
            params["fnval"] = "12240"
            let primary = try await request(.getBangumiPlayUrl, params)
            if let playable = try? Streams(primary) { return playable }
            return try await Streams(request(.getBangumiPlayUrlLegacy, params))
        }
        params["bvid"] = media.bv
        let primary = try await request(.getPlayUrl, params, signed: true)
        if let playable = try? Streams(primary) { return playable }
        params["platform"] = "html5"
        params["fnval"] = "16"
        params["high_quality"] = "1"
        return try await Streams(request(.getPlayUrlLegacy, params))
    }

    func liveURL(room: Int) async throws -> URL {
        let data = try await request(.getLivePlayUrl, [
            "room_id":"\(room)","protocol":"0,1","format":"0,1,2","codec":"0,1","platform":"web","qn":"10000","ptype":"8"
        ])
        for stream in data["playurl_info"]["playurl"]["stream"].list where stream["protocol_name"].text.contains("hls") {
            for format in stream["format"].list {
                for codec in format["codec"].list {
                    for line in codec["url_info"].list {
                        let path = line["host"].text + codec["base_url"].text + line["extra"].text
                        if let url = path.secureURL { return url }
                    }
                }
            }
        }
        throw Failure("该直播间未提供 HLS 播放地址")
    }

    func captionTracks(for item:Media) async throws -> [CaptionTrack] {
        #if DEBUG && targetEnvironment(simulator)
        if SampleTransfer.enabled, item.key == SampleTransfer.sample.key {
            return CaptionTrack.read([
                Wire(["id":1,"lan":"zh-Hans","lan_doc":"中文","subtitle_url":"https://i0.hdslb.com/subtitle/sample-zh.json"]),
                Wire(["id":2,"lan":"en-US","lan_doc":"English","subtitle_url":"https://i0.hdslb.com/subtitle/sample-en.json"])
            ])
        }
        #endif
        let data = try await request(.getPlayerInfo,["bvid":item.bv,"cid":String(item.cid)],signed:true)
        return CaptionTrack.read(data["subtitle"]["subtitles"].list)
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
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, let final = response.url, CaptionTrack.trusted(final),
              let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= CaptionDocument.limit else {
            throw Failure("未能取得字幕文件")
        }
        return try CaptionDocument.decode(Data(contentsOf:file),name:"subtitle.json")
    }
}
