// GPL-3.0 · ListenVideoBlacklistStore, ListenVideoLibraryPolicy,
// VideoPlaybackPolicies and PlaylistManager (BiliPai 711).
import Foundation

enum ListenBlacklistPolicy {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        var bvid: String
        var title = ""
        var coverUrl = ""
        var owner = ""
        var addedAtMs: Int64 = 0
        var id: String { bvid }
    }

    // An unreadable optional blocklist must not invalidate the account's
    // unrelated bookmarks, notes, history or stored listening order.
    struct Store: Codable {
        let entries: [Entry]
        init(_ rows: [Entry]) { entries = ListenBlacklistPolicy.normalized(rows) }
        init(from decoder: Decoder) throws {
            self.init((try? [Entry](from: decoder)) ?? [])
        }
        func encode(to encoder: Encoder) throws { try entries.encode(to: encoder) }
    }

    // BV payloads are case sensitive, including inside the same collection.
    static func normalized(_ entries: [Entry]) -> [Entry] {
        var ordered = [String]()
        var latest = [String: Entry]()
        for raw in entries {
            let bv = raw.bvid.trimmed
            guard !bv.isEmpty else { continue }
            let old = latest[bv]
            if let old {
                guard raw.addedAtMs >= old.addedAtMs else { continue }
            } else { ordered.append(bv) }
            latest[bv] = Entry(bvid: bv, title: raw.title.trimmed.or(old?.title ?? ""),
                               coverUrl: raw.coverUrl.trimmed.or(old?.coverUrl ?? ""),
                               owner: raw.owner.trimmed.or(old?.owner ?? ""), addedAtMs: raw.addedAtMs)
        }
        return ordered.compactMap { latest[$0] }.sorted { $0.addedAtMs > $1.addedAtMs }
    }

    static func adding(_ entry: Entry, to entries: [Entry]) -> [Entry] {
        normalized(entries + [entry])
    }

    static func removing(_ bvid: String, from entries: [Entry]) -> [Entry] {
        let target = bvid.trimmed
        return target.isEmpty ? entries : entries.filter { $0.bvid.trimmed != target }
    }

    static func blocked(_ item: Media, ids: Set<String>, preserving current: String? = nil) -> Bool {
        let bv = item.bv.trimmed
        return !bv.isEmpty && bv != current?.trimmed && ids.contains(bv)
    }

    static func filtered(_ rows: [Media], ids: Set<String>, preserving current: String? = nil) -> [Media] {
        guard !ids.isEmpty else { return rows }
        return rows.filter { !blocked($0, ids: ids, preserving: current) }
    }

    // Author sections disappear when their last playable track is hidden.
    static func artists(_ rows: [Media], ids: Set<String>) -> [[Media]] {
        var unique = Set<String>()
        let tracks = filtered(rows, ids: ids).filter {
            !$0.bv.trimmed.isEmpty && $0.mid > 0 && unique.insert($0.bv.trimmed).inserted
        }
        let grouped = Dictionary(grouping: tracks, by: \.mid)
        var seen = Set<Int>()
        return tracks.compactMap { seen.insert($0.mid).inserted ? grouped[$0.mid] : nil }.sorted {
            ($0.first?.name ?? "").caseInsensitiveCompare($1.first?.name ?? "") == .orderedAscending
        }
    }

    // Only extend from uploads after the current one. A blocked video in the
    // tail must never inherit the explicit-current exception of a collection.
    static func collection(_ episodes: [Media], current: String, uploads: [Media] = [],
                           continueUploads: Bool = false, ids: Set<String>) -> [Media] {
        let visible = filtered(episodes, ids: ids, preserving: current).filter { !$0.bv.trimmed.isEmpty }
        guard continueUploads, !visible.isEmpty, !uploads.isEmpty else { return visible }
        var seen = Set(visible.map { $0.bv.trimmed })
        let start = uploads.firstIndex { $0.bv.trimmed == current.trimmed }.map { $0 + 1 } ?? 0
        return visible + uploads.dropFirst(start).filter { item in
            let bv = item.bv.trimmed
            return !bv.isEmpty && !ids.contains(bv) && seen.insert(bv).inserted
        }
    }

    struct Removal {
        let rows: [Media]
        let pending: String?
        let next: Media?
    }

    // A queue-row action keeps the exact current CID, even when it shares
    // the target BV. The explicit current action removes every copy, then
    // chooses the first survivor after the cursor, wrapping once if needed.
    static func remove(_ target: String, rows: [Media], current: String?, pending: String?,
                       includingCurrent: Bool) -> Removal? {
        let bv = target.trimmed
        guard !bv.isEmpty else { return nil }
        let position = rows.firstIndex { $0.key == current }
        if includingCurrent {
            guard let position, rows[position].bv.trimmed == bv else { return nil }
        }
        var remaining: [Media] = []
        var next: Media?
        for (index, item) in rows.enumerated() {
            if item.bv.trimmed == bv && (includingCurrent || item.key != current) { continue }
            if includingCurrent, next == nil, let position, index > position { next = item }
            remaining.append(item)
        }
        guard remaining.count < rows.count else { return nil }
        let keepPending = !includingCurrent && remaining.contains(where: { $0.key == pending })
        return Removal(rows: remaining, pending: keepPending ? pending : nil,
                       next: includingCurrent ? (next ?? remaining.first) : nil)
    }
}
