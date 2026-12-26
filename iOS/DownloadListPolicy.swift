// GPL-3.0 · DownloadListQueryPolicy, OfflineEpisodeQueuePolicy and PinyinUtils
import Foundation

enum DownloadStatus: String, CaseIterable, Sendable {
    case queued, pending, downloading, merging, completed, failed, paused
}

enum DownloadListFilterMode: String, CaseIterable, Hashable, Sendable {
    case all, inProgress, completed, groups, audioOnly

    var label: String {
        switch self {
        case .all: return "全部"
        case .inProgress: return "进行中"
        case .completed: return "已完成"
        case .groups: return "合集/分P"
        case .audioOnly: return "纯音频"
        }
    }
}

enum DownloadListSortOrder: String, CaseIterable, Hashable, Sendable {
    case recentFirst, oldestFirst, sizeDesc, durationDesc, titleAsc, statusFirst

    var storageKey: String {
        switch self {
        case .recentFirst: return "recent_first"
        case .oldestFirst: return "oldest_first"
        case .sizeDesc: return "size_desc"
        case .durationDesc: return "duration_desc"
        case .titleAsc: return "title_asc"
        case .statusFirst: return "status_first"
        }
    }

    var label: String {
        switch self {
        case .recentFirst: return "最近缓存"
        case .oldestFirst: return "最早缓存"
        case .sizeDesc: return "文件从大到小"
        case .durationDesc: return "时长从长到短"
        case .titleAsc: return "标题 A-Z"
        case .statusFirst: return "下载中优先"
        }
    }

    static func fromStorageKey(_ raw: String?) -> DownloadListSortOrder {
        guard let raw else { return .recentFirst }
        return allCases.first { $0.storageKey == raw } ?? .recentFirst
    }
}

// One row of the download list. Built from a queued job or a finished file.
struct DownloadListRow: Equatable, Sendable {
    let id: String
    let title: String
    let ownerName: String
    let episodeLabel: String?
    let groupTitle: String?
    let groupKey: String?
    let bvid: String
    let cid: Int
    let qualityDesc: String
    let isAudioOnly: Bool
    let duration: Int
    let createdAt: Double
    let episodeSortIndex: Int
    let episodeCount: Int
    let seasonID: Int
    let isCourse: Bool
    let status: DownloadStatus
    let fileSize: Int64
    let downloadedSize: Int64
    let assetBytes: Int64
    let position: Int
    let playedAt: Double

    var isComplete: Bool { status == .completed }

    init(id: String, title: String, ownerName: String = "", episodeLabel: String? = nil,
         groupTitle: String? = nil, groupKey: String? = nil, bvid: String = "", cid: Int = 0,
         qualityDesc: String = "", isAudioOnly: Bool = false, duration: Int = 0, createdAt: Double = 0,
         episodeSortIndex: Int = 0, episodeCount: Int = 1, seasonID: Int = 0, isCourse: Bool = false,
         status: DownloadStatus = .completed, fileSize: Int64 = 0, downloadedSize: Int64 = 0,
         assetBytes: Int64 = 0, position: Int = 0, playedAt: Double = 0) {
        self.id = id
        self.title = title
        self.ownerName = ownerName
        self.episodeLabel = episodeLabel
        self.groupTitle = groupTitle
        self.groupKey = groupKey
        self.bvid = bvid
        self.cid = cid
        self.qualityDesc = qualityDesc
        self.isAudioOnly = isAudioOnly
        self.duration = duration
        self.createdAt = createdAt
        self.episodeSortIndex = episodeSortIndex
        self.episodeCount = episodeCount
        self.seasonID = seasonID
        self.isCourse = isCourse
        self.status = status
        self.fileSize = fileSize
        self.downloadedSize = downloadedSize
        self.assetBytes = assetBytes
        self.position = position
        self.playedAt = playedAt
    }
}

// PinyinUtils: Chinese text, full pinyin and initials in one comparison.
enum PinyinMatch {
    private static var indexes: [String: (full: String, initials: String)] = [:]

    static func matches(_ text: String, _ query: String) -> Bool {
        let token = query.trimmed
        if token.isEmpty { return true }
        if text.range(of: token, options: .caseInsensitive) != nil { return true }
        let index = pinyin(text)
        return index.full.range(of: token, options: .caseInsensitive) != nil ||
            index.initials.range(of: token, options: .caseInsensitive) != nil
    }

    static func pinyin(_ text: String) -> (full: String, initials: String) {
        if let hit = indexes[text] { return hit }
        var full = "", initials = ""
        for character in text {
            if let syllable = syllable(character) {
                full += syllable
                if let first = syllable.first { initials.append(first) }
            } else {
                full.append(character)
                initials.append(character)
            }
        }
        indexes[text] = (full, initials)
        return (full, initials)
    }

    private static func syllable(_ character: Character) -> String? {
        let text = String(character)
        guard let latin = text.applyingTransform(.mandarinToLatin, reverse: false),
              let plain = latin.applyingTransform(.stripDiacritics, reverse: false) else { return nil }
        let value = plain.trimmed.replacingOccurrences(of: " ", with: "").lowercased()
        return value.isEmpty ? nil : value
    }
}

enum DownloadListEntry: Equatable, Sendable {
    case single(DownloadListRow)
    case group(bvid: String, title: String, rows: [DownloadListRow], key: String, isCollection: Bool, badge: String)

    var key: String {
        switch self {
        case .single(let row): return row.id
        case .group(_, _, _, let key, _, _): return "group_" + key
        }
    }

    var badge: String? {
        guard case .group(_, _, _, _, _, let badge) = self else { return nil }
        return badge
    }

    var rows: [DownloadListRow] {
        switch self {
        case .single(let row): return [row]
        case .group(_, _, let rows, _, _, _): return rows
        }
    }
}

enum DownloadList {
    // resolveDownloadTaskSortSizeBytes
    static func sortSizeBytes(_ row: DownloadListRow) -> Int64 {
        if row.fileSize > 0 { return row.fileSize }
        return max(row.downloadedSize, row.assetBytes, 0)
    }

    // resolveDownloadStatusSortRank
    static func statusRank(_ status: DownloadStatus) -> Int {
        switch status {
        case .downloading, .merging: return 0
        case .queued, .pending: return 1
        case .paused: return 2
        case .failed: return 3
        case .completed: return 4
        }
    }

    // resolveOfflineEpisodeSortIndex: label first, then the title.
    static func episodeIndex(_ label: String?, title: String) -> Int {
        let candidates = [label ?? "", title]
        for text in candidates {
            let value = episodeIndex(text)
            if value != Int.max { return value }
        }
        return Int.max
    }

    static func episodeIndex(_ text: String) -> Int {
        let trimmed = text.trimmed
        if let range = trimmed.range(of:"^[Pp][0-9]+\\b",options:.regularExpression) {
            let digits = trimmed[range].filter(\.isNumber)
            if let value = Int(digits), value > 0 { return value }
        }
        if let range = trimmed.range(of: "第\\s*(\\d+)\\s*[集话讲章回期]", options: .regularExpression) {
            let digits = trimmed[range].filter(\.isNumber)
            if let value = Int(digits), value > 0 { return value }
        }
        if let range = trimmed.range(of: "\\b[Ee][Pp]?\\s*(\\d+)\\b", options: .regularExpression) {
            let digits = trimmed[range].filter(\.isNumber)
            if let value = Int(digits), value > 0 { return value }
        }
        return Int.max
    }

    // matchesDownloadTaskQuery: every whitespace separated token must match.
    static func matches(_ row: DownloadListRow, query: String) -> Bool {
        let tokens = query.trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.isEmpty { return true }
        return tokens.allSatisfy { matches(row, token: $0) }
    }

    static func matches(_ row: DownloadListRow, token: String) -> Bool {
        if PinyinMatch.matches(row.title, token) { return true }
        if !row.ownerName.trimmed.isEmpty, PinyinMatch.matches(row.ownerName, token) { return true }
        if let label = row.episodeLabel, !label.trimmed.isEmpty, PinyinMatch.matches(label, token) { return true }
        if let group = row.groupTitle, !group.trimmed.isEmpty, PinyinMatch.matches(group, token) { return true }
        if row.bvid.range(of: token, options: .caseInsensitive) != nil { return true }
        if !row.qualityDesc.isEmpty, row.qualityDesc.range(of: token, options: .caseInsensitive) != nil { return true }
        if row.isAudioOnly,
           PinyinMatch.matches("音频", token) || "audio".range(of: token, options: .caseInsensitive) != nil {
            return true
        }
        return false
    }

    static func filterAndSort(_ rows: [DownloadListRow], query: String, order: DownloadListSortOrder) -> [DownloadListRow] {
        let matched = query.trimmed.isEmpty ? rows : rows.filter { matches($0, query: query) }
        if matched.count <= 1 { return matched }
        return matched.sorted { precedes($0, $1, by: order) }
    }

    static func precedes(_ a: DownloadListRow, _ b: DownloadListRow, by order: DownloadListSortOrder) -> Bool {
        switch order {
        case .recentFirst:
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            if a.episodeSortIndex != b.episodeSortIndex { return a.episodeSortIndex < b.episodeSortIndex }
            return a.id < b.id
        case .oldestFirst:
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            if a.episodeSortIndex != b.episodeSortIndex { return a.episodeSortIndex < b.episodeSortIndex }
            return a.id < b.id
        case .sizeDesc:
            let left = sortSizeBytes(a), right = sortSizeBytes(b)
            if left != right { return left > right }
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return a.id < b.id
        case .durationDesc:
            if a.duration != b.duration { return a.duration > b.duration }
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return a.id < b.id
        case .titleAsc:
            let left = titleOrder(a.title, b.title)
            if left != 0 { return left < 0 }
            if a.episodeSortIndex != b.episodeSortIndex { return a.episodeSortIndex < b.episodeSortIndex }
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return a.id < b.id
        case .statusFirst:
            let left = statusRank(a.status), right = statusRank(b.status)
            if left != right { return left < right }
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            if a.episodeSortIndex != b.episodeSortIndex { return a.episodeSortIndex < b.episodeSortIndex }
            return a.id < b.id
        }
    }

    static func titleOrder(_ a: String, _ b: String) -> Int {
        let result = a.trimmed.compare(b.trimmed, options: [], range: nil, locale: Locale(identifier: "zh_Hans"))
        if result == .orderedAscending { return -1 }
        if result == .orderedDescending { return 1 }
        return 0
    }

    // resolveDownloadGroupBucketKey
    static func groupBucketKey(_ row: DownloadListRow) -> String? {
        let explicit = row.groupKey?.trimmed ?? ""
        let base: String
        if !explicit.isEmpty {
            base = explicit
        } else {
            let bvid = row.bvid.trimmed
            if bvid.isEmpty { return nil }
            base = "bvid:" + bvid
        }
        if row.isAudioOnly, !base.hasSuffix(":audio"), !base.hasPrefix("bangumi-audio:") { return base + ":audio" }
        return base
    }

    // resolveMultiPartGroupTitle
    static func multiPartTitle(_ rows: [DownloadListRow]) -> String {
        if let explicit = rows.compactMap({ $0.groupTitle?.trimmed }).first(where: { !$0.isEmpty }) { return explicit }
        guard let first = rows.first else { return "" }
        let raw = first.title.trimmed
        let label = first.episodeLabel?.trimmed ?? ""
        if !label.isEmpty {
            for separator in [" - ", " · "] {
                let suffix = separator + label
                if raw.hasSuffix(suffix), raw.count > suffix.count {
                    return String(raw.dropLast(suffix.count)).trimmed
                }
            }
        }
        return raw
    }

    // buildDownloadListEntries: one card per single part, one group for a collection.
    static func buildEntries(_ rows: [DownloadListRow], groupMultiPart: Bool) -> [DownloadListEntry] {
        guard groupMultiPart, rows.count > 1 else { return rows.map { DownloadListEntry.single($0) } }
        var buckets: [String: [DownloadListRow]] = [:]
        for row in rows {
            guard let key = groupBucketKey(row) else { continue }
            buckets[key, default: []].append(row)
        }
        var emitted = Set<String>()
        var entries: [DownloadListEntry] = []
        for row in rows {
            guard let key = groupBucketKey(row) else {
                entries.append(.single(row))
                continue
            }
            let bucket = buckets[key] ?? []
            if bucket.count <= 1 {
                entries.append(.single(row))
                continue
            }
            if !emitted.insert(key).inserted { continue }
            let parts = bucket.sorted { partPrecedes($0, $1) }
            let bvids = Set(parts.map { $0.bvid.trimmed }.filter { !$0.isEmpty })
            let collection = bvids.count > 1 || key.hasPrefix("ugc:") || key.hasPrefix("course:") ||
                key.hasPrefix("bangumi-audio:") || parts.contains { $0.isCourse || $0.seasonID > 0 }
            let badge: String
            if parts.allSatisfy({ $0.isAudioOnly }) {
                badge = "音频"
            } else if parts.contains(where: { $0.isCourse }) {
                badge = "课程"
            } else if parts.contains(where: { $0.seasonID > 0 }) {
                badge = "剧集"
            } else if collection {
                badge = "合集"
            } else {
                badge = "分P"
            }
            entries.append(.group(bvid: parts.first?.bvid.trimmed ?? "", title: multiPartTitle(parts),
                                  rows: parts, key: key, isCollection: collection, badge: badge))
        }
        return entries
    }

    static func partPrecedes(_ a: DownloadListRow, _ b: DownloadListRow) -> Bool {
        let left = episodeIndex(a.episodeLabel, title: a.title), right = episodeIndex(b.episodeLabel, title: b.title)
        if left != right { return left < right }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        if a.cid != b.cid { return a.cid < b.cid }
        return a.id < b.id
    }

    // filterDownloadListEntries
    static func filterEntries(_ entries: [DownloadListEntry], mode: DownloadListFilterMode, allRows: [DownloadListRow]) -> [DownloadListEntry] {
        switch mode {
        case .all:
            return entries
        case .inProgress:
            return entries.filter { $0.rows.contains { !$0.isComplete } }
        case .completed:
            return entries.filter { $0.rows.contains { $0.isComplete } }
        case .groups:
            var counts: [String: Int] = [:]
            for row in allRows {
                guard let key = groupBucketKey(row) else { continue }
                counts[key, default: 0] += 1
            }
            return entries.filter { entry in
                if case .group = entry { return true }
                return entry.rows.contains { row in
                    let key = groupBucketKey(row)
                    let collectionKey = !row.isAudioOnly && key != nil &&
                        ((key ?? "").hasPrefix("ugc:") || (key ?? "").hasPrefix("season:") || (key ?? "").hasPrefix("collection:"))
                    return row.episodeCount > 1 || row.seasonID > 0 || row.episodeSortIndex > 1 ||
                        (counts[key ?? ""] ?? 0) > 1 || collectionKey
                }
            }
        case .audioOnly:
            return entries.filter { $0.rows.contains { $0.isAudioOnly } }
        }
    }

    // resolveDownloadSelectionAllToggle
    static func allToggle(visible: Set<String>, selected: Set<String>) -> Set<String> {
        if visible.isEmpty { return selected }
        if visible.isSubset(of: selected) { return selected.subtracting(visible) }
        return selected.union(visible)
    }

    // resolveMostRecentOfflineResumeTask
    static func mostRecentResume(_ rows: [DownloadListRow], minPosition: Int = 5_000, playable: (DownloadListRow) -> Bool) -> DownloadListRow? {
        rows.filter { $0.isComplete && $0.position > minPosition && playable($0) }
            .sorted { a, b in
                if a.playedAt != b.playedAt { return a.playedAt > b.playedAt }
                if a.position != b.position { return a.position > b.position }
                return a.createdAt > b.createdAt
            }
            .first
    }

    static func status(_ state: CacheJob.State) -> DownloadStatus {
        switch state {
        case .queued: return .queued
        case .active: return .downloading
        case .paused: return .paused
        case .failed: return .failed
        }
    }

    // The offline page offers the cached video that was watched the furthest.
    static func offlineResume(_ stored: [SavedVideo], position: (SavedVideo) -> Int) -> SavedVideo? {
        let rows = stored.map { DownloadListRow(stored: $0, position: max(0, position($0))) }
        guard let pick = mostRecentResume(rows, playable: { row in stored.contains { $0.id == row.id } }) else {
            return nil
        }
        return stored.first { $0.id == pick.id }
    }

    static func rows(jobs: [CacheJob], stored: [SavedVideo], position: (String) -> Int = { _ in 0 }) -> [DownloadListRow] {
        jobs.map { DownloadListRow(job: $0, position: position($0.id)) } +
            stored.map { DownloadListRow(stored: $0, position: position($0.id)) }
    }
}

extension DownloadListRow {
    init(job: CacheJob, position: Int = 0, playedAt: Double = 0) {
        let parts = job.item.title.components(separatedBy: " · ")
        let label = parts.count > 1 ? parts.last : nil
        self.init(id: job.id, title: job.item.title, ownerName: job.item.name, episodeLabel: label,
                  groupTitle: nil, groupKey: nil, bvid: job.item.bv, cid: job.item.cid,
                  qualityDesc: Pai.quality[job.quality] ?? "", isAudioOnly: false, duration: job.item.duration,
                  createdAt: job.createdAt ?? 0, episodeSortIndex: DownloadList.episodeIndex(label, title: job.item.title),
                  episodeCount: 1, seasonID: 0, isCourse: false, status: DownloadList.status(job.state),
                  fileSize: job.total, downloadedSize: job.offset, assetBytes: 0,
                  position: position, playedAt: playedAt)
    }

    init(stored: SavedVideo, position: Int = 0, playedAt: Double = 0) {
        let parts = stored.item.title.components(separatedBy: " · ")
        let label = parts.count > 1 ? parts.last : nil
        self.init(id: stored.id, title: stored.item.title, ownerName: stored.item.name, episodeLabel: label,
                  groupTitle: nil, groupKey: nil, bvid: stored.item.bv, cid: stored.item.cid,
                  qualityDesc: Pai.quality[stored.resources?.videoQuality ?? 0] ?? "", isAudioOnly: false,
                  duration: stored.item.duration, createdAt: stored.createdAt ?? 0,
                  episodeSortIndex: DownloadList.episodeIndex(label, title: stored.item.title),
                  episodeCount: 1, seasonID: 0, isCourse: false, status: .completed,
                  fileSize: stored.bytes, downloadedSize: stored.bytes, assetBytes: 0,
                  position: position, playedAt: playedAt)
    }
}
