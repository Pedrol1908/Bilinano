// GPL-3.0 · BangumiReviewRepository, BangumiReviewModels
import Foundation

enum BangumiFollowStatus: Int, CaseIterable, Sendable {
    case want = 1, watching = 2, watched = 3
    var label: String {
        switch self {
        case .want: return "想看"
        case .watching: return "在看"
        case .watched: return "看过"
        }
    }
    static func label(_ raw: Int) -> String {
        BangumiFollowStatus(rawValue: raw)?.label ?? "已追"
    }
}

enum BangumiReviewType: String, Sendable {
    case short, long
    var endpoint: Endpoint { self == .short ? .getBangumiShortReviews : .getBangumiLongReviews }
}

struct BangumiReviewPage: Sendable {
    let items: [Wire]
    let next: String
    let count: Int
    let more: Bool
}

enum BangumiReviewRules {
    // postShortReview and modifyShortReview clamp the score and trim the text.
    static func clampScore(_ value: Int) -> Int { min(10, max(2, value)) }
    static func text(_ value: String) -> String { value.trimmed }

    // A page continues only when it has rows, a next cursor, and that cursor moves.
    static func page(_ data: Wire, cursor: String) -> BangumiReviewPage {
        let items = data["list"].list
        let next = data["next"].text
        let count = data["count"].int != 0 ? data["count"].int : data["total"].int
        return BangumiReviewPage(items: items, next: next, count: count,
                                 more: !items.isEmpty && !next.isEmpty && next != cursor)
    }

    // Both reaction endpoints carry review_type 2.
    static func likeFields(mediaID: Int, reviewID: Int, csrf: String) -> [String: String] {
        ["media_id": String(mediaID), "review_type": "2", "review_id": String(reviewID), "csrf": csrf]
    }

    static func postFields(mediaID: Int, score: Int, content: String,
                           shareFeed: Bool, csrf: String) -> [String: String] {
        ["media_id": String(mediaID), "score": String(clampScore(score)), "content": text(content),
         "share_feed": shareFeed ? "1" : "0", "csrf": csrf]
    }

    static func modifyFields(mediaID: Int, reviewID: Int, score: Int,
                             content: String, csrf: String) -> [String: String] {
        ["media_id": String(mediaID), "review_id": String(reviewID),
         "score": String(clampScore(score)), "content": text(content), "csrf": csrf]
    }

    static func deleteFields(mediaID: Int, reviewID: Int, csrf: String) -> [String: String] {
        ["media_id": String(mediaID), "review_id": String(reviewID), "csrf": csrf]
    }
}
