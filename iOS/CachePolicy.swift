// GPL-3.0 · DownloadAssetPolicy, DownloadQueuePolicy, DownloadResumePolicy and BatchDownloadSelectionPolicy
import Foundation

struct SavedVideo: Identifiable, Codable {
    let item: Media
    let separateAudio: Bool
    let bytes: Int64
    var resources: CacheInventory? = nil
    var createdAt: Double? = nil
    var id: String { item.key }
}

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
    var attempts:Int? = nil
    var notBefore:Double? = nil
    var createdAt:Double? = nil
    var id:String { item.key }
    var displayName:String { item.title + (item.cid > 0 ? " · \(item.cid)" : "") }
    var folderName:String { "pending-" + id }
    static func valid(_ media:Media) -> Bool {
        guard media.cid > 0,media.kind == .video,media.episode >= 0 else { return false }
        if media.episode > 0 { return true }
        return validBV(media.bv)
    }
    static func canPlayOnline(_ media:Media) -> Bool {
        valid(media) && media.episode == 0 && media.interactive != true
    }
    static func validBV(_ bv:String) -> Bool {
        bv.utf8.count == 12 && bv.range(of:"^BV[a-zA-Z0-9]{10}$",options:.regularExpression) != nil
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
    static func next(_ jobs:[Self],owner:Int,running:Set<String>,limit:Int = 2,now:Double = 0) -> [Self] {
        Array(jobs.filter { $0.state == .queued && $0.owner == owner && !running.contains($0.id) && ($0.notBefore ?? 0) <= now }
            .prefix(max(0,min(4,limit) - running.count)))
    }
}

// FeedBatchDownload. Probe one part per distinct BV and keep the display
// order even when details arrive out of order. Never store the stream URLs.
struct FeedCacheRequest:Identifiable,Sendable {
    let id = UUID()
    let owner:Int
    let videos:[Media]
    init(owner:Int,items:[Media]) {
        self.owner = owner
        videos = items.filter { row in
            row.kind == .video && row.episode == 0 && row.excludedFromBatch != true && CacheJob.validBV(row.bv)
        }.distinct()
    }
    struct Probe:Sendable {
        let bv:String
        var parts:[Media] = []
        var qualities = Set<Int>()
        var issue:String?
        var restricted = false
    }
    struct Selection {
        let items:[Media]
        let qualities:[Int]
        let preferred:Int?
        let failures:[String]
    }
    func selection(_ replies:[String:Probe]) -> Selection {
        var seen = Set<String>(), options = Set<Int>(), shared:Set<Int>?
        var items:[Media] = [], failures:[String] = []
        for video in videos {
            guard let reply = replies[video.bv],reply.bv == video.bv else { continue }
            let supported = reply.qualities.filter { Pai.quality[$0] != nil }
            let rows = reply.parts.filter { $0.bv == video.bv && $0.episode == 0 && CacheJob.valid($0) }
            guard !rows.isEmpty,!supported.isEmpty,reply.issue == nil else {
                failures.append(video.title.or(video.bv) + " · " + (reply.issue ?? "没有可用的分集或画质"))
                continue
            }
            items += rows.filter { seen.insert($0.key).inserted }
            options.formUnion(supported)
            shared = shared?.intersection(supported) ?? supported
        }
        return Selection(items:items,qualities:options.sorted(by:>),preferred:shared?.max() ?? options.max(),failures:failures)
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
    var chapters:[Chapter]?
    var hasSponsorSnapshot:Bool?
    var sponsorRevision:UUID?
    var sponsorBytes:Int64?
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
    var cloudSegments:Set<Int>?
    var expected = 0
    var size:Int64 = 0
    var summary:String {
        var label = [codecLabel,audioLabel].compactMap { $0 }.map { " · " + $0 }.joined()
        if let chapters,!chapters.isEmpty { label += " · \(chapters.count) 章" }
        if hasSponsorSnapshot == true { label += " · 已存空降数据" }
        if requested.captions {
            if let count = expectedCaptions, count > 0 { label += " · 字幕 \(availableCaptions.count)/\(count) 轨" }
            else { label += captions ? " · 有字幕" : " · 未取得字幕" }
        }
        if requested.danmaku {
            label += " · 弹幕 \(segments.count)/\(expected) 段"
            if let cloudSegments,!cloudSegments.isEmpty { label += " · 云权重 \(cloudSegments.count) 段" }
        }
        return label
    }
    static func count(duration:Int) -> Int {
        (min(max(duration,1),86400) + 359) / 360
    }
    static func file(_ index:Int,weighted:Bool = false) -> String {
        weighted ? "dm-cloud-\(index).pb" : "dm-\(index).pb"
    }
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
