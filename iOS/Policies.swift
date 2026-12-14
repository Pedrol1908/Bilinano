// GPL-3.0 · translations of the policies listed in Tools/upstream.json and PORT.md.
import Foundation

enum GridPolicy {
    static func limit(_ width: Int) -> Int {
        switch width {
        case 1200...: return 7
        case 840...: return 6
        case 600...: return 5
        case 380...: return 4
        case 300...: return 2
        default: return 1
        }
    }
    static func columns(width: Int, stored: Int, accessible: Bool) -> Int {
        if accessible { return 1 }
        let auto = max(width >= 300 ? 2 : 1, min(width, Pai.maxWidth) / 180)
        return min(limit(width), stored > 0 ? stored : auto)
    }
    static func aspect(_ width: Int) -> Double { width < 840 ? 1.6 : 16.0 / 9.0 }
}

enum ProgressPolicy {
    // VideoProgressDisplayPolicy and WatchLaterProgressPolicy use different completion rules.
    static func position(server: Int, viewedAt: Int, local: Int, duration: Int) -> Int {
        guard duration > 0 else { return viewedAt > 0 && server == -1 ? -1 : max(0, server) }
        let seconds = viewedAt > 0 ? server : max(local, server)
        if (seconds == -1 && viewedAt > 0) || seconds >= max(1, Int(Double(duration) * Pai.complete)) { return -1 }
        return max(0, seconds)
    }
    static func fraction(_ seconds: Int, _ duration: Int, later: Bool = false) -> Double {
        guard duration > 0 else { return 0 }
        if seconds == -1 && !later { return 1 }
        return min(1, max(0, Double(seconds) / Double(duration)))
    }
    static func suggestion(_ entries: [(Int, Int)], current: Int) -> (Int, Int)? {
        guard let first = entries.first, first.0 == current,
              let candidate = entries.last(where: { $0.0 > 0 && $0.0 != current && $0.1 >= Pai.resumeMS / 1000 })
        else { return nil }
        if candidate.1 > first.1 && candidate.1 - first.1 <= Pai.deltaMS / 1000 { return nil }
        return candidate
    }
    static func fade(remaining: Double) -> Float {
        let progress = 1 - max(0, min(remaining / Pai.fade, 1))
        let cosine = 0.5 * (1 + cos(.pi * progress))
        return Float(cosine * cosine)
    }
}

enum HomeSection: String, CaseIterable, Identifiable {
    case recommend = "RECOMMEND", follow = "FOLLOW", popular = "POPULAR", live = "LIVE", game = "GAME"
    case anime = "ANIME", knowledge = "KNOWLEDGE", tech = "TECH"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recommend: "推荐"
        case .follow: "关注"
        case .popular: "热门"
        case .live: "直播"
        case .game: "游戏"
        case .anime: "番剧"
        case .knowledge: "知识"
        case .tech: "科技"
        }
    }
    static func resolve(_ saved: String) -> [Self] {
        var seen = Set<Self>()
        let result = saved.split(separator: ",").compactMap { Self(rawValue: String($0).trimmed.uppercased()) }
            .filter { seen.insert($0).inserted }
        return result.isEmpty ? Pai.homeTabs.compactMap(Self.init(rawValue:)) : result
    }
}

enum SearchKind: String, CaseIterable, Identifiable {
    case video, bili_user, media_bangumi, media_ft, live_room
    var id: String { rawValue }
    var title: String {
        switch self {
        case .video: "视频"
        case .bili_user: "UP主"
        case .media_bangumi: "番剧"
        case .media_ft: "影视"
        case .live_room: "直播间"
        }
    }
    var kind: Media.Kind {
        switch self {
        case .video: .video
        case .bili_user: .user
        case .media_bangumi, .media_ft: .season
        case .live_room: .live
        }
    }
}

// BiliPai PlaybackProgressManager.WriteScope and PlayerInfoData.resumePositionMs.
// The session nonce also separates two logins with the same primary account.
struct HistoryScope:Sendable,Equatable,Hashable {
    let primary:Int
    let history:Int
    let session:UUID
    init(primary:Int = 0,history:Int = 0,session:UUID = UUID()) {
        self.primary = max(0,primary)
        self.history = primary > 0 && history > 0 ? history : max(0,primary)
        self.session = session
    }
    var separate:Bool { history != primary }
    func accepts(_ current:HistoryScope,loggedIn:Int?) -> Bool {
        self == current && primary == (loggedIn ?? 0)
    }
    func shouldRead(item:Media,remember:Bool,privateMode:Bool,enabled:Bool,jump:Int?,watchLater:Bool) -> Bool {
        primary > 0 && remember && !privateMode && enabled && jump == nil &&
            (!watchLater || separate) && item.kind == .video && item.episode == 0 && item.cid > 0 && !item.bv.isEmpty
    }
    static func initialPosition(local:Int,remote:Int?,duration:Double) -> Int {
        guard let remote else { return max(0,local) }
        return PlayerRestart.position(Double(remote),duration:duration) ?? 0
    }
    static func resumeSeconds(_ data:Wire,cid:Int) -> Int? {
        guard cid > 0,data["last_play_cid"].int == cid,let ms = Int(data["last_play_time"].text) else { return nil }
        return max(0,ms)/1000
    }
}

enum HistoryCall:Sendable {
    case list,delete,shadow,pause,progress,report
    var endpoint:Endpoint {
        switch self {
        case .list:return .getHistoryList
        case .delete:return .deleteHistoryItem
        case .shadow:return .getHistoryShadow
        case .pause:return .setHistoryShadow
        case .progress:return .getPlayerInfo
        case .report:return .reportHistory
        }
    }
}
