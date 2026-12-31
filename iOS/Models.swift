// GPL-3.0 · port of core-data response models, FormatUtils, HomeWatchLaterPolicy.
import Foundation
import CoreFoundation

/// Upstream Stat fields are integers. Keep absent, negative, overflow and invalid
/// wire values distinct from a real zero so the UI never fabricates a count.
struct VideoActionCount: Hashable, Sendable, Codable {
    enum Kind: String, Codable, Sendable {
        case known, missing, negative, overflow, invalid
    }
    let kind: Kind
    let value: Int?
    static func known(_ value: Int) -> Self { Self(kind: .known, value: value) }
    static let missing = Self(kind: .missing, value: nil)
    static let negative = Self(kind: .negative, value: nil)
    static let overflow = Self(kind: .overflow, value: nil)
    static let invalid = Self(kind: .invalid, value: nil)
    var intValue: Int? { kind == .known ? value : nil }
    static func parse(_ raw: String) -> VideoActionCount {
        let text = raw.trimmed
        // Decimal(string:) accepts a numeric prefix, including in strings such as "42x".
        let digits = text.hasPrefix("-") ? text.dropFirst() : text[...]
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return .invalid }
        if text.hasPrefix("-") { return .negative }
        guard let result = Int(text) else { return .overflow }
        return .known(result)
    }
    func adding(_ delta: Int) -> VideoActionCount {
        guard let current = intValue else { return self }
        let (sum, overflow) = current.addingReportingOverflow(delta)
        if overflow { return delta >= 0 ? .overflow : .known(0) }
        return .known(max(0, sum))
    }
}

struct VideoActionStats: Hashable, Sendable, Codable {
    var like: VideoActionCount = .missing
    var coin: VideoActionCount = .missing
    var favorite: VideoActionCount = .missing
    var share: VideoActionCount = .missing
    var reply: VideoActionCount = .missing
    init() {}
    init(_ row: Wire) {
        like = row["like"].actionCount
        coin = row["coin"].actionCount
        favorite = row["favorite"].actionCount
        share = row["share"].actionCount
        reply = row["reply"].actionCount
    }
}

/// BiliPai uses different wire names for the same fields on feed, search and history.
struct Wire: @unchecked Sendable {
    private let value: Any
    init(_ value: Any = NSNull()) { self.value = value }
    init(data: Data) throws { value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
    subscript(_ key: String) -> Wire { Wire((value as? [String: Any])?[key] ?? NSNull()) }
    var valueMap: [String:Any]? { value as? [String:Any] }
    var exists: Bool { !(value is NSNull) }
    var isList: Bool { value is [Any] }
    var list: [Wire] { (value as? [Any] ?? []).map(Wire.init) }
    var text: String { value as? String ?? (value as? NSNumber)?.stringValue ?? "" }
    var int: Int { (value as? NSNumber)?.intValue ?? Int(text) ?? 0 }
    var real: Double { (value as? NSNumber)?.doubleValue ?? Double(text) ?? 0 }
    var yes: Bool { int != 0 || text == "true" }
    var actionCount: VideoActionCount {
        if value is NSNull { return .missing }
        if let text = value as? String { return VideoActionCount.parse(text) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .invalid }
            return VideoActionCount.parse(number.stringValue)
        }
        return .invalid
    }
    func first(_ names: String...) -> String {
        for name in names where !self[name].text.isEmpty { return self[name].text }
        return ""
    }
    var payload: Wire {
        if self["data"].exists { return self["data"] }
        return self["result"].exists ? self["result"] : self
    }
    var suggestions: [String] {
        var seen = Set<String>()
        return Array(payload["tag"].list.compactMap { item -> String? in
            let term = ["term","value","name"].map { item[$0].text.plain }.first { !$0.isEmpty }
            guard let term, seen.insert(term).inserted else { return nil }
            return term
        }.prefix(12))
    }
    var trending: [String] {
        let rows = (self["top_list"].exists ? self["top_list"] : self["data"]["top_list"]).list
        let rest = (self["list"].exists ? self["list"] : self["data"]["list"]).list
        var seen = Set<String>()
        return (rows + rest).map { $0.first("show_name","keyword").plain }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func or(_ other: String) -> String { isEmpty ? other : self }
    var plain: String {
        replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&").trimmed
    }
    var secureURL: URL? {
        let raw = hasPrefix("//") ? "https:" + self : self
        guard var url = URLComponents(string: raw), url.host != nil, url.user == nil, url.password == nil,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        url.scheme = "https"
        return url.url
    }
}

enum Format {
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s/3600, s/60%60, s%60) }
        return String(format: "%02d:%02d", s/60, s%60)
    }
    static func seconds(_ duration: String) -> Int {
        let fields = duration.split(separator: ":")
        guard fields.count <= 3 else { return 0 }
        var n = 0
        for part in fields {
            guard let value = Int(part), (0...999999).contains(value) else { return 0 }
            n = n * 60 + value
        }
        return n
    }
    static func count(_ number: Int) -> String {
        if number < 10_000 { return String(max(number, 0)) }
        let large = number >= 100_000_000
        return String(format: "%.1f", Double(number) / (large ? 1e8 : 1e4))
            .replacingOccurrences(of: ".0", with: "") + (large ? "亿" : "万")
    }
    static func stat(_ number: Int) -> String {
        let value = max(0, number)
        if value >= 100_000_000 { return String(format: "%.1f亿", Double(value) / 100_000_000.0) }
        if value >= 10_000 { return String(format: "%.1f万", Double(value) / 10_000.0) }
        return String(value)
    }
    static func age(_ stamp: Int) -> String {
        guard stamp > 0 else { return "" }
        let delta = Int(Date.now.timeIntervalSince1970) - stamp
        switch delta {
        case ..<60: return "刚刚"
        case ..<3600: return "\(delta/60)分钟前"
        case ..<86400: return "\(delta/3600)小时前"
        case ..<604800: return "\(delta/86400)天前"
        default: return Date(timeIntervalSince1970: Double(stamp)).formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
        }
    }
}

// SponsorFeedBadge.resolveSponsorFeedBadgeBvid and IdUtils.av2bv (BiliPai 697).
// Only an explicit video identifier can be normalized. A card's generic id
// or param may identify a dynamic post or a season instead of a video.
struct CardVideoID {
    // A BAS button can name an exact BVID, never a path or a URL.
    static func isCanonicalBV(_ code:String) -> Bool {
        code.utf8.count == 12 && code.hasPrefix("BV1") &&
            code.utf8.dropFirst(3).allSatisfy { alphabet.contains($0) }
    }
    let bvid:String
    let aid:Int?
    private static let alphabet = Array("FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf".utf8)

    init?(_ input:String) {
        let value = input.trimmed
        if value.hasPrefix("BV") || value.hasPrefix("bv") {
            guard value.utf8.count > 2,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
            else { return nil }
            bvid = value.hasPrefix("BV") ? value : "BV" + String(value.dropFirst(2))
            aid = nil
            return
        }
        let limit = 1 << 51
        let digits = value.dropFirst(2)
        guard value.prefix(2).lowercased() == "av",!digits.isEmpty,
              digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(digits),number > 0,number < limit else { return nil }
        var encoded = (limit | number) ^ 23_442_827_791_579
        var bytes = Array("BV1000000000".utf8)
        for index in stride(from:11,through:3,by:-1) {
            bytes[index] = Self.alphabet[encoded % 58]
            encoded /= 58
        }
        bytes.swapAt(3,9)
        bytes.swapAt(4,7)
        bvid = String(decoding:bytes,as:UTF8.self)
        aid = number
    }
}

struct Media: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable { case video, live, season, user }
    var kind: Kind = .video
    var bv = ""
    var aid = 0
    var cid = 0
    var room = 0
    var season = 0
    var episode = 0
    var cuts:[EpisodeCut]?
    var episodeBadge:String?
    var episodeRestriction:String?
    var episodeHidesBullets:Bool?
    var mid = 0
    var title = ""
    var cover = ""
    var name = ""
    var avatar = ""
    var details = ""
    var duration = 0
    var views = 0
    var danmaku = 0
    var commentCount:Int?
    var actionStats:VideoActionStats?
    var cover43:String?
    var date = 0
    var progress = 0
    var viewedAt = 0
    var portrait = false
    var interactive:Bool?
    var excludedFromBatch:Bool?
    var clipAllowed:Bool?
    var pluginFields: [String:String]?
    var id: String {
        switch kind {
        case .user: return "up\(mid)"
        case .season: return "ss\(season)"
        case .live: return "live\(room)"
        case .video: return episode > 0 ? "ep\(episode)" : bv
        }
    }
    var key: String { "\(id)#\(cid)" }
    var link: URL? {
        switch kind {
        case .video: return episode > 0 ? URL(string: "https://www.bilibili.com/bangumi/play/ep\(episode)") : URL(string: "https://www.bilibili.com/video/\(bv)")
        case .live: return URL(string: "https://live.bilibili.com/\(room)")
        case .season: return URL(string: "https://www.bilibili.com/bangumi/play/ss\(season)")
        case .user: return URL(string: "https://space.bilibili.com/\(mid)")
        }
    }
    // BangumiEpisode.id is an ep_id, never the ordinary video aid. An episode
    // without a BV can still be playable via the PGC API. Incomplete rows are
    // display-only, so their ids must not fall through to ordinary video calls.
    init?(episodeRow row:Wire, parent:Media, detail:Wire) {
        guard parent.kind == .season, parent.season > 0, row.valueMap != nil,
              !row["ad_info"].exists, !row["business_info"].exists, !row["is_ad"].yes,
              row["card_type"].text != "cm" else { return nil }
        season = parent.season
        episode = max(0, Int(row.first("id","ep_id")) ?? 0)
        cid = max(0,row["cid"].int)
        aid = max(0,row["aid"].int)
        bv = Media(row)?.bv ?? ""
        let number = row["title"].text.plain
        let subtitle = row["long_title"].text.plain
        title = row.first("show_title","share_copy").plain
        guard episode > 0 || cid > 0 || !bv.isEmpty || !number.isEmpty ||
              !subtitle.isEmpty || !title.isEmpty else { return nil }
        if title.isEmpty {
            title = [number.isEmpty ? "" : "第\(number)集",subtitle].filter { !$0.isEmpty }.joined(separator:" ").or("分集")
        }
        cover = row["cover"].text.or(parent.cover)
        name = parent.title
        duration = max(0,row["duration"].int) / 1000
        details = detail["evaluate"].text.plain
        cuts = EpisodeCut.read(row["skip"])
        episodeBadge = row["badge"].text.plain
        excludedFromBatch = true
        let rights = detail["rights"]
        episodeHidesBullets = rights["allow_dm"].exists && rights["allow_dm"].int == 0
        if rights["area_limit"].yes || row["rights"]["area_limit"].yes {
            episodeRestriction = "地区受限"
        } else if row["not_playable_reason"].valueMap != nil {
            episodeRestriction = row["not_playable_reason"]["message"].text.plain.or("暂不可播放")
        } else if row["season_id"].int > 0 && row["season_id"].int != season {
            episodeRestriction = "分集与当前季度不符"
        } else if episode <= 0 || cid <= 0 {
            episodeRestriction = "缺少分集编号，暂不可播放"
        }
    }

    init?(_ row: Wire, kind: Kind = .video) {
        guard !row["ad_info"].exists, !row["business_info"].exists, !row["is_ad"].yes,
              row["card_type"].text != "cm" else { return nil }
        self.kind = kind
        let history = row["history"]
        let player = row["player_args"]
        bv = row["bvid"].text.or(row["bv_id"].text).or(history["bvid"].text).or(player["bvid"].text)
        aid = [player["aid"].int, row["aid"].int, row["param"].int, row["id"].int, history["oid"].int].first { $0 > 0 } ?? 0
        cid = [row["cid"].int, history["cid"].int, player["cid"].int].first { $0 > 0 } ?? 0
        mid = [row["mid"].int, row["uid"].int, row["owner"]["mid"].int, row["upper"]["mid"].int, row["author_mid"].int].first { $0 > 0 } ?? 0
        title = row.first("title","name","uname").plain
        cover = row.first("pic","cover","room_cover","user_cover","system_cover","keyframe","upic","face")
        if kind == .video {
            cover43 = [row["pic_4_3"],row["cover43"],row["pic43"],row["cover_4_3"]]
                .compactMap { $0.text.trimmed.secureURL?.absoluteString }.first
            if let count = Int(row["stat"].first("reply","comment").or(row.first("reply","review"))),count >= 0 {
                commentCount = count
            }
        }
        name = row["owner"]["name"].text.or(row["upper"]["name"].text).or(row.first("author","uname","author_name","name")).plain
        avatar = row["owner"]["face"].text.or(row.first("face","upic","author_face"))
        details = row.first("desc","description","index_show","index_show_new","badge","usign","sign","area_v2_name","evaluate","pub_index").plain
        duration = Format.seconds(row.first("duration", "length", "duration_text"))
        views = Int(row["stat"].first("view","play")) ?? Int(row.first("play","online","fans")) ?? 0
        danmaku = Int(row["stat"].first("danmaku","dm")) ?? Int(row.first("video_review","danmaku")) ?? 0
        date = Int(row.first("pubdate", "ctime","created")) ?? 0
        progress = row["progress"].int
        viewedAt = row["view_at"].int
        portrait = StoryFeedPolicy.vertical(row["dimension"],minimum:1) ??
            StoryFeedPolicy.verticalURI(row["uri"].text) ?? false
        if kind == .video {
            if ["bangumi","picture"].contains(row.first("contentType","content_type").lowercased()) ||
                row["episodeId"].int > 0 || row["episode_id"].int > 0 || row["ep_id"].int > 0 {
                excludedFromBatch = true
            }
            if row["is_stein_gate"].yes || row["rights"]["is_stein_gate"].yes || row["is_steins"].yes { interactive = true }
            pluginFields = ["tid":row["tid"].text, "tname":row["tname"].text,"zoneName":row["tname"].text,
                            "stat.like":row["stat"]["like"].text,"stat.reply":row["stat"]["reply"].text,
                            "stat.coin":row["stat"]["coin"].text,"stat.favorite":row["stat"]["favorite"].text]
            pluginFields?.merge(ContentFilterPolicy.videoFields(row)) { _,new in new }
        } else if kind == .live {
            pluginFields = ContentFilterPolicy.liveFields(row)
        }
        switch kind {
        case .video:
            guard let videoID = CardVideoID(bv),videoID.bvid.utf8.count == 12 else { return nil }
            bv = videoID.bvid
            if let explicitAid = videoID.aid { aid = explicitAid }
        case .season:
            season = row["season_id"].int
            episode = max(0,Int(row.first("ep_id","episode_id")) ?? 0)
            guard season > 0 else { return nil }
            if title.isEmpty { title = row["season_title"].text.plain }
        case .user:
            guard mid > 0 else { return nil }
            title = name
            cover = avatar
        case .live:
            room = Int(row.first("roomid","room_id")) ?? 0
            guard room > 0 else { return nil }
        }
    }
}

extension Array where Element == Media {
    func distinct() -> [Media] {
        var seen = Set<String>()
        return filter { seen.insert($0.id).inserted }
    }
}

struct Part: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let duration: Int
    var number = 0
    var cover = ""
}

struct Subtitle: Sendable, Codable, Equatable {
    struct Word: Sendable, Codable, Equatable {
        let text:String
        let start,end:Double
    }
    let start: Double
    let end: Double
    let text: String
    var words:[Word]? = nil
}

struct Failure: LocalizedError {
    enum Playback:Sendable { case refusal,emptyStream,missingCID }
    var playback:Playback?
    var message: String
    var code = 0
    init(_ message: String, _ code: Int = 0,playback:Playback? = nil) {
        self.message = message; self.code = code; self.playback = playback
    }
    var errorDescription: String? { message }
}

struct Account: Sendable, Equatable, Codable {
    let id: Int
    let name: String
    let face: String
    let level: Int
    // Optional so that accounts cached before this field still decode.
    // Used only for unavailable quality labels, never for access.
    let activeVIP:Bool?
    init?(_ nav: Wire) {
        guard nav["isLogin"].yes, nav["mid"].int > 0 else { return nil }
        id = nav["mid"].int
        name = nav["uname"].text
        face = nav["face"].text
        level = nav["level_info"]["current_level"].int
        let status = nav["vip"]["status"].actionCount.intValue ?? nav["vipStatus"].actionCount.intValue
        switch status {
        case 1: activeVIP = true
        case 0: activeVIP = false
        default: activeVIP = nil
        }
    }
}
