// GPL-3.0 · SponsorBlockCommunityPolicy: categories, behaviors, server and segment rules.
import CryptoKit
import Foundation
import CoreFoundation

enum SponsorBehavior: String, CaseIterable, Sendable {
    case automatic, skipOnce, manual, marker, disabled

    var label: String {
        switch self {
        case .automatic: return "总是跳过"
        case .skipOnce: return "跳过一次"
        case .manual: return "手动跳过"
        case .marker: return "仅显示"
        case .disabled: return "忽略"
        }
    }

    // Only these two seek on their own.
    var skips: Bool { self == .automatic || self == .skipOnce }
}

enum SponsorBlockVote: Int, Sendable {
    case down = 0
    case up = 1
    case undo = 20
}

enum SponsorFeedbackAction:Equatable,Sendable {
    case vote(Bool)
    case category(String)

    var title:String {
        switch self {
        case .vote(let up):return up ? "好评" : "差评"
        case .category:return "类别建议"
        }
    }
    func body(row:SponsorSegment,userID:String) -> Data? {
        switch self {
        case .vote(let up):
            return SponsorBlockClient.voteBody(userID:userID,segmentID:row.uuid,
                voteType:(up ? SponsorBlockVote.up : SponsorBlockVote.down).rawValue,category:nil)
        case .category(let value):
            guard value != row.category,SponsorBlock.category(value) != nil else { return nil }
            return SponsorBlockClient.voteBody(userID:userID,segmentID:row.uuid,voteType:nil,category:value)
        }
    }

    // A write can reach the community server even when its reply never
    // reaches this phone. Never treat a timeout as permission to replay it.
    static func unconfirmed(_ error:Error) -> Bool {
        if let issue = error as? SponsorLoadError,case .status(let status) = issue {
            return status == 408 || !(400...499).contains(status)
        }
        if let network = error as? URLError {
            switch network.code {
            case .notConnectedToInternet,.dataNotAllowed,.cannotFindHost,.cannotConnectToHost,
                 .dnsLookupFailed,.unsupportedURL,.badURL:return false
            default:break
            }
        }
        return true
    }
    // Avoid exposing the server's response body, URL or the community user ID.
    func failure(_ error:Error) -> String {
        if Self.unconfirmed(error) {
            let reason:String
            if (error as? URLError)?.code == .timedOut { reason = "请求超时" }
            else if let issue = error as? SponsorLoadError,case .status(500...599) = issue {
                reason = "社区服务器暂不可用"
            } else { reason = "未收到明确回执" }
            return title + "结果未确认，" + reason + "。请先查看片段，避免重复提交"
        }
        let prefix = title + "提交失败，"
        if let issue = error as? SponsorLoadError {
            switch issue {
            case .invalid:return prefix + "社区服务器响应异常"
            case .status(401),.status(403):return prefix + "社区服务器拒绝了请求，请检查用户 ID"
            case .status(404),.status(410):return prefix + "未找到片段，请刷新后再试"
            case .status(429):return prefix + "请求过于频繁，请稍后再试"
            case .status(500...599):return prefix + "社区服务器暂不可用"
            case .status(let status):return prefix + "社区服务器返回 HTTP \(status)"
            }
        }
        if let issue = error as? URLError {
            switch issue.code {
            case .timedOut:return title + "提交超时，请稍后确认"
            case .notConnectedToInternet,.networkConnectionLost,.dataNotAllowed:
                return prefix + "请检查网络连接"
            default:break
            }
        }
        return prefix + "请稍后再试"
    }
}

// As in voteCurrentSponsorSegment, only the active playback session can
// publish a result. Returning to the same BV/CID creates a new playback.
struct SponsorFeedbackSession {
    struct Ticket:Equatable {
        let target:SponsorDraftTarget
        let playback:UUID
        let revision:UUID
        let id = UUID()
    }
    struct Receipt:Equatable {
        let row:SponsorSegment
        let message:String
    }
    private(set) var revision = UUID()
    private(set) var receipt:Receipt?
    private var pending:Ticket?
    var busy:Bool { pending != nil }
    // The outstanding POST still occupies its slot while a replacement
    // catalogue loads. Its late callback cannot alter the new catalogue.
    mutating func invalidate() {
        revision = UUID()
        receipt = nil
    }
    mutating func begin(target:SponsorDraftTarget,playback:UUID) -> Ticket? {
        guard pending?.target != target || pending?.playback != playback else { return nil }
        let ticket = Ticket(target:target,playback:playback,revision:revision)
        receipt = nil
        pending = ticket
        return ticket
    }
    func accepts(_ ticket:Ticket,target:SponsorDraftTarget?,playback:UUID) -> Bool {
        pending == ticket && ticket.revision == revision && ticket.target == target && ticket.playback == playback
    }
    mutating func record(_ message:String,for row:SponsorSegment,ticket:Ticket) {
        guard pending == ticket,ticket.revision == revision else { return }
        receipt = .init(row:row,message:message)
    }
    static func current(_ row:SponsorSegment,in visible:[SponsorSegment],remote:[SponsorSegment],
                        duration:Double,privateMode:Bool) -> Bool {
        guard visible.contains(row),!row.uuid.trimmed.isEmpty else { return false }
        if row.local { return true }
        guard !privateMode,duration.isFinite,duration > 0,row.server != nil,!row.communityBackup else { return false }
        let matches = remote.filter { $0.uuid == row.uuid && $0.server == row.server && !$0.local }
        guard matches.count == 1,var source = matches.first else { return false }
        // SponsorResolution caps a community interval at the real duration.
        source.end = min(source.end,duration)
        return source == row
    }
    mutating func end(_ ticket:Ticket) {
        if pending == ticket { pending = nil }
    }
}

struct SponsorCategoryInfo: Equatable, Sendable {
    var key: String
    var title: String
    var detail: String
    var color: String
    var actions: [String]
}

enum SponsorBlock {
    static let defaultBase = "https://bsb.prts.cc/api"
    static let backupBase = "https://bsb.mugendaimewtype.com/api"

    static let categories: [SponsorCategoryInfo] = [
        SponsorCategoryInfo(key:"sponsor",title:"赞助",detail:"付费推广与口播恰饭",color:"#00D400",actions:["skip","mute","full"]),
        SponsorCategoryInfo(key:"selfpromo",title:"自我推广",detail:"关注、点赞、商品或创作者推广",color:"#FFFF00",actions:["skip","mute","full"]),
        SponsorCategoryInfo(key:"interaction",title:"互动提醒",detail:"一键三连、关注等互动提醒",color:"#CC00FF",actions:["skip","mute"]),
        SponsorCategoryInfo(key:"intro",title:"片头",detail:"无实际内容的开场或过场动画",color:"#00FFFF",actions:["skip","mute"]),
        SponsorCategoryInfo(key:"outro",title:"片尾",detail:"鸣谢、结束画面与片尾",color:"#0202ED",actions:["skip","mute"]),
        SponsorCategoryInfo(key:"preview",title:"预告",detail:"内容预告、回顾与重复片段",color:"#008FD6",actions:["skip","mute"]),
        SponsorCategoryInfo(key:"filler",title:"填充",detail:"与正片无关的填充或跑题内容",color:"#7300FF",actions:["skip","mute"]),
        SponsorCategoryInfo(key:"exclusive_access",title:"独家内容",detail:"整段标记为独家访问、品牌合作或抢先体验",color:"#008A5C",actions:["full"]),
        SponsorCategoryInfo(key:"padding",title:"留白",detail:"前黑、后黑等无内容填充",color:"#222222",actions:["skip"]),
        SponsorCategoryInfo(key:"music_offtopic",title:"非音乐部分",detail:"音乐视频中的非音乐内容",color:"#FF9900",actions:["skip"]),
        SponsorCategoryInfo(key:"jumpscare",title:"惊吓",detail:"突发高音量、跳脸或意外惊吓",color:"#D32F2F",actions:["mute"]),
        SponsorCategoryInfo(key:"poi_highlight",title:"精彩时刻",detail:"精彩时刻或重点位置，仅作进度提示",color:"#FF1684",actions:["poi"]),
        SponsorCategoryInfo(key:"aigc_voiceover",title:"AI 配音",detail:"整段标记",color:"#FDE68A",actions:["full"]),
        SponsorCategoryInfo(key:"aigc_script",title:"AI 文案",detail:"整段标记",color:"#FDE68A",actions:["full"]),
        SponsorCategoryInfo(key:"aigc_video",title:"AI 画面",detail:"整段标记",color:"#FDE68A",actions:["full"]),
        SponsorCategoryInfo(key:"aigc_overall",title:"AI 整体生成",detail:"整段标记",color:"#FDE68A",actions:["full"]),
    ]

    static let skipCategories = ["sponsor","selfpromo","interaction","intro","outro","preview",
                                 "filler","exclusive_access","padding","music_offtopic","jumpscare"]

    static func category(_ key: String) -> SponsorCategoryInfo? {
        categories.first { $0.key == key }
    }

    // defaultSponsorBlockCategoryBehaviors
    static func defaults(autoSkip: Bool = true, sponsor: Bool = true, intro: Bool = true,
                         outro: Bool = true, interaction: Bool = true) -> [String: SponsorBehavior] {
        let fallback: SponsorBehavior = autoSkip ? .automatic : .manual
        var rows: [String: SponsorBehavior] = [:]
        for key in skipCategories {
            switch key {
            case "sponsor": rows[key] = sponsor ? fallback : .disabled
            case "intro": rows[key] = intro ? fallback : .disabled
            case "outro": rows[key] = outro ? fallback : .disabled
            case "interaction": rows[key] = interaction ? fallback : .disabled
            default: rows[key] = fallback
            }
        }
        return rows
    }

    // resolveSponsorBlockSegmentBehavior
    static func behavior(category: String, raw: [String: SponsorBehavior], fallback: SponsorBehavior) -> SponsorBehavior {
        raw[category] ?? fallback
    }

    // normalizeSponsorBlockServerUrl
    static func normalizeServerURL(_ raw: String) -> String? {
        var value = raw.trimmed
        while value.hasSuffix("/") { value.removeLast() }
        guard !value.isEmpty,
              let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil else { return nil }
        return url.path.isEmpty || url.path == "/" ? value + "/api" : value
    }

    // resolveSponsorBlockServerUrl: the retired hosts fall back to the default.
    static func resolveServerURL(_ raw: String) -> String {
        guard let value = normalizeServerURL(raw) else { return defaultBase }
        if value == "https://bsbsb.top/api" || value == "https://www.bsbsb.top/api" { return defaultBase }
        return value
    }

    static func generateUserID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    // validateSponsorBlockUserId
    static func validateUserID(_ raw: String) -> String? {
        let value = raw.trimmed
        if value.count < 30 { return "用户 ID 至少需要 30 个字符" }
        if !value.allSatisfy({ $0.isLetter || $0.isNumber }) { return "用户 ID 只能包含字母和数字" }
        return nil
    }

    static func config() -> SponsorBlockConfig {
        guard let data = UserDefaults.standard.data(forKey: SponsorBlockConfig.key),
              let value = try? JSONDecoder().decode(SponsorBlockConfig.self, from: data) else {
            return SponsorBlockConfig()
        }
        return value
    }

    static func save(_ value: SponsorBlockConfig) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: SponsorBlockConfig.key)
    }
}

struct SponsorBlockConfig: Codable, Equatable, Sendable {
    static let key = "sponsorBlockConfig"

    var enabled = false
    var serverURL = SponsorBlock.defaultBase
    var fallbackServerBaseUrls:[String]?
    static func normalizedFallbacks(_ values:[String],primary:String) -> [String] {
        var seen:Set<String> = [SponsorBlock.resolveServerURL(primary)]
        var result = [String]()
        for raw in values {
            guard let url = SponsorBlock.normalizeServerURL(raw) else { continue }
            let resolved = SponsorBlock.resolveServerURL(url)
            if seen.insert(resolved).inserted { result.append(resolved) }
            if result.count == 8 { break }
        }
        return result
    }
    static func readPool(primary:String,backups:[String]) -> [String] {
        guard let primary = SponsorBlock.normalizeServerURL(primary) else { return [] }
        let first = SponsorBlock.resolveServerURL(primary)
        let custom = normalizedFallbacks(backups,primary:first)
        if custom.isEmpty,first == SponsorBlock.defaultBase { return [first,SponsorBlock.backupBase] }
        return [first] + custom
    }
    var readServers:[String] {
        Self.readPool(primary:activeServer,backups:fallbackServerBaseUrls ?? [])
    }
    var userID = ""
    var behaviors: [String: String] = SponsorBlock.defaults().mapValues { $0.rawValue }

    // Nil values are old iOS preferences. No implicit opt-in to publishing.
    var dataSourceMode: SponsorMode?
    var contributionEnabled: Bool?
    var communityTrackingEnabled:Bool?
    var communityTrackingServers:[String]?
    var minimumSeconds: Int?
    var markerMode: String?
    var categoryColorHex:[String:String]?
    var progressMode:String {
        switch markerMode?.lowercased() {
        case "all","all_skippable":return "all"
        case "off":return "off"
        default:return "sponsor"
        }
    }
    var markerColors:[String:String] {
        var result = [String:String]()
        for (key,value) in categoryColorHex ?? [:] where SponsorBlock.category(key) != nil {
            guard value.utf8.count == 7,value.first == "#",value.dropFirst().allSatisfy({ $0.isHexDigit && $0.isASCII }) else { continue }
            result[key] = value.uppercased()
        }
        return result
    }
    func progressRows(_ rows:[SponsorSegment]) -> [SponsorSegment] {
        let mode = progressMode
        guard mode != "off" else { return [] }
        return rows.filter { $0.action != "full" && (mode == "all" || $0.category == "sponsor") }
    }
    var skipToast: Bool?
    var skipUndoBannerEnabled: Bool?
    var feedBadgeEnabled: Bool?
    var dailySummaryNotificationEnabled:Bool?
    var dailySummaryNotificationPrefix:String?
    var dailySummaryMinute:Int?
    var localAutoDetectEnabled: Bool?
    var localDetectChaptersEnabled: Bool?
    var localDetectAiSummaryEnabled: Bool?
    var localDetectSubtitlesEnabled: Bool?
    var localDetectCommentsEnabled: Bool?
    var localDetectDanmakuEnabled: Bool?
    var localLowConfidenceManualOnly: Bool?
    var mode: SponsorMode { dataSourceMode ?? .remoteOnly }
    var minimum: Double { Double(min(300,max(0,minimumSeconds ?? 0))) }
    var localEnabled: Bool { enabled && mode != .remoteOnly }
    func canReadServer(offline: Bool) -> Bool { !offline && !activeServer.isEmpty }
    func sends(offline:Bool) -> Bool { canReadServer(offline:offline) && contributionEnabled == true }
    var resolvedServer: String { SponsorBlock.resolveServerURL(serverURL) }
    var activeServer: String { enabled && mode != .localOnly && SponsorBlock.validateUserID(userID) == nil ? resolvedServer : "" }

    // SponsorBlockPlaybackSession.effectiveBehavior. This copy is only for
    // playback. Never save it as a user's per-category configuration.
    func applyingWhitelist(_ enabled:Bool) -> Self {
        guard enabled else { return self }
        var result = self
        for key in behaviors.keys where behavior(key).skips {
            result.behaviors[key] = SponsorBehavior.manual.rawValue
        }
        return result
    }

    func behavior(_ category: String) -> SponsorBehavior {
        if category.hasPrefix("aigc_") || category == "poi_highlight" || category == "exclusive_access" {
            return behaviors[category] == SponsorBehavior.disabled.rawValue ? .disabled : .marker
        }
        guard let raw = behaviors[category], let value = SponsorBehavior(rawValue: raw) else { return .disabled }
        return value
    }
}

struct SponsorSegment: Equatable, Sendable {
    var start: Double
    var end: Double
    var category: String
    var action: String
    var uuid: String
    var local = false
    var rule = false
    var chapter = false
    var server: String?
    var locked = 0
    var votes = 0
    var inferred:SponsorInference.Source? = nil
    var confidence:Double? = nil
    var communityBackup = false
    // Display metadata only. Source permissions always come from the
    // loader, never from a server-supplied source label or note.
    var storedSource:String? = nil
    var note = ""
    static func excerpt(_ text:String,limit:Int) -> String {
        guard limit > 0 else { return "" }
        var output = ""
        var remaining = limit
        var space = false
        for value in text {
            if value.isWhitespace { space = !output.isEmpty; continue }
            if value.unicodeScalars.contains(where:{
                $0.value < 32 || $0.value == 127 || (0x202A...0x202E).contains($0.value) ||
                    (0x2066...0x2069).contains($0.value)
            }) { continue }
            let count = value.utf16.count + (space ? 1 : 0)
            guard remaining >= count else { break }
            if space { output.append(" ") }
            output.append(value)
            space = false
            remaining -= count
            if remaining == 0 { break }
        }
        return output
    }
    var coversRange: Bool { action == "skip" || action == "mute" }
    var startMs: Int { SponsorBlockContribution.ms(start) ?? 0 }
    var endMs: Int { SponsorBlockContribution.ms(end) ?? 0 }
    var identity: String {
        let value = uuid.isEmpty ? "\(category)-\(action)-\(startMs)-\(endMs)" : uuid
        if communityBackup { return "backup:" + value }
        return local ? "local:" + value : value
    }
    var title: String { SponsorBlock.category(category)?.title ?? category }
}

struct SponsorSegmentDraft: Hashable, Sendable {
    var startMs: Int
    var endMs: Int
    var category: String
    var actionType: String
}

// SponsorBlockClient: best effort segment lookup; failures stay silent.
enum SponsorBlockClient {
    // sponsorBlockVideoHashPrefix: sha256 of the BV id, lowercase hex, first four.
    static func hashPrefix(_ bvid: String) -> String {
        let digest = SHA256.hash(data: Data(bvid.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(4))
    }

    static func hashURL(base: String, prefix: String) -> URL? {
        guard !prefix.isEmpty, prefix.count == 4, prefix.allSatisfy({ $0.isHexDigit }) else { return nil }
        guard let value = SponsorBlock.normalizeServerURL(base) else { return nil }
        return URL(string: value + "/skipSegments/" + prefix)
    }

    static func segmentsURL(base: String, bvid: String, cid: Int, categories: [String]) -> URL? {
        guard cid > 0 else { return nil }
        return directURL(base:base,bvid:bvid,cid:cid,categories:categories)
    }

    // A legacy badge lookup covers every part. It must omit cid, not send cid=0.
    static func directURL(base:String,bvid:String,cid:Int,categories:[String]) -> URL? {
        let supported = Set(categories.filter { !$0.hasPrefix("aigc_") && SponsorBlock.category($0) != nil }).sorted()
        guard !bvid.trimmed.isEmpty, cid >= 0, !supported.isEmpty,
              let value = SponsorBlock.normalizeServerURL(base) else { return nil }
        var components = URLComponents(string:value + "/skipSegments")
        var items = [URLQueryItem(name:"videoID",value:bvid)]
        if cid > 0 { items.append(URLQueryItem(name:"cid",value:String(cid))) }
        items += supported.map { URLQueryItem(name:"category",value:$0) }
        components?.queryItems = items
        return components?.url
    }

    static func headers(_ request: inout URLRequest) {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "iOS"
        request.setValue("https://github.com/jay3-yy/BiliPai",forHTTPHeaderField:"Origin")
        request.setValue(version,forHTTPHeaderField:"x-ext-version")
        request.setValue("BiliPai/" + version,forHTTPHeaderField:"User-Agent")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
    }

    // SponsorBlockRepository.uploadViewedSegment. An anonymous view ping
    // is distinct from voting and submission. Never send it to a replacement
    // server or include the configured user ID or the video identifier.
    static func viewRequest(_ row:SponsorSegment,config:SponsorBlockConfig,
                            offline:Bool,privateMode:Bool) -> URLRequest? {
        guard !privateMode,!offline,config.communityTrackingEnabled == true,
              config.canReadServer(offline:offline),!row.local,!row.rule,!row.chapter,row.inferred == nil,
              row.action == "skip",!row.uuid.trimmed.isEmpty,let origin = row.server,
              let base = SponsorBlock.normalizeServerURL(origin),config.readServers.contains(base),
              config.communityTrackingServers?.contains(base) == true,
              let url = URL(string:base + "/viewedVideoSponsorTime"),url.scheme?.lowercased() == "https",
              let body = try? JSONSerialization.data(withJSONObject:["UUID":row.uuid]) else { return nil }
        var request = URLRequest(url:url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 8
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        headers(&request)
        return request
    }
    static func voteURL(base: String) -> URL? {
        guard let value = SponsorBlock.normalizeServerURL(base) else { return nil }
        return URL(string: value + "/voteOnSponsorTime")
    }

    // API types: 0 downvote, 1 upvote, 20 undo; a category change uses category alone.
    static func voteBody(userID: String, segmentID: String, voteType: Int?, category: String?) -> Data? {
        guard (voteType == nil) != (category == nil) else { return nil }
        if let voteType = voteType, ![0, 1, 20].contains(voteType) { return nil }
        guard !segmentID.isEmpty, !userID.isEmpty else { return nil }
        var payload: [String: Any] = ["UUID": segmentID, "userID": userID]
        if let voteType = voteType { payload["type"] = voteType }
        if let category = category { payload["category"] = category }
        return try? JSONSerialization.data(withJSONObject: payload)
    }

    // A submission must decode the whole response. The tolerant read path
    // drops malformed entries, which would turn an error page into success.
    static func receipt(_ data:Data,base:String,bvid:String,cid:Int,
                        drafts:[SponsorSegmentDraft]) throws -> [SponsorSegment] {
        guard !drafts.isEmpty,cid > 0,!bvid.isEmpty,
              let objects = (try? JSONSerialization.jsonObject(with:data)) as? [[String:Any]],
              objects.count == drafts.count else { throw SponsorLoadError.invalid }
        var remaining = Set(drafts)
        var ids = Set<String>()
        var rows = [SponsorSegment]()
        for object in objects {
            guard object["videoID"] == nil || object["videoID"] as? String == bvid,
                  object["cid"] == nil || Wire(object)["cid"].actionCount.intValue == cid,
                  (object["segment"] as? [Any])?.count == 2,
                  object["actionType"] == nil || object["actionType"] is String,
                  let row = SponsorBlockSegments.segment(object,cid:cid,server:base),
                  !row.uuid.trimmed.isEmpty,ids.insert(row.uuid).inserted,
                  remaining.remove(SponsorSegmentDraft(startMs:row.startMs,endMs:row.endMs,
                        category:row.category,actionType:row.action)) != nil
            else { throw SponsorLoadError.invalid }
            rows.append(row)
        }
        guard remaining.isEmpty else { throw SponsorLoadError.invalid }
        return rows.sorted { $0.start < $1.start }
    }

    static func submit(base: String, bvid: String, cid: Int, userID: String,
                       duration: Double, drafts: [SponsorSegmentDraft]) async throws -> [SponsorSegment] {
        guard let body = SponsorBlockContribution.body(bvid: bvid, cid: cid, userID: userID,
                                                       duration: duration, drafts: drafts),
              let value = SponsorBlock.normalizeServerURL(base),
              let url = URL(string: value + "/skipSegments") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers(&request)
        let data = try await SponsorSegmentLoader.shared.write(request,kind:.submission)
        return try receipt(data,base:value,bvid:bvid,cid:cid,drafts:drafts)
    }

    static func feedbackRequest(_ action:SponsorFeedbackAction,row:SponsorSegment,
                                config:SponsorBlockConfig,offline:Bool) -> URLRequest? {
        guard config.canReadServer(offline:offline),!row.local,!row.rule,!row.chapter,row.inferred == nil,
              !row.uuid.trimmed.isEmpty,let origin = row.server,let base = SponsorBlock.normalizeServerURL(origin),
              config.readServers.contains(base),let url = voteURL(base:base),
              let body = action.body(row:row,userID:config.userID) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers(&request)
        return request
    }

    static func fetch(bases:[String],bvid:String,cid:Int,categories:[String]) async -> [SponsorSegment] {
        guard cid > 0 else { return [] }
        return (try? await SponsorSegmentLoader.shared.load(bases:bases,bvid:bvid,cid:cid,categories:categories)) ?? []
    }
}

enum SponsorBlockSegments {
    // SponsorBlock v2 skipSegments: [{segment:[start,end], UUID, category, actionType}]
    static func parse(_ data: Data, cid:Int = 0, server:String? = nil) -> [SponsorSegment] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return sorted(rows.compactMap { segment($0,cid:cid,server:server) })
    }

    // The hash endpoint groups every matching video: [{videoID, segments:[...]}].
    static func parseGrouped(_ data: Data, bvid: String, cid:Int = 0, server:String? = nil) -> [SponsorSegment] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        var out: [SponsorSegment] = []
        for row in rows {
            guard let object = row as? [String: Any],
                  (object["videoID"] as? String ?? "") == bvid,
                  matchesPart(object,cid:cid), let list = object["segments"] as? [Any] else { continue }
            out += list.compactMap { segment($0,cid:cid,server:server) }
        }
        return sorted(out)
    }

    private static func matchesPart(_ object:[String:Any],cid:Int) -> Bool {
        guard cid > 0,let value = object["cid"] else { return true }
        guard let part = Wire(value).actionCount.intValue else { return false }
        return part == 0 || cid == part
    }
    static func segment(_ value: Any,cid:Int,server:String?) -> SponsorSegment? {
        guard let object = value as? [String: Any], matchesPart(object,cid:cid),
              let pair = object["segment"] as? [Any], pair.count >= 2,
              let start = number(pair[0]), let end = number(pair[1]),
              SponsorBlockContribution.ms(start) != nil,SponsorBlockContribution.ms(end) != nil else { return nil }
        let category = (object["category"] as? String ?? "").lowercased()
        let action = (object["actionType"] as? String ?? "skip").lowercased()
        guard let info = SponsorBlock.category(category),info.actions.contains(action),
              end > start || (action == "poi" && end == start) ||
                (action == "full" && start == 0 && end == 0) else { return nil }
        return SponsorSegment(start:start,end:end,category:category,action:action,uuid:object["UUID"] as? String ?? "",
                              server:server,locked:object["locked"] as? Int ?? 0,votes:object["votes"] as? Int ?? 0,
                              note:SponsorSegment.excerpt(object["note"] as? String ?? "",limit:160))
    }

    private static func sorted(_ rows: [SponsorSegment]) -> [SponsorSegment] {
        rows.sorted { $0.start < $1.start }
    }

    // The segment covering the position when its category skips on its own.
    static func match(_ segments: [SponsorSegment], at seconds: Double,
                      behaviors: [String: SponsorBehavior],
                      alreadySkipped: Set<String> = []) -> SponsorSegment? {
        guard seconds >= 0 else { return nil }
        for segment in segments {
            guard segment.action == "skip" else { continue }
            guard seconds >= segment.start, seconds < segment.end else { continue }
            guard !alreadySkipped.contains(segment.identity) else { continue }
            if SponsorBlock.behavior(category: segment.category, raw: behaviors, fallback: .disabled).skips {
                return segment
            }
        }
        return nil
    }

    // Any covering segment the user can act on: manual, marker and automatic alike.
    static func marker(_ segments: [SponsorSegment], at seconds: Double,
                       behaviors: [String: SponsorBehavior]) -> SponsorSegment? {
        guard seconds >= 0 else { return nil }
        for segment in segments {
            guard segment.coversRange else { continue }
            guard seconds >= segment.start, seconds < segment.end else { continue }
            if SponsorBlock.behavior(category: segment.category, raw: behaviors, fallback: .disabled) != .disabled {
                return segment
            }
        }
        return nil
    }

    // Every segment worth drawing on the progress bar, in start order.
    static func markers(_ segments: [SponsorSegment], behaviors: [String: SponsorBehavior]) -> [SponsorSegment] {
        sorted(segments.filter { segment in
            guard segment.coversRange else { return false }
            return SponsorBlock.behavior(category: segment.category, raw: behaviors, fallback: .disabled) != .disabled
        })
    }

    // Progress-bar ranges: drawn categories clipped to the duration, empty ranges dropped.
    static func tracks(_ segments: [SponsorSegment], duration: Double,
                       behaviors: [String: SponsorBehavior]) -> [SponsorSegment] {
        guard duration > 0, duration.isFinite else { return [] }
        var rows: [SponsorSegment] = []
        for segment in sorted(segments) {
            guard segment.coversRange || segment.action == "poi" else { continue }
            guard SponsorBlock.behavior(category: segment.category, raw: behaviors, fallback: .disabled) != .disabled else { continue }
            let start = min(max(segment.start, 0), duration)
            let end = min(max(segment.end, 0), duration)
            guard end > start || (segment.action == "poi" && start < duration) else { continue }
            var copy = segment
            copy.start = start
            copy.end = end
            rows.append(copy)
        }
        return rows
    }

    // The end of the segment covering the position, for callers that only need the target.
    static func skipTarget(_ segments: [SponsorSegment], at seconds: Double,
                           behaviors: [String: SponsorBehavior],
                           alreadySkipped: Set<String> = []) -> Double? {
        match(segments, at: seconds, behaviors: behaviors, alreadySkipped: alreadySkipped)?.end
    }

    private static func number(_ value: Any) -> Double? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.doubleValue
        }
        if let text = value as? String { return Double(text) }
        return nil
    }
}

// SponsorBlockContribution: local draft validation, time parsing and the submission body.
enum SponsorBlockContribution {
    static func failure(_ error:Error) -> String {
        if SponsorFeedbackAction.unconfirmed(error) {
            let reason:String
            if (error as? URLError)?.code == .timedOut { reason = "等待回执超时" }
            else if let issue = error as? SponsorLoadError,case .invalid = issue { reason = "回执与投稿片段不一致" }
            else { reason = "未收到完整回执" }
            return "社区投稿未确认，" + reason + "。请先查看本集片段，避免重复投稿。"
        }
        if let issue = error as? SponsorLoadError,case .status(let code) = issue {
            switch code {
            case 401,403:return "社区拒绝投稿，请检查用户 ID。"
            case 409:return "社区提示投稿冲突，请先查看本集片段。"
            case 429:return "社区请求过于频繁，请稍后再试。"
            default:return "社区拒绝投稿（HTTP \(code)）。"
            }
        }
        return "社区投稿未发出，请检查网络和服务器设置。"
    }

    static func ms(_ seconds:Double) -> Int? {
        let value = seconds * 1000
        guard value.isFinite,value >= 0,value < Double(Int.max) else { return nil }
        return Int(value.rounded())
    }

    static func actions(_ category: String) -> [String] {
        SponsorBlock.category(category)?.actions ?? []
    }

    static func actionTitle(_ action: String) -> String {
        switch action {
        case "skip": return "跳过"
        case "mute": return "静音"
        case "full": return "整个视频"
        case "poi": return "精彩时刻"
        default: return action
        }
    }

    static func parseTime(_ raw: String) -> Int? {
        let parts = raw.trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 15 }) else { return nil }
        let secondsText = parts[parts.count - 1]
        let pieces = secondsText.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count <= 2, (pieces.count == 1 || pieces[1].count <= 3),
              !secondsText.contains("+"), !secondsText.contains("-"),
              let seconds = Double(secondsText), seconds >= 0 else { return nil }
        if parts.count > 1, seconds >= 60 { return nil }
        var whole: [Int] = []
        for part in parts.dropLast() {
            guard let value = Int(part), value >= 0, value <= 1_000_000 else { return nil }
            whole.append(value)
        }
        if whole.count == 2, whole[1] >= 60 { return nil }
        let offset = whole.reduce(0) { $0 * 60 + $1 } * 60
        let value = Double(offset) * 1000 + seconds * 1000
        guard value.isFinite, value >= 0, value < Double(Int.max) else { return nil }
        return Int(value.rounded())
    }

    static func formatTime(_ milliseconds: Int) -> String {
        let value = max(0, milliseconds)
        return String(format: "%02d:%02d.%03d", value / 60000, value / 1000 % 60, value % 1000)
    }

    static func valid(_ draft: SponsorSegmentDraft, durationMs: Int) -> Bool {
        guard durationMs > 0, actions(draft.category).contains(draft.actionType) else { return false }
        if draft.actionType == "full" { return draft.startMs == 0 && draft.endMs == 0 }
        guard draft.startMs >= 0, draft.startMs < durationMs, draft.endMs <= durationMs else { return false }
        return draft.actionType == "poi" ? draft.endMs == draft.startMs : draft.endMs > draft.startMs
    }

    static func body(bvid: String, cid: Int, userID: String, duration: Double,
                     drafts: [SponsorSegmentDraft]) -> Data? {
        guard !bvid.isEmpty, cid > 0, !userID.isEmpty, duration > 0, duration.isFinite,
              duration * 1000 < Double(Int.max), !drafts.isEmpty,
              drafts.allSatisfy({ valid($0, durationMs: Int(duration * 1000)) }) else { return nil }
        let segments = drafts.map { draft -> [String: Any] in
            ["segment": [Double(draft.startMs) / 1000, Double(draft.endMs) / 1000],
             "category": draft.category,
             "actionType": draft.actionType]
        }
        let payload: [String: Any] = ["videoID": bvid, "cid": String(cid), "userID": userID,
                                      "videoDuration": duration, "userAgent": "BiliPai",
                                      "segments": segments]
        return try? JSONSerialization.data(withJSONObject: payload)
    }
}

struct LocalSponsorSegmentRecord: Codable, Equatable, Sendable {
    var id: String
    var bvid: String
    var cid: Int = 0
    var videoTitle: String = ""
    var upMid: Int = 0
    var upName: String = ""
    var startMs: Int
    var endMs: Int
    var category: String = "sponsor"
    var actionType: String = "skip"
    var source: String = "local_manual"
    var note: String = ""
    var createdAtMs: Int = 0
    var updatedAtMs: Int = 0
    func toSponsorSegment() -> SponsorSegment {
        SponsorSegment(start: Double(startMs) / 1000, end: Double(endMs) / 1000,
                       category: category, action: actionType, uuid: id, local:true,
                       storedSource:source,note:SponsorSegment.excerpt(note,limit:160))
    }
}

struct LocalSponsorUpRule: Codable, Equatable, Sendable {
    var upMid: Int
    var upName: String = ""
    var skipIntroSeconds: Double = 0
    var skipOutroSeconds: Double = 0
    var enabled: Bool = true
    var updatedAtMs: Int = 0
}

struct LocalSponsorWhitelistedUp: Codable, Equatable, Sendable {
    var upMid: Int
    var upName: String = ""
    var createdAtMs: Int = 0
}

extension LocalSponsorWhitelistedUp {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy:CodingKeys.self)
        upMid = try data.decode(Int.self,forKey:.upMid)
        upName = (try data.decodeIfPresent(String.self,forKey:.upName) ?? "").trimmed
        createdAtMs = try data.decodeIfPresent(Int.self,forKey:.createdAtMs) ?? 0
    }
}

struct SuppressedSponsorSegment: Codable, Equatable, Sendable {
    var bvid: String
    var cid: Int = 0
    var segmentId: String = ""
    // Legacy exports have no origin. New IDs are only comparable within their source.
    var localID: Bool? = nil
    var fingerprint: String
    var createdAtMs: Int = 0
}

struct LocalSponsorLibrary: Codable, Equatable, Sendable {
    var version: Int = 1
    var segments: [LocalSponsorSegmentRecord] = []
    var upRules: [LocalSponsorUpRule] = []
    var suppressed: [SuppressedSponsorSegment] = []
    var whitelistedUps: [LocalSponsorWhitelistedUp] = []
}

extension LocalSponsorLibrary {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy:CodingKeys.self)
        version = try data.decode(Int.self,forKey:.version)
        segments = try data.decode([LocalSponsorSegmentRecord].self,forKey:.segments)
        upRules = try data.decode([LocalSponsorUpRule].self,forKey:.upRules)
        suppressed = try data.decode([SuppressedSponsorSegment].self,forKey:.suppressed)
        // Existing version-1 exports predate the creator whitelist.
        let imported = try data.decodeIfPresent([LocalSponsorWhitelistedUp].self,forKey:.whitelistedUps) ?? []
        whitelistedUps = LocalSponsorPolicy.mergeWhitelist([],imported).rows
    }

    func isWhitelisted(_ mid:Int) -> Bool {
        mid > 0 && whitelistedUps.contains { $0.upMid == mid }
    }

    mutating func setWhitelisted(_ enabled:Bool,mid:Int,name:String,now:Int) {
        guard mid > 0 else { return }
        whitelistedUps.removeAll { $0.upMid == mid }
        if enabled {
            whitelistedUps.insert(.init(upMid:mid,upName:name.trimmed,createdAtMs:now),at:0)
            whitelistedUps = Array(whitelistedUps.prefix(LocalSponsorPolicy.whitelistLimit))
        }
    }
}

// LocalSponsorStore: fingerprint buckets, suppression and import merge rules.
enum LocalSponsorPolicy {
    static let segmentLimit = 2000
    static let upRuleLimit = 500
    static let whitelistLimit = 500
    static let suppressedLimit = 1000

    static func mergeWhitelist(_ existing:[LocalSponsorWhitelistedUp],_ imported:[LocalSponsorWhitelistedUp])
        -> (rows:[LocalSponsorWhitelistedUp],added:Int) {
        var values = [Int:LocalSponsorWhitelistedUp]()
        var order = [Int]()
        let existingIDs = Set(existing.map(\.upMid))
        for var entry in existing + imported where entry.upMid > 0 {
            entry.upName = entry.upName.trimmed
            if let current = values[entry.upMid] {
                guard entry.createdAtMs > current.createdAtMs ||
                    (current.upName.isEmpty && !entry.upName.isEmpty) else { continue }
                if entry.upName.isEmpty { entry.upName = current.upName }
            } else {
                order.append(entry.upMid)
            }
            values[entry.upMid] = entry
        }
        let rows = order.compactMap { values[$0] }.sorted { $0.createdAtMs > $1.createdAtMs }
        return (Array(rows.prefix(whitelistLimit)),order.filter { !existingIDs.contains($0) }.count)
    }

    static func fingerprint(category: String, startMs: Int, endMs: Int) -> String {
        let startBucket = max(0, startMs) / 2000 * 2
        let endBucket = max(0, endMs) / 2000 * 2
        // Kotlin stores the start of each bucket in seconds, although timestamps are in ms.
        return category + ":" + String(startBucket) + ":" + String(endBucket)
    }

    static func isSuppressed(_ suppressed: [SuppressedSponsorSegment], bvid: String, cid: Int, segment: SponsorSegment) -> Bool {
        if suppressed.isEmpty { return false }
        let value = fingerprint(category:segment.category,startMs:segment.startMs,endMs:segment.endMs)
        return suppressed.contains { item in
            item.bvid == bvid && (item.cid == 0 || cid == 0 || item.cid == cid) &&
                (item.fingerprint == value || (!item.segmentId.isEmpty &&
                    item.segmentId == (segment.communityBackup ? segment.identity : segment.uuid) &&
                    (item.localID == nil || item.localID == segment.local)))
        }
    }

    static func merge(existing: LocalSponsorLibrary, imported: LocalSponsorLibrary) -> (LocalSponsorLibrary, Int) {
        var addedCount = 0
        var mergedSegments = existing.segments
        let categories = Set(SponsorBlock.categories.map(\.key))
        for candidate in imported.segments {
            let draft = SponsorSegmentDraft(startMs:candidate.startMs,endMs:candidate.endMs,
                                            category:candidate.category,actionType:candidate.actionType)
            guard !candidate.bvid.trimmed.isEmpty,candidate.cid >= 0,categories.contains(candidate.category),
                  SponsorBlockContribution.valid(draft,durationMs:Int.max),
                  candidate.endMs < 9_007_199_254_740_992 else { continue }
            let duplicate = mergedSegments.contains { cur in
                cur.id == candidate.id || (cur.bvid == candidate.bvid && cur.cid == candidate.cid &&
                    cur.category == candidate.category && cur.actionType == candidate.actionType &&
                    abs(cur.startMs - candidate.startMs) <= 1000 && abs(cur.endMs - candidate.endMs) <= 1000)
            }
            if !duplicate {
                var copy = candidate
                if copy.id.isEmpty { copy.id = UUID().uuidString }
                mergedSegments.insert(copy, at: 0)
                addedCount += 1
            }
        }
        var mergedUpRules = Dictionary(existing.upRules.map { ($0.upMid,$0) },uniquingKeysWith:{ a,b in a.updatedAtMs > b.updatedAtMs ? a : b })
        for input in imported.upRules where input.upMid > 0 {
            var rule = input
            rule.skipIntroSeconds = max(0,min(300,input.skipIntroSeconds))
            rule.skipOutroSeconds = max(0,min(300,input.skipOutroSeconds))
            if let current = mergedUpRules[rule.upMid] {
                if rule.updatedAtMs > current.updatedAtMs { mergedUpRules[rule.upMid] = rule }
            } else {
                mergedUpRules[rule.upMid] = rule
                addedCount += 1
            }
        }
        let existingKeys = Set(existing.suppressed.map { $0.bvid + ":" + String($0.cid) + ":" + $0.fingerprint })
        var seen = Set<String>()
        let mergedSuppressed = (existing.suppressed + imported.suppressed)
            .sorted { $0.createdAtMs > $1.createdAtMs }
            .filter { seen.insert($0.bvid + ":" + String($0.cid) + ":" + $0.fingerprint).inserted }
            .prefix(suppressedLimit)
        addedCount += mergedSuppressed.filter { !existingKeys.contains($0.bvid + ":" + String($0.cid) + ":" + $0.fingerprint) }.count
        let segments = mergedSegments.sorted { max($0.updatedAtMs, $0.createdAtMs) > max($1.updatedAtMs, $1.createdAtMs) }.prefix(segmentLimit)
        let rules = mergedUpRules.values.sorted { $0.updatedAtMs > $1.updatedAtMs }.prefix(upRuleLimit)
        let whitelist = mergeWhitelist(existing.whitelistedUps,imported.whitelistedUps)
        return (LocalSponsorLibrary(version: 1, segments: Array(segments), upRules: Array(rules),
                                    suppressed: Array(mergedSuppressed), whitelistedUps:whitelist.rows), addedCount + whitelist.added)
    }

    static func upRuleSegments(rule: LocalSponsorUpRule, bvid: String, cid: Int, videoDurationSeconds: Double) -> [SponsorSegment] {
        guard rule.enabled, videoDurationSeconds.isFinite, videoDurationSeconds > 0 else { return [] }
        let intro = max(0, rule.skipIntroSeconds)
        let outro = max(0, rule.skipOutroSeconds)
        if intro == 0 && outro == 0 { return [] }
        if videoDurationSeconds <= intro + outro + 5 { return [] }
        let creator = SponsorSegment.excerpt(rule.upName,limit:48).or("UP " + String(rule.upMid))
        var result: [SponsorSegment] = []
        if intro >= 1 {
            result.append(SponsorSegment(start: 0, end: intro, category: "intro", action: "skip",
                                         uuid: "local_up_intro_" + String(rule.upMid) + "_" + bvid + "_" + String(cid), local:true, rule:true,
                                         note:creator + " 固定片头 " + String(format:"%g 秒",intro)))
        }
        if outro >= 1 {
            let start = max(videoDurationSeconds - outro, intro + 1)
            if videoDurationSeconds - start >= 1 {
                result.append(SponsorSegment(start: start, end: videoDurationSeconds, category: "outro", action: "skip",
                                             uuid: "local_up_outro_" + String(rule.upMid) + "_" + bvid + "_" + String(cid), local:true, rule:true,
                                             note:creator + " 固定片尾 " + String(format:"%g 秒",outro)))
            }
        }
        return result
    }
}
