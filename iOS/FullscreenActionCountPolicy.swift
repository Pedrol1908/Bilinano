// GPL-3.0 · FullscreenActionCountSettings, TopControlBar and PlayerActionCountBadge.
import Foundation

// Button visibility and count visibility are independent preferences.
enum FullscreenActionCountPolicy:String,CaseIterable,Sendable {
    case like = "show_fullscreen_like_count"
    case coin = "show_fullscreen_coin_count"
    case favorite = "show_fullscreen_favorite_count"
    case share = "show_fullscreen_share_count"
    case comment = "show_fullscreen_comment_count"

    init?(_ slot:PlayerHeaderItem) {
        switch slot {
        case .like:self = .like
        case .coin:self = .coin
        case .favorite:self = .favorite
        case .share:self = .share
        case .comment:self = .comment
        default:return nil
        }
    }
    var title:String {
        switch self {
        case .like:return "点赞数"
        case .coin:return "投币数"
        case .favorite:return "收藏数"
        case .share:return "分享数"
        case .comment:return "评论数"
        }
    }

    // The server totals belong to the video across its parts. Prefer confirmed
    // changes from this login, never the user's personal coin or like state.
    func value(_ item:Media,reactions:VideoResponseState?,owner:Int?,session:UUID?) -> Int? {
        guard item.kind == .video else { return nil }
        var stats = item.actionStats
        if let reactions,reactions.target.matches(item,owner:owner,session:session),let current = reactions.stats {
            stats = current
        }
        let total:Int?
        switch self {
        case .like:total = stats?.like.intValue
        case .coin:total = stats?.coin.intValue
        case .favorite:total = stats?.favorite.intValue
        case .share:total = stats?.share.intValue
        case .comment:
            let reply = stats?.reply ?? .missing
            total = reply.kind == .missing ? item.commentCount : reply.intValue
        }
        guard let total,total >= 0 else { return nil }
        return total
    }
}
