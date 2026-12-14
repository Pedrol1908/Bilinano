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

struct SponsorSegmentDraft: Equatable, Sendable {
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
        guard !bvid.isEmpty, cid > 0, !categories.isEmpty else { return nil }
        guard let value = SponsorBlock.normalizeServerURL(base) else { return nil }
        var components = URLComponents(string: value + "/skipSegments")
        let list = categories.map { "\"" + $0 + "\"" }.joined(separator: ",")
        components?.queryItems = [
            URLQueryItem(name: "videoID", value: bvid),
            URLQueryItem(name: "cid", value: String(cid)),
            URLQueryItem(name: "categories", value: "[" + list + "]"),
        ]
        return components?.url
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

    static func submit(base: String, bvid: String, cid: Int, userID: String,
                       duration: Double, drafts: [SponsorSegmentDraft]) async -> [SponsorSegment]? {
        guard let body = SponsorBlockContribution.body(bvid: bvid, cid: cid, userID: userID,
                                                       duration: duration, drafts: drafts),
              let value = SponsorBlock.normalizeServerURL(base),
              let url = URL(string: value + "/skipSegments") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return SponsorBlockSegments.parse(data)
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

// SponsorBlockContribution: local draft validation, time parsing and the submission body.
enum SponsorBlockContribution {
    static func actions(_ category: String) -> [String] {
        switch category {
        case "sponsor", "selfpromo": return ["skip", "mute", "full"]
        case "exclusive_access": return ["full"]
        case "poi_highlight": return ["poi"]
        case "interaction", "intro", "outro", "preview", "filler": return ["skip", "mute"]
        case "padding", "music_offtopic": return ["skip"]
        case "jumpscare": return ["mute"]
        default: return ["skip"]
        }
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
        guard value.isFinite, value >= 0, value <= Double(Int.max) else { return nil }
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
              duration * 1000 <= Double(Int.max), !drafts.isEmpty,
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

struct LocalSponsorSegmentRecord: Equatable, Sendable {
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
                       category: category, action: actionType, uuid: id)
    }
}

struct LocalSponsorUpRule: Equatable, Sendable {
    var upMid: Int
    var upName: String = ""
    var skipIntroSeconds: Double = 0
    var skipOutroSeconds: Double = 0
    var enabled: Bool = true
    var updatedAtMs: Int = 0
}

struct SuppressedSponsorSegment: Equatable, Sendable {
    var bvid: String
    var cid: Int = 0
    var segmentId: String = ""
    var fingerprint: String
    var createdAtMs: Int = 0
}

struct LocalSponsorLibrary: Equatable, Sendable {
    var version: Int = 1
    var segments: [LocalSponsorSegmentRecord] = []
    var upRules: [LocalSponsorUpRule] = []
    var suppressed: [SuppressedSponsorSegment] = []
}

// LocalSponsorStore: fingerprint buckets, suppression and import merge rules.
enum LocalSponsorPolicy {
    static let segmentLimit = 2000
    static let upRuleLimit = 500
    static let suppressedLimit = 1000

    static func fingerprint(category: String, startMs: Int, endMs: Int) -> String {
        let startBucket = max(0, startMs) / 2000 * 2000
        let endBucket = max(0, endMs) / 2000 * 2000
        return category + ":" + String(startBucket) + ":" + String(endBucket)
    }

    static func isSuppressed(_ suppressed: [SuppressedSponsorSegment], bvid: String, cid: Int, segment: SponsorSegment) -> Bool {
        if suppressed.isEmpty { return false }
        let value = fingerprint(category: segment.category,
                                startMs: Int((segment.start * 1000).rounded()),
                                endMs: Int((segment.end * 1000).rounded()))
        return suppressed.contains { item in
            item.bvid == bvid && (item.cid == 0 || cid == 0 || item.cid == cid) &&
                (item.segmentId == segment.uuid || item.fingerprint == value)
        }
    }

    static func merge(existing: LocalSponsorLibrary, imported: LocalSponsorLibrary) -> (LocalSponsorLibrary, Int) {
        var addedCount = 0
        var mergedSegments = existing.segments
        let categories = Set(SponsorBlock.categories.map(\.key))
        for candidate in imported.segments {
            if candidate.bvid.isEmpty { continue }
            let wholeVideo = candidate.actionType == "full" && candidate.startMs == 0 && candidate.endMs == 0
            if !wholeVideo && (candidate.startMs < 0 || candidate.endMs <= candidate.startMs) { continue }
            if !categories.contains(candidate.category) { continue }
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
        var mergedUpRules = Dictionary(uniqueKeysWithValues: existing.upRules.map { ($0.upMid, $0) })
        for rule in imported.upRules where rule.upMid > 0 {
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
        return (LocalSponsorLibrary(version: 1, segments: Array(segments), upRules: Array(rules),
                                    suppressed: Array(mergedSuppressed)), addedCount)
    }

    static func upRuleSegments(rule: LocalSponsorUpRule, bvid: String, cid: Int, videoDurationSeconds: Double) -> [SponsorSegment] {
        guard rule.enabled, videoDurationSeconds > 0 else { return [] }
        let intro = max(0, rule.skipIntroSeconds)
        let outro = max(0, rule.skipOutroSeconds)
        if intro == 0 && outro == 0 { return [] }
        if videoDurationSeconds <= intro + outro + 5 { return [] }
        var result: [SponsorSegment] = []
        if intro >= 1 {
            result.append(SponsorSegment(start: 0, end: intro, category: "intro", action: "skip",
                                         uuid: "local_up_intro_" + String(rule.upMid) + "_" + bvid + "_" + String(cid)))
        }
        if outro >= 1 {
            let start = max(videoDurationSeconds - outro, intro + 1)
            if videoDurationSeconds - start >= 1 {
                result.append(SponsorSegment(start: start, end: videoDurationSeconds, category: "outro", action: "skip",
                                             uuid: "local_up_outro_" + String(rule.upMid) + "_" + bvid + "_" + String(cid)))
            }
        }
        return result
    }
}
