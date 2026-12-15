// GPL-3.0 · ActionRepository.tripleAction, VideoEngagementViewModel,
// VideoActionFeedbackPolicy, TripleActionVisualStatePolicy and VideoActionFeedbackMessagePolicy.
import Foundation
import CoreFoundation

enum VideoMutation: Sendable, Equatable {
    case like
    case unlike
    case coin(Int, alsoLike:Bool = true)
    case favorite(Int)
    case dislike(Bool)

    var title:String {
        switch self {
        case .like: return "点赞"
        case .unlike: return "取消点赞"
        case .coin(let count,_): return "投 \(count) 枚硬币"
        case .favorite: return "收藏"
        case .dislike(let enabled): return enabled ? "点踩" : "取消点踩"
        }
    }

    // ActionRepository.coinVideo selects a single transport before making a
    // request. Never retry a failed or ambiguous spend through a second API.
    func request(target:ActionTarget,access:String?,timestamp:Int) throws -> (Endpoint,[String:String]) {
        let aid = String(target.video.aid)
        let endpoint:Endpoint
        var fields:[String:String]
        let expected:String
        let token = access.flatMap { $0.trimmed.isEmpty ? nil : $0 }
        switch self {
        case .like,.unlike:
            endpoint = .likeVideo
            expected = "https://api.bilibili.com/x/web-interface/archive/like"
            fields = ["aid":aid,"like":self == .like ? "1" : "2"]
        case .coin(let count,let alsoLike):
            guard (1...target.limit).contains(count) else { throw Failure("投币数量不正确") }
            fields = ["aid":aid,"multiply":String(count),"select_like":alsoLike ? "1" : "0"]
            if let token {
                endpoint = .coinVideoApp
                expected = "https://app.bilibili.com/x/v2/view/coin/add"
                fields["access_key"] = token
                fields["ts"] = String(timestamp)
                fields = Passport.hd(fields)
            } else {
                endpoint = .coinVideo
                expected = "https://api.bilibili.com/x/web-interface/coin/add"
            }
        case .favorite(let folder):
            guard folder > 0 else { throw Failure("无效的收藏夹") }
            endpoint = .dealFavorite
            expected = "https://api.bilibili.com/x/v3/fav/resource/deal"
            fields = ["type":"2","rid":aid,"add_media_ids":String(folder),"del_media_ids":""]
        case .dislike(let active):
            endpoint = .dislikeVideo
            expected = "https://app.bilibili.com/x/v2/view/dislike"
            fields = ["aid":aid,"dislike":active ? "0" : "1"]
            if let token { fields["access_key"] = token }
        }
        guard endpoint.post, endpoint.url == expected else { throw Failure("视频互动接口发生变化") }
        return (endpoint,fields)
    }

    static func responseCode(_ root:Wire) -> Int? {
        guard let raw = root.valueMap?["code"] else { return nil }
        if let number = raw as? NSNumber,CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let text = root["code"].text
        guard let value = Int(text), String(value) == text else { return nil }
        return value
    }

    func accepts(_ code:Int) -> Bool {
        if code == 0 { return true }
        if case .dislike(let active) = self { return code == (active ? 65007 : 65005) }
        return false
    }
}

extension VideoResponseState {
    mutating func applyDislike(_ value:Bool) {
        if value { applyLike(false) }
        disliked = value
    }
}

struct TriplePlan: Equatable, Sendable {
    let targetID:String
    let previousCoins:Int
    let steps:[VideoMutation]
    let cost:Int
    let folderName:String?

    init(_ relation:VideoResponseState,folders:VideoFolders?) throws {
        guard let liked = relation.liked, let coins = relation.coins,
              let favorite = relation.favorite else { throw Failure("未能确认点赞、投币或收藏状态") }
        let target = relation.target
        targetID = target.id
        previousCoins = coins
        // Upstream treats a nonzero personal coin count as already coined.
        // Do not spend again to fill the remaining allowance.
        guard (0...target.limit).contains(coins) else { throw Failure("投币记录与视频类型不一致") }
        cost = coins > 0 ? 0 : target.limit
        var requested:[VideoMutation] = []
        if !liked { requested.append(.like) }
        if cost > 0 { requested.append(.coin(cost)) }
        if favorite {
            folderName = nil
        } else {
            guard let folders,folders.target.id == target.id,
                  folders.original.isEmpty,let first = folders.entries.first,first.id > 0 else {
                throw Failure("无法确认默认收藏夹，请先检查收藏状态")
            }
            folderName = first.name
            requested.append(.favorite(first.id))
        }
        steps = requested
    }
}

// One confirmation authorizes exactly this sequence for exactly one account session.
// An uncertain response stops the sequence and cannot be submitted twice.
struct TripleProgress {
    enum Result: Equatable { case confirmed, rejected, uncertain, blocked }
    let plan:TriplePlan
    private(set) var state:VideoResponseState
    private(set) var outcomes:[Result] = []
    private(set) var pending:VideoMutation?
    private(set) var stopped = false

    init(_ state:VideoResponseState,folders:VideoFolders?) throws {
        self.plan = try TriplePlan(state,folders:folders)
        self.state = state
    }
    var complete:Bool {
        !stopped && pending == nil && outcomes.count == plan.steps.count &&
            outcomes.allSatisfy { $0 == .confirmed } &&
            state.liked == true && (state.coins ?? 0) > 0 && state.favorite == true
    }
    mutating func take(current:String?) -> VideoMutation? {
        guard current == plan.targetID else { stopped = true; return nil }
        guard !stopped,pending == nil,outcomes.count < plan.steps.count else { return nil }
        pending = plan.steps[outcomes.count]
        return pending
    }
    mutating func finish(_ step:VideoMutation,as result:Result,current:String?) {
        guard current == plan.targetID else { stopped = true; pending = nil; return }
        guard !stopped, pending == step else { return }
        pending = nil
        outcomes.append(result)
        if result == .uncertain || result == .blocked { stopped = true }
        guard result == .confirmed else { return }
        switch step {
        case .like: state.applyLike(true)
        case .coin(let count,let like): state.applyCoin(added:count,personalTotal:count,alsoLike:like)
        case .favorite: state.applyFavorite(true)
        case .dislike,.unlike: break
        }
    }
}
