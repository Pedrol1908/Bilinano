// GPL-3.0 · DownloadAssetPolicy, DownloadQueuePolicy, DownloadResumePolicy and BatchDownloadSelectionPolicy
import Foundation

struct CacheJob: Identifiable,Codable,Sendable {
    enum State:String,Codable { case queued,active,paused,failed }
    let item:Media
    let owner:Int
    let quality:Int
    var resources: CacheOptions? = nil
    var state = State.queued
    var issue = ""
    var track = ""
    var offset:Int64 = 0
    var total:Int64 = 0
    var id:String { item.key }
    var displayName:String { item.title + (item.cid > 0 ? " · \(item.cid)" : "") }
    var folderName:String { "pending-" + id }
    static func valid(_ media:Media) -> Bool {
        guard media.cid > 0,media.kind == .video,media.episode >= 0 else { return false }
        if media.episode > 0 { return true }
        return media.bv.range(of:"^BV[a-zA-Z0-9]{10}$",options:.regularExpression) != nil && media.bv.utf8.count == 12
    }
    static func candidates(_ media:Media,parts:[Part]) -> [Media] {
        guard media.episode == 0 && parts.count > 1 else { return valid(media) ? [media] : [] }
        var seen = Set<Int>()
        return parts.compactMap { part in
            var row = media
            row.cid = part.id; row.title = media.title + " · " + part.title
            row.progress = 0; row.duration = part.duration; row.viewedAt = 0
            return valid(row) && seen.insert(row.cid).inserted ? row : nil
        }
    }
    static func next(_ jobs:[Self],owner:Int,running:Set<String>,limit:Int = 2) -> [Self] {
        Array(jobs.filter { $0.state == .queued && $0.owner == owner && !running.contains($0.id) }
            .prefix(max(0,min(4,limit) - running.count)))
    }
}

struct ChunkRange:Equatable {
    let first,last,total:Int64
    static let size:Int64 = 8*1024*1024
    static func parse(_ header:String?, offset:Int64, bytes:Int64) throws -> Self {
        guard offset >= 0, bytes > 0, let header,header.lowercased().hasPrefix("bytes ") else { throw Failure("未收到字节范围") }
        let pieces = header.dropFirst(6).split(separator:"/",omittingEmptySubsequences:false)
        let range = pieces.first?.split(separator:"-",omittingEmptySubsequences:false) ?? []
        guard pieces.count == 2, range.count == 2, let first = Int64(range[0]),let last = Int64(range[1]),
              let total = Int64(pieces[1]), first == offset, last >= first, total > last, total <= 1_099_511_627_776,
              last - first + 1 == bytes, bytes <= size else { throw Failure("服务器返回的缓存分段不完整") }
        return Self(first:first,last:last,total:total)
    }
}

struct CacheIdentity:Codable,Equatable {
    let path:String
    let entity:String
    let length:Int64
    func resume(_ url:URL, bytes:Int64) -> Bool {
        // Never join unrelated variants of the same part, or append to unvalidated partial files.
        path == url.path && length > 0 && length <= 1_099_511_627_776 && bytes > 0 && bytes <= length &&
            (bytes == length || !entity.isEmpty)
    }
}

struct CacheOptions: Codable,Sendable {
    var captions = false
    var danmaku = false
    var preference:TrackPreference? = nil
}

struct CacheInventory: Codable,Sendable {
    let requested: CacheOptions
    var captions = false
    var captionTracks:[CaptionTrack]?
    var expectedCaptions:Int?
    var audioLabel:String?
    var codecLabel:String?
    var videoQuality:Int?
    var availableCaptions:[CaptionTrack] {
        guard captions else { return [] }
        return captionTracks ?? [.legacy]
    }
    var segments = Set<Int>()
    var expected = 0
    var size:Int64 = 0
    var summary:String {
        var label = [codecLabel,audioLabel].compactMap { $0 }.map { " · " + $0 }.joined()
        if requested.captions {
            if let count = expectedCaptions, count > 0 { label += " · 字幕 \(availableCaptions.count)/\(count) 轨" }
            else { label += captions ? " · 有字幕" : " · 未取得字幕" }
        }
        if requested.danmaku { label += " · 弹幕 \(segments.count)/\(expected) 段" }
        return label
    }
    static func count(duration:Int) -> Int {
        (min(max(duration,1),86400) + 359) / 360
    }
    static func file(_ index:Int) -> String { "dm-\(index).pb" }
    static func subtitleFile(_ index:Int) -> String { index == 0 ? "subtitles.json" : "subtitle-\(index).json" }
    static func filter(_ lines:[Subtitle]) -> [Subtitle] {
        lines.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 &&
            $0.end > $0.start && !$0.text.trimmed.isEmpty }.sorted { $0.start < $1.start }
    }
}

enum OfflineParts {
    static func position(_ value:String) -> Int {
        let label = value.components(separatedBy:" · ").last ?? value
        guard let start = label.range(of:"^\\s*[Pp][0-9]+\\b",options:.regularExpression) else { return Int.max }
        return Int(label[start].filter(\.isNumber)) ?? Int.max
    }
    static func group(_ current:Media,all:[Media]) -> [Part] {
        guard current.episode == 0,!current.bv.isEmpty else { return [] }
        var seen = Set<Int>()
        return all.filter {
            $0.episode == 0 && $0.bv == current.bv && $0.cid > 0 && seen.insert($0.cid).inserted
        }.map { Part(id:$0.cid,title:$0.title.components(separatedBy:" · ").last ?? $0.title,duration:$0.duration) }
        .sorted { (position($0.title),$0.id) < (position($1.title),$1.id) }
    }
}
