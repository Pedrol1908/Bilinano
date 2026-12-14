// GPL-3.0 · SponsorBlockCommunityPolicy: categories, behaviors, server and segment rules.
import CryptoKit
import Foundation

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
        SponsorCategoryInfo(key:"jumpscare",title:"惊吓",detail:"突发高音量、跳脸或意外惊吓",color:"#D32F2F",actions:["full"]),
        SponsorCategoryInfo(key:"poi_highlight",title:"精彩时刻",detail:"精彩时刻或重点位置，仅作进度提示",color:"#FF1684",actions:["poi"]),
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
    var userID = ""
    var behaviors: [String: String] = SponsorBlock.defaults().mapValues { $0.rawValue }

    var resolvedServer: String { SponsorBlock.resolveServerURL(serverURL) }
    var activeServer: String { enabled && SponsorBlock.validateUserID(userID) == nil ? resolvedServer : "" }

    func behavior(_ category: String) -> SponsorBehavior {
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
        return URL(string: base.trimmed + "/skipSegments/" + prefix)
    }

    static func segmentsURL(base: String, bvid: String, cid: Int, categories: [String]) -> URL? {
        guard !bvid.isEmpty, cid > 0, !categories.isEmpty else { return nil }
        var components = URLComponents(string: base.trimmed + "/skipSegments")
        let list = categories.map { "\"" + $0 + "\"" }.joined(separator: ",")
        components?.queryItems = [
            URLQueryItem(name: "videoID", value: bvid),
            URLQueryItem(name: "cid", value: String(cid)),
            URLQueryItem(name: "categories", value: "[" + list + "]"),
        ]
        return components?.url
    }

    static func voteURL(base: String) -> URL? {
        let value = base.trimmed
        guard !value.isEmpty else { return nil }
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

    static func vote(base: String, body: Data) async -> Bool {
        guard let url = voteURL(base: base) else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    private static func load(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return data
    }

    // The hash endpoint is tried on every base first, then the plain by-id endpoint.
    static func fetch(bases: [String], bvid: String, cid: Int, categories: [String]) async -> [SponsorSegment] {
        let prefix = hashPrefix(bvid)
        for base in bases where !base.isEmpty {
            guard let url = hashURL(base: base, prefix: prefix), let data = await load(url) else { continue }
            let rows = SponsorBlockSegments.parseGrouped(data, bvid: bvid)
            if !rows.isEmpty { return rows }
        }
        for base in bases where !base.isEmpty {
            guard let url = segmentsURL(base: base, bvid: bvid, cid: cid, categories: categories),
                  let data = await load(url) else { continue }
            let rows = SponsorBlockSegments.parse(data)
            if !rows.isEmpty { return rows }
        }
        return []
    }
}

enum SponsorBlockSegments {
    // SponsorBlock v2 skipSegments: [{segment:[start,end], UUID, category, actionType}]
    static func parse(_ data: Data) -> [SponsorSegment] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return sorted(rows.compactMap { segment($0) })
    }

    // The hash endpoint groups every matching video: [{videoID, segments:[...]}].
    static func parseGrouped(_ data: Data, bvid: String) -> [SponsorSegment] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        var out: [SponsorSegment] = []
        for row in rows {
            guard let object = row as? [String: Any],
                  (object["videoID"] as? String ?? "") == bvid,
                  let list = object["segments"] as? [Any] else { continue }
            out += list.compactMap { segment($0) }
        }
        return sorted(out)
    }

    private static func segment(_ value: Any) -> SponsorSegment? {
        guard let object = value as? [String: Any] else { return nil }
        let pair = object["segment"] as? [Any] ?? []
        guard pair.count >= 2, let start = number(pair[0]), let end = number(pair[1]),
              start >= 0, end > start else { return nil }
        return SponsorSegment(start: start, end: end,
                              category: (object["category"] as? String ?? "").lowercased(),
                              action: (object["actionType"] as? String ?? "skip").lowercased(),
                              uuid: object["UUID"] as? String ?? "")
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
            guard segment.action == "skip" || segment.action == "full" else { continue }
            guard seconds >= segment.start, seconds < segment.end else { continue }
            guard !alreadySkipped.contains(segment.uuid) else { continue }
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
            guard segment.action == "skip" || segment.action == "full" else { continue }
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
            guard segment.action == "skip" || segment.action == "full" else { return false }
            return SponsorBlock.behavior(category: segment.category, raw: behaviors, fallback: .disabled) != .disabled
        })
    }

    // Progress-bar ranges: drawn categories clipped to the duration, empty ranges dropped.
    static func tracks(_ segments: [SponsorSegment], duration: Double,
                       behaviors: [String: SponsorBehavior]) -> [SponsorSegment] {
        guard duration > 0, duration.isFinite else { return [] }
        var rows: [SponsorSegment] = []
        for segment in sorted(segments) {
            guard segment.action == "skip" || segment.action == "full" || segment.action == "poi" else { continue }
            guard SponsorBlock.behavior(category: segment.category, raw: behaviors, fallback: .disabled) != .disabled else { continue }
            let start = min(max(segment.start, 0), duration)
            let end = min(max(segment.end, 0), duration)
            guard end > start else { continue }
            rows.append(SponsorSegment(start: start, end: end, category: segment.category,
                                       action: segment.action, uuid: segment.uuid))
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
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }
}
