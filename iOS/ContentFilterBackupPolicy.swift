// GPL-3.0 · ContentFilterBackup.kt and BiliPaiFeedFilterConfig (BiliPai 711).
import Foundation

// Kotlin serialization accepts omitted defaults but not explicit nulls or
// incorrectly typed fields. Keep UID keys numeric through the entire import.
private extension KeyedDecodingContainer {
    func field<T:Decodable>(_ key:Key,_ fallback:T) throws -> T {
        contains(key) ? try decode(T.self,forKey:key) : fallback
    }
}

struct ContentFilterBackup:Codable,Equatable,Sendable {
    static let format = "bilipai.content_filter.backup"
    static let byteLimit = 1_048_576
    static let scopeOrder = ["VIDEO","COMMENT","DANMAKU","DYNAMIC"]

    struct Feed:Codable,Equatable,Sendable {
        var minDurationForRcmd = 0
        var minPlayForRcmd = 0
        var minLikeRatioForRecommend = 0
        var banWordForRecommend = ""
        var enableZoneFilter = false
        var banWordForZone = ""
        var banWordForTag = ""
        var recommendBlockedMids = [Int:String]()
        var whitelistMids = [Int:String]()
        var exemptFilterForFollowed = true
        var filterSponsored = false
        var filterClickbait = false
        var blockCourseVideos = false
        var blockChargingVideos = false
        var applyToHotVideos = false
        var applyToRankVideos = false
        var applyToSearch = false
        var enableDanmakuFilter = true
        var danmakuBlockedUserIds = ""
        var enableDanmakuHighlight = false
        var danmakuHighlightKeywords = "【,】,同传,翻译"
    }
    struct Shared:Codable,Equatable,Sendable {
        var keywords = [String]()
        var scopes = ["COMMENT"]
        var videoTitlePattern = ""
        var adVideoKeywords = [String]()
        var legacyDanmakuKeywords = [String]()
        var recommendationTitleBlocks = [String]()
        var recommendationUpNameBlocks = [String]()
        var liveTitleBlocks = [String]()
        var liveUpNameBlocks = [String]()
        var liveAreaBlocks = [String]()
        var liveAreaBlocksRecommendOnly = true
        var filterRepeatedReplies = false
    }
    struct User:Codable,Equatable,Sendable {
        var mid:Int
        var name = ""
    }

    var schema = ContentFilterBackup.format
    var version = 1
    var exportedAtEpochMs:Int64 = 0
    var feedFilterConfig = Feed()
    var sharedRules = Shared()
    var blockedUsers = [User]()

    static func lines(_ raw:String) -> [String] {
        raw.split(whereSeparator:{ $0.isNewline }).map { String($0).trimmed }.filter { !$0.isEmpty }
    }
    private static func unique(_ terms:[String],fold:Bool) -> [String] {
        var seen = Set<String>()
        return terms.filter { !$0.isEmpty && seen.insert(fold ? $0.lowercased() : $0).inserted }
    }
    static func tokens(_ raw:String) -> [String] {
        let parts = raw.components(separatedBy:CharacterSet(charactersIn:",，\n\r")).map(\.trimmed)
        return unique(parts,fold:false)
    }
    private static let lists:[WritableKeyPath<Shared,[String]>] = [
        \.keywords,\.adVideoKeywords,\.legacyDanmakuKeywords,\.recommendationTitleBlocks,
        \.recommendationUpNameBlocks,\.liveTitleBlocks,\.liveUpNameBlocks,\.liveAreaBlocks
    ]

    // Discard obsolete recommendation fields, never turn them into additional
    // blocks. A UID entered without a name may receive a name from a later row.
    private func normalized() -> Self {
        var output = self
        var feed = feedFilterConfig
        feed.minDurationForRcmd = max(0,feed.minDurationForRcmd)
        feed.minPlayForRcmd = max(0,feed.minPlayForRcmd)
        feed.minLikeRatioForRecommend = max(0,feed.minLikeRatioForRecommend)
        feed.banWordForRecommend = ""
        feed.recommendBlockedMids = [:]
        feed.whitelistMids = feed.whitelistMids.filter { $0.key > 0 }
        output.feedFilterConfig = feed
        var shared = sharedRules
        for key in Self.lists {
            let clean = shared[keyPath:key].map {
                $0.trimmed.replacingOccurrences(of:"\r",with:" ").replacingOccurrences(of:"\n",with:" ")
            }
            shared[keyPath:key] = Self.unique(clean,fold:true)
        }
        let scopes = Set(shared.scopes.map { $0.trimmed.uppercased() })
        shared.scopes = Self.scopeOrder.filter(scopes.contains)
        if shared.scopes.isEmpty && !shared.keywords.isEmpty { shared.scopes = ["COMMENT"] }
        shared.videoTitlePattern = Self.unique(Self.lines(shared.videoTitlePattern),fold:false).joined(separator:"\n")
        output.sharedRules = shared
        var users = [User]()
        var indexes = [Int:Int]()
        for user in blockedUsers where user.mid > 0 {
            if let index = indexes[user.mid] {
                if users[index].name.isEmpty { users[index].name = user.name.trimmed }
            } else {
                indexes[user.mid] = users.count
                users.append(User(mid:user.mid,name:user.name.trimmed))
            }
        }
        output.blockedUsers = users
        return output
    }

    func checked() throws -> Self {
        guard schema == Self.format,version == 1 else { throw Failure("不支持此内容过滤备份版本") }
        let clean = normalized()
        guard clean.feedFilterConfig.minLikeRatioForRecommend <= Int(Int32.max) else {
            throw Failure("点赞率超出支持范围")
        }
        guard try JSONEncoder().encode(clean).count <= Self.byteLimit else { throw Failure("合并后的规则超过 1 MB") }
        _ = try ContentFilterPolicy(backup:clean,enabled:true)
        return clean
    }
    static func decode(_ data:Data) throws -> Self {
        guard data.count <= byteLimit else { throw Failure("内容过滤文件不能超过 1 MB") }
        guard let raw = String(data:data,encoding:.utf8) else { throw Failure("请使用 UTF-8 编码的 JSON") }
        let text = (raw.first == "\u{feff}" ? String(raw.dropFirst()) : raw).trimmed
        guard !text.isEmpty else { throw Failure("内容过滤备份为空") }
        do { return try JSONDecoder().decode(Self.self,from:Data(text.utf8)).checked() }
        catch let error as Failure { throw error }
        catch { throw Failure("JSON 格式或内容过滤字段类型有误") }
    }
    func exported(at date:Date = Date()) throws -> Data {
        var clean = normalized()
        clean.exportedAtEpochMs = Int64(date.timeIntervalSince1970 * 1000)
        clean = try clean.checked()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        let data = try encoder.encode(clean)
        if data.count <= Self.byteLimit { return data }
        return try JSONEncoder().encode(clean)
    }
    // MERGE adds lists only. It keeps this installation's switches, numeric
    // thresholds and whitelist labels. REPLACE uses the decoded backup itself.
    func merging(_ other:Self) throws -> Self {
        var result = self
        var feed = feedFilterConfig
        let incoming = other.feedFilterConfig
        func combine(_ lhs:String,_ rhs:String) -> String {
            Self.unique(Self.lines(lhs) + Self.lines(rhs),fold:true).joined(separator:"\n")
        }
        feed.banWordForZone = combine(feed.banWordForZone,incoming.banWordForZone)
        feed.banWordForTag = combine(feed.banWordForTag,incoming.banWordForTag)
        feed.whitelistMids.merge(incoming.whitelistMids) { old,_ in old }
        feed.danmakuBlockedUserIds = Self.tokens(feed.danmakuBlockedUserIds + "," + incoming.danmakuBlockedUserIds)
            .joined(separator:",")
        feed.danmakuHighlightKeywords = Self.tokens(feed.danmakuHighlightKeywords + "," + incoming.danmakuHighlightKeywords)
            .joined(separator:",")
        result.feedFilterConfig = feed
        var shared = sharedRules
        for key in Self.lists { shared[keyPath:key] += other.sharedRules[keyPath:key] }
        shared.scopes += other.sharedRules.scopes
        shared.videoTitlePattern = combine(shared.videoTitlePattern,other.sharedRules.videoTitlePattern)
        result.sharedRules = shared
        result.blockedUsers += other.blockedUsers
        return try result.checked()
    }
    struct Summary:Equatable,Sendable {
        let keywords,zones,tags,lists,danmaku,whitelist,users,switches:Int
    }
    var summary:Summary {
        let feed = feedFilterConfig, rules = sharedRules
        let flags = [feed.enableZoneFilter,feed.exemptFilterForFollowed,feed.filterSponsored,feed.filterClickbait,
                     feed.blockCourseVideos,feed.blockChargingVideos,feed.enableDanmakuFilter,feed.enableDanmakuHighlight,
                     feed.applyToHotVideos,feed.applyToRankVideos,feed.applyToSearch,rules.liveAreaBlocksRecommendOnly,
                     rules.filterRepeatedReplies]
        let lists = rules.recommendationTitleBlocks.count + rules.recommendationUpNameBlocks.count +
            rules.liveTitleBlocks.count + rules.liveUpNameBlocks.count + rules.liveAreaBlocks.count
        let bullets = Self.tokens(feed.danmakuBlockedUserIds).count +
            Self.tokens(feed.danmakuHighlightKeywords).count + rules.legacyDanmakuKeywords.count
        return Summary(keywords:rules.keywords.count,zones:Set(Self.lines(feed.banWordForZone)).count,
                       tags:Set(Self.lines(feed.banWordForTag)).count,lists:lists,danmaku:bullets,
                       whitelist:feed.whitelistMids.count,users:blockedUsers.count,switches:flags.filter { $0 }.count)
    }
}

extension ContentFilterBackup {
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        guard box.contains(.schema) || box.contains(.feedFilterConfig) || box.contains(.sharedRules) ||
                box.contains(.blockedUsers) else { throw Failure("这不是 BiliPai 内容过滤备份") }
        schema = try box.field(.schema,schema)
        version = try box.field(.version,version)
        guard schema == Self.format else { throw Failure("这不是 BiliPai 内容过滤备份") }
        guard version == 1 else { throw Failure("不支持第 \(version) 版内容过滤备份") }
        exportedAtEpochMs = try box.field(.exportedAtEpochMs,exportedAtEpochMs)
        feedFilterConfig = try box.field(.feedFilterConfig,feedFilterConfig)
        sharedRules = try box.field(.sharedRules,sharedRules)
        blockedUsers = try box.field(.blockedUsers,blockedUsers)
    }
}

extension ContentFilterBackup.User {
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        mid = try box.decode(Int.self,forKey:.mid)
        name = try box.field(.name,"")
    }
}

extension ContentFilterBackup.Feed {
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        minDurationForRcmd = try box.field(.minDurationForRcmd,minDurationForRcmd)
        minPlayForRcmd = try box.field(.minPlayForRcmd,minPlayForRcmd)
        minLikeRatioForRecommend = try box.field(.minLikeRatioForRecommend,minLikeRatioForRecommend)
        banWordForRecommend = try box.field(.banWordForRecommend,banWordForRecommend)
        enableZoneFilter = try box.field(.enableZoneFilter,enableZoneFilter)
        banWordForZone = try box.field(.banWordForZone,banWordForZone)
        banWordForTag = try box.field(.banWordForTag,banWordForTag)
        recommendBlockedMids = try box.field(.recommendBlockedMids,recommendBlockedMids)
        whitelistMids = try box.field(.whitelistMids,whitelistMids)
        exemptFilterForFollowed = try box.field(.exemptFilterForFollowed,exemptFilterForFollowed)
        filterSponsored = try box.field(.filterSponsored,filterSponsored)
        filterClickbait = try box.field(.filterClickbait,filterClickbait)
        blockCourseVideos = try box.field(.blockCourseVideos,blockCourseVideos)
        blockChargingVideos = try box.field(.blockChargingVideos,blockChargingVideos)
        applyToHotVideos = try box.field(.applyToHotVideos,applyToHotVideos)
        applyToRankVideos = try box.field(.applyToRankVideos,applyToRankVideos)
        applyToSearch = try box.field(.applyToSearch,applyToSearch)
        enableDanmakuFilter = try box.field(.enableDanmakuFilter,enableDanmakuFilter)
        danmakuBlockedUserIds = try box.field(.danmakuBlockedUserIds,danmakuBlockedUserIds)
        enableDanmakuHighlight = try box.field(.enableDanmakuHighlight,enableDanmakuHighlight)
        danmakuHighlightKeywords = try box.field(.danmakuHighlightKeywords,danmakuHighlightKeywords)
    }
}

extension ContentFilterBackup.Shared {
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        keywords = try box.field(.keywords,keywords)
        scopes = try box.field(.scopes,scopes)
        videoTitlePattern = try box.field(.videoTitlePattern,videoTitlePattern)
        adVideoKeywords = try box.field(.adVideoKeywords,adVideoKeywords)
        legacyDanmakuKeywords = try box.field(.legacyDanmakuKeywords,legacyDanmakuKeywords)
        recommendationTitleBlocks = try box.field(.recommendationTitleBlocks,recommendationTitleBlocks)
        recommendationUpNameBlocks = try box.field(.recommendationUpNameBlocks,recommendationUpNameBlocks)
        liveTitleBlocks = try box.field(.liveTitleBlocks,liveTitleBlocks)
        liveUpNameBlocks = try box.field(.liveUpNameBlocks,liveUpNameBlocks)
        liveAreaBlocks = try box.field(.liveAreaBlocks,liveAreaBlocks)
        liveAreaBlocksRecommendOnly = try box.field(.liveAreaBlocksRecommendOnly,liveAreaBlocksRecommendOnly)
        filterRepeatedReplies = try box.field(.filterRepeatedReplies,filterRepeatedReplies)
    }
}
