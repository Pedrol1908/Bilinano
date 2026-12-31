// GPL-3.0 · OfflineEpisodeQueuePolicy, OfflineEpisodePickerSheet and resolveMultiPartRowTitle
import Foundation

enum OfflinePlaylistPolicy {
    // Same path can be reused by a new download. A stale selection or deletion
    // must never silently transfer to another copy of the episode.
    struct Copy: Hashable, Sendable {
        let id: String
        let bv: String
        let aid: Int
        let season: Int
        let separateAudio: Bool
        let bytes: Int64
        let created: Double?
        let videoBytes: Int64?
        let audioBytes: Int64?
        let quality: Int?

        init(_ row: SavedVideo) {
            id = row.id
            bv = row.item.bv
            aid = row.item.aid
            season = row.item.season
            separateAudio = row.separateAudio
            bytes = row.bytes
            created = row.createdAt
            videoBytes = row.resources?.videoTrackBytes
            audioBytes = row.resources?.audioTrackBytes
            quality = row.resources?.videoQuality
        }
    }

    static func matches(_ original: SavedVideo, _ current: SavedVideo) -> Bool {
        CacheJob.valid(original.item) && CacheJob.valid(current.item) && Copy(original) == Copy(current)
    }

    static func sameGroup(_ item: Media, _ current: Media) -> Bool {
        guard CacheJob.valid(item), CacheJob.valid(current) else { return false }
        if current.episode > 0 {
            guard item.episode > 0 else { return false }
            return current.season > 0 ? item.season == current.season : item.key == current.key
        }
        return item.episode == 0 && item.bv == current.bv
    }

    struct Lists: Sendable {
        var group: [SavedVideo] = []
        var all: [SavedVideo] = []
        var hasTabs: Bool { group.count > 1 && all.count > group.count }

        func displaysAll(_ requested: Bool) -> Bool {
            all.count > group.count && (group.count <= 1 || requested)
        }
    }

    static func build(current: SavedVideo, rows: [SavedVideo],
                      playable: (SavedVideo) -> Bool) -> Lists {
        guard CacheJob.valid(current.item) else { return Lists() }
        var copies: [String: SavedVideo] = [:]
        // SavedVideo.id uses ep+CID for PGC and BV+CID for UGC. Do not merge
        // a season episode into a similarly named ordinary video.
        for row in rows where CacheJob.valid(row.item) {
            if row.id == current.id && !matches(current, row) { continue }
            if let old = copies[row.id], (old.createdAt ?? 0) >= (row.createdAt ?? 0) { continue }
            if playable(row) { copies[row.id] = row }
        }
        guard copies[current.id] != nil else { return Lists() }
        let indexes = copies.mapValues { DownloadListRow(stored: $0).episodeSortIndex }
        let grouped = Set(copies.values.filter { sameGroup($0.item, current.item) }.map(\.id))
        func precedes(_ a: SavedVideo, _ b: SavedVideo, all: Bool) -> Bool {
            if all && grouped.contains(a.id) != grouped.contains(b.id) { return grouped.contains(a.id) }
            let lhs = indexes[a.id] ?? Int.max, rhs = indexes[b.id] ?? Int.max
            if lhs != rhs { return lhs < rhs }
            let first = a.createdAt ?? 0, second = b.createdAt ?? 0
            if first != second { return all ? first > second : first < second }
            if a.item.cid != b.item.cid { return a.item.cid < b.item.cid }
            return a.id < b.id
        }
        let group = copies.values.filter { grouped.contains($0.id) }.sorted { precedes($0, $1, all: false) }
        return Lists(group: group, all: copies.values.sorted { precedes($0, $1, all: true) })
    }

    static func searchable(_ rows: [SavedVideo]) -> Bool { rows.count > 6 }

    // Keep original indices for titles and scroll targets even during a search.
    static func visibleIndices(_ rows: [SavedVideo], query: String) -> [Int] {
        let token = query.trimmed
        guard searchable(rows), !token.isEmpty else { return Array(rows.indices) }
        return rows.indices.filter { index in
            let row = DownloadListRow(stored: rows[index])
            return row.bvid.range(of: token, options: .caseInsensitive) != nil ||
                PinyinMatch.matches(row.title, token) ||
                PinyinMatch.matches(row.episodeLabel ?? "", token) ||
                PinyinMatch.matches(DownloadList.multiPartTitle([row]), token)
        }
    }

    static func title(_ row: DownloadListRow, index: Int, collection: Bool) -> String {
        let title = row.title.trimmed
        let label = row.episodeLabel?.trimmed ?? ""
        if collection {
            // The saved title already contains its part label on iOS.
            if !title.isEmpty { return title }
            return label.isEmpty ? "第 \(index + 1) 集" : label
        }
        if !label.isEmpty { return label }
        let number = (1..<Int.max).contains(row.episodeSortIndex) ? row.episodeSortIndex : index + 1
        let prefix = "P\(number)"
        if title.isEmpty { return prefix }
        if title.range(of: "^[Pp][0-9]+\\b", options: .regularExpression) != nil { return title }
        return "\(prefix) · \(title)"
    }
}
