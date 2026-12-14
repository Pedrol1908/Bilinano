// GPL-3.0 · HistoryFilterPolicy: content filters for the watch history list.
import Foundation

enum HistoryContentFilter: String, CaseIterable, Hashable, Sendable {
    case all, video, pgc, live, article

    var label: String {
        switch self {
        case .all: return "全部"
        case .video: return "视频"
        case .pgc: return "番剧"
        case .live: return "直播"
        case .article: return "专栏"
        }
    }

    // resolveHistoryListType: only these filters ask the server for a type.
    var listType: String? {
        switch self {
        case .all, .pgc: return nil
        case .video: return "archive"
        case .live: return "live"
        case .article: return "article"
        }
    }
}

enum HistoryFilter {
    // filterHistoryItemsByContent: PGC, LIVE and ARTICLE match themselves; everything
    // else (cheese, archive, unknown, missing) counts as video.
    static func kind(_ item: Media) -> HistoryContentFilter {
        switch item.kind {
        case .season: return .pgc
        case .live: return .live
        case .video, .user: return .video
        }
    }

    static func matches(_ item: Media, filter: HistoryContentFilter) -> Bool {
        if filter == .all { return true }
        return kind(item) == filter
    }

    static func apply(_ items: [Media], filter: HistoryContentFilter) -> [Media] {
        if filter == .all { return items }
        return items.filter { kind($0) == filter }
    }

    // shouldLoadMoreHistoryFilterResults: a filtered empty page keeps paging.
    static func shouldLoadMore(filter: HistoryContentFilter, filtered: Int, hasMore: Bool, loading: Bool) -> Bool {
        filter != .all && filtered == 0 && hasMore && !loading
    }
}
