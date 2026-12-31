// GPL-3.0 · DownloadAssetPolicy, DownloadQueuePolicy, DownloadResumePolicy and BatchDownloadSelectionPolicy
import Foundation

struct SavedVideo: Identifiable, Codable, Sendable {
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

// PlaybackTransportDataSource.playbackEndOfInput. Never turn a short
// response into an authoritative new length, even when the server ignores
// If-Range and replies 200 instead of 206.
enum CachedMediaBoundary {
    enum Problem:Error { case changed, incomplete }
    static let maximum:Int64 = 1_099_511_627_776
    static func total(status:Int,declared:String?,expected:Int64,received:Int64,range:String?,
                      encoding:String?,offset:Int64,upper:Int64,previous:CacheIdentity?,entity:String) throws -> Int64 {
        guard received > 0,received <= maximum,offset >= 0,upper >= offset,
              (encoding?.trimmingCharacters(in:.whitespaces).lowercased() ?? "identity") == "identity",
              expected < 0 || expected == received else { throw Problem.incomplete }
        if let declared {
            let value = declared.trimmingCharacters(in:.whitespaces)
            guard value.utf8.allSatisfy({ (48...57).contains($0) }),Int64(value) == received else {
                throw Problem.incomplete
            }
        }
        let changed = previous.map { !$0.entity.isEmpty && !entity.isEmpty && $0.entity != entity } ?? false
        if status == 200 {
            guard range == nil else { throw Problem.incomplete }
            if let previous,previous.length != received {
                // Only an independently framed full replacement may change
                // the old length. A missing validator is not a new entity.
                guard changed,declared != nil || expected >= 0 else { throw Problem.incomplete }
            }
            return received
        }
        guard status == 206,let bytes = try? ChunkRange.parse(range,offset:offset,bytes:received),
              bytes.last <= upper else { throw Problem.incomplete }
        if let previous {
            if changed { throw Problem.changed }
            guard previous.entity == entity,previous.length == bytes.total else { throw Problem.incomplete }
        }
        return bytes.total
    }

    // A complete-looking .m4s can contain a readable moov and a short mdat.
    // Inspect only ISO BMFF top-level boundaries and flat segment indexes.
    // Unrecognized formats, I/O errors and open-ended boxes are not proof of
    // truncation. Leave those to AVFoundation's existing track validation.
    private static func number(_ bytes:[UInt8],_ start:Int,_ count:Int) -> UInt64 {
        bytes[start..<(start+count)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
    private static func shortIndex(_ bytes:[UInt8],remaining:UInt64) -> Bool {
        guard bytes.count >= 24,bytes[0] <= 1 else { return false }
        let wide = bytes[0] == 1
        let end = wide ? 28 : 20
        guard bytes.count >= end + 4 else { return false }
        let entries = Int(number(bytes,end+2,2))
        guard entries > 0,bytes.count == end + 4 + entries * 12 else { return false }
        let offset = number(bytes,wide ? 20 : 16,wide ? 8 : 4)
        var required:UInt64 = 0
        for index in 0..<entries {
            let reference = number(bytes,end+4+index*12,4)
            guard reference > 0,reference < 0x80000000 else { return false }
            required += reference
        }
        return offset > remaining || required > remaining - offset
    }
    static func truncated(total:Int64,read:(UInt64,Int) throws -> Data) rethrows -> Bool {
        guard total >= 8,total <= maximum else { return false }
        let length = UInt64(total)
        var cursor:UInt64 = 0
        for _ in 0..<512 {
            let remaining = length - cursor
            guard remaining >= 8 else { break }
            let head = Array(try read(cursor,16))
            guard head.count >= 8 else { break }
            let type = String(decoding:head[4..<8],as:UTF8.self)
            guard ["ftyp","styp","sidx","moov","moof","mdat","free","skip","wide","emsg","prft","mfra","uuid"].contains(type) else { break }
            var size = number(head,0,4)
            if size == 0 { break }
            let header:UInt64 = size == 1 ? 16 : 8
            if size == 1 {
                guard head.count >= 16 else { return remaining < 16 }
                size = number(head,8,8)
            }
            guard size >= header else { break }
            if size > remaining { return true }
            if type == "sidx",size <= 1_048_576 {
                let count = Int(size-header)
                let index = Array(try read(cursor+header,count))
                if index.count == count,shortIndex(index,remaining:remaining-size) { return true }
            }
            cursor += size
        }
        return false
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
    var requested: CacheOptions
    var captions = false
    var chapters:[Chapter]?
    var hasSponsorSnapshot:Bool?
    var sponsorRevision:UUID?
    var sponsorBytes:Int64?
    var captionTracks:[CaptionTrack]?
    var expectedCaptions:Int?
    // Absent on legacy caches whose subtitle files sit next to the video.
    var captionRevision:UUID?
    var captionBytes:Int64?
    var audioLabel:String?
    var codecLabel:String?
    var videoQuality:Int?
    // Optional for downloads made before per-track lengths were recorded.
    var videoTrackBytes:Int64?
    var audioTrackBytes:Int64?
    var availableCaptions:[CaptionTrack] {
        guard captions else { return [] }
        return captionTracks ?? [.legacy]
    }
    var segments = Set<Int>()
    var cloudSegments:Set<Int>?
    var specialDanmaku:[SpecialDanmakuPolicy.Asset]?
    var expectedSpecial:Int?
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
            if let expectedSpecial,expectedSpecial > 0 {
                label += " · 高级弹幕 \(specialDanmaku?.count ?? 0)/\(expectedSpecial) 份"
            }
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

// DownloadManager.refreshTaskSubtitle / installLocalSubtitles. Only replace
// the subtitle asset, keeping media, chapters and every other asset intact.
enum OfflineCaptionPolicy {
    static func directory(_ id:UUID) -> String { "captions-" + id.uuidString }
    static func eligible(_ media:Media) -> Bool {
        CacheJob.valid(media) && CacheJob.validBV(media.bv)
    }
    static func matches(_ original:SavedVideo,_ current:SavedVideo) -> Bool {
        eligible(original.item) && eligible(current.item) && original.id == current.id &&
            original.item.bv == current.item.bv && original.item.cid == current.item.cid &&
            original.createdAt == current.createdAt && original.bytes == current.bytes &&
            original.separateAudio == current.separateAudio &&
            original.resources?.captionRevision == current.resources?.captionRevision &&
            original.resources?.captionBytes == current.resources?.captionBytes &&
            original.resources?.availableCaptions == current.resources?.availableCaptions
    }
    static func replacing(_ original:SavedVideo,current:SavedVideo,tracks:[CaptionTrack],expected:Int,
                          length:Int64,previous:Int64,revision:UUID) -> SavedVideo? {
        guard matches(original,current),revision != current.resources?.captionRevision,
              !tracks.isEmpty,tracks.count == expected,Set(tracks.map(\.id)).count == tracks.count,
              tracks.enumerated().allSatisfy({ index,track in
                  !track.id.isEmpty && track.file == index && track.url == nil
              }),length > 0,previous >= 0 else { return nil }
        var inventory = current.resources ?? CacheInventory(requested:CacheOptions())
        let prior = inventory.captionBytes ?? previous
        guard prior >= 0,prior <= inventory.size,inventory.size <= current.bytes,
              current.bytes-prior <= Int64.max-length else { return nil }
        inventory.requested.captions = true
        inventory.captions = true
        inventory.captionTracks = tracks
        inventory.expectedCaptions = expected
        inventory.captionRevision = revision
        inventory.captionBytes = length
        inventory.size = inventory.size-prior+length
        return SavedVideo(item:current.item,separateAudio:current.separateAudio,
                          bytes:current.bytes-prior+length,resources:inventory,createdAt:current.createdAt)
    }
}

// OfflineEpisodeQueuePolicy.kt. Legacy SavedVideo has no Android group key
// or explicit sort index. Only UGC parts of the same BV can safely be grouped.
enum OfflineParts {
    static func queue(_ current:Media,stored:[SavedVideo],playable:(SavedVideo) -> Bool) -> [Media] {
        guard CacheJob.valid(current) else { return [] }
        var selected:[String:SavedVideo] = [:]
        for copy in stored {
            let item = copy.item
            guard (current.episode > 0 ? item.key == current.key : item.episode == 0 && item.bv == current.bv),
                  CacheJob.valid(item),playable(copy) else { continue }
            if let previous = selected[copy.id],
               copy.id == current.key || (previous.createdAt ?? 0) >= (copy.createdAt ?? 0) { continue }
            selected[copy.id] = copy
        }
        guard selected[current.key] != nil else { return [] }
        let ranked = selected.values.map { copy in
            let label = copy.item.title.components(separatedBy:" · ").last
            let index = DownloadList.episodeIndex(label,title:copy.item.title)
            let date = copy.createdAt ?? 0
            return (media:copy.item,index:index,date:date.isFinite ? date : 0)
        }
        return ranked.sorted { left,right in
            if left.index != right.index { return left.index < right.index }
            if left.date != right.date { return left.date < right.date }
            return left.media.cid < right.media.cid
        }.map { $0.media }
    }

    static func parts(_ rows:[Media]) -> [Part] {
        rows.filter { $0.episode == 0 }.map {
            Part(id:$0.cid,title:$0.title.components(separatedBy:" · ").last ?? $0.title,duration:$0.duration)
        }
    }
    static func group(_ current:Media,all:[Media]) -> [Part] {
        let rows = all.map { SavedVideo(item:$0,separateAudio:false,bytes:0) }
        return parts(queue(current,stored:rows,playable:{ _ in true }))
    }

    // AudioLibraryPolicy.selectAudioLibraryRequest. Explicit zero is distinct
    // from nil (look up history), including when private mode disables writes.
    static func listenPosition(from:Media,to:Media,seconds:Double,duration:Double) -> Int {
        guard from.key == to.key,from.bv == to.bv,from.cid > 0,seconds.isFinite,seconds > 0,
              duration <= 0 || seconds < duration else { return 0 }
        return Int(exactly:seconds.rounded(.down)) ?? 0
    }
}
