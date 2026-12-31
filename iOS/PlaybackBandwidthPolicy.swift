// GPL-3.0 · PlaybackBandwidthLimiter, PlaybackMediaCache, DownloadQueuePolicy,
// SettingsModels, CdnTransferPolicy and CdnPlaybackDataSource (BiliPai 710).
import Foundation

enum PlaybackBandwidthPolicy {
    static let presetKey = "playback_bandwidth_limit_preset"
    static let scopeKey = "playback_bandwidth_limit_scope"
    static let capacityKey = "playback_media_cache_limit_mb"

    // Only count network reads. Local span hits must bypass the bucket and meter.
    static func rate(preset:Int,scope:Int,wifi:Bool,saving:Bool,bitrate:Int) -> Int {
        let active:Bool
        switch scope {
        case 1:active = !wifi
        case 2:active = true
        default:active = saving
        }
        guard active else { return 0 }
        switch preset {
        case -1:
            guard bitrate > 0 else { return 1024 * 1024 }
            return max(256 * 1024,Int((Double(bitrate) / 8 * 1.35).rounded()))
        case 200,500,1024,2048:return preset * 1024
        default:return 0
        }
    }

    static func capacity(_ mb:Int) -> Int {
        min(1024,max(128,mb == 0 ? 256 : mb)) * 1024 * 1024
    }

    // AVFoundation can re-issue a partially fulfilled read after a seek.
    // requestedLength counts from requestedOffset, never from currentOffset.
    static func window(start:Int64,current:Int64,length:Int64,throughEnd:Bool) -> Range<Int64>? {
        let bound = CachedMediaBoundary.maximum
        guard start >= 0,start < bound,throughEnd || length > 0 else { return nil }
        let end = throughEnd ? bound : start + min(length,bound-start)
        let cursor = max(current,start)
        guard cursor < end else { return nil }
        return cursor..<end
    }

    static func lastByte(window:Range<Int64>,known:Bool,rate:Int) -> Int64? {
        guard window.lowerBound >= 0,window.upperBound <= CachedMediaBoundary.maximum,!window.isEmpty else { return nil }
        let size = !known ? 64*1024 : rate > 0 ? min(512*1024,max(64*1024,rate/2)) : 512*1024
        return min(window.upperBound,window.lowerBound+Int64(size))-1
    }

    struct Entity:Equatable,Sendable {
        let length:Int64
        private let tag:String
        private let modified:String
        init(length:Int64,etag:String?,modified:String?) {
            self.length = length
            tag = etag?.trimmingCharacters(in:.whitespaces) ?? ""
            self.modified = tag.isEmpty ? modified?.trimmingCharacters(in:.whitespaces) ?? "" : ""
        }
        // A weak ETag or a date cannot establish byte-for-byte identity.
        // Only send a bounded, quoted strong validator back to the CDN.
        var ifRange:String? {
            guard (2...1024).contains(tag.utf8.count),tag.first == "\"",tag.last == "\"",
                  tag.utf8.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) })
            else { return nil }
            return tag
        }
        func key(identity:String,asset:UUID) -> String {
            let scope = ifRange.map { "etag:" + $0 } ?? "asset:" + asset.uuidString
            return identity + "|" + String(length) + "|" + scope
        }
    }

    // CdnPlaybackDataSource.launchAttempt accepts a shorter Content-Range
    // only when the requested probe actually reached the end of the file.
    static func segment(_ header:String?,offset:Int64,last:Int64,declared:String?,
                        expected:Int64,encoding:String?) -> ChunkRange? {
        guard offset >= 0,offset <= last,last < CachedMediaBoundary.maximum,
              (encoding?.trimmingCharacters(in:.whitespaces).lowercased() ?? "identity") == "identity",
              let header = header?.trimmingCharacters(in:.whitespaces),
              header.lowercased().hasPrefix("bytes ") else { return nil }
        let fields = header.dropFirst(6).split(separator:"/",omittingEmptySubsequences:false)
        let bounds = fields.first?.split(separator:"-",omittingEmptySubsequences:false) ?? []
        func number(_ value:Substring) -> Int64? {
            guard !value.isEmpty,value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int64(value)
        }
        guard fields.count == 2,bounds.count == 2,number(bounds[0]) == offset,
              let end = number(bounds[1]),end >= offset,end <= last,
              let total = number(fields[1]),end < total,total <= CachedMediaBoundary.maximum,
              end == last || end == total - 1 else { return nil }
        let count = end - offset + 1
        guard count <= ChunkRange.size,expected < 0 || expected == count else { return nil }
        if let declared,number(Substring(declared.trimmingCharacters(in:.whitespaces))) != count { return nil }
        return ChunkRange(first:offset,last:end,total:total)
    }

    // URLSession's inactivity timeout restarts on every packet. Measure
    // the whole call too, while excluding only time our own limiter held
    // the task suspended. Retry backoff remains part of the piece budget.
    struct ReadClock:Sendable {
        private var start,attempt:Double
        private var paused:Double?
        init(now:Double) { start = now; attempt = now }
        mutating func begin(now:Double) { attempt = now }
        mutating func pause(now:Double) {
            if paused == nil,now.isFinite,now >= attempt { paused = now }
        }
        mutating func resume(now:Double) {
            guard let paused,now.isFinite,now >= paused else { return }
            let delay = now-paused
            start += delay
            attempt += delay
            self.paused = nil
        }
        func elapsed(now:Double) -> Double {
            let time = paused ?? now
            guard time.isFinite,start.isFinite,time >= start else { return .infinity }
            return time-start
        }
        func remaining(now:Double) -> Double {
            let time = paused ?? now
            guard time.isFinite,attempt.isFinite,time >= attempt else { return 0 }
            return max(0,min(25-elapsed(now:now),15-(time-attempt)))
        }
    }
    // Three attempts and a shared deadline per bounded piece. Keep a
    // verified prefix in memory only, never in a published cache span.
    struct Retry:Equatable,Sendable {
        let prefix:Int
        let delay:Double
        init?(attempt:Int,elapsed:Double,received:Int,expected:Int,entity:Entity?,failure:URLError.Code?) {
            guard attempt == 0 || attempt == 1,elapsed.isFinite,elapsed >= 0,
                  received >= 0,received <= ChunkRange.size,expected >= 0,expected <= ChunkRange.size,
                  (expected == 0 ? failure != nil : received < expected),
                  failure == nil || failure == .networkConnectionLost || failure == .timedOut else { return nil }
            delay = attempt == 0 ? 0.5 : 1
            guard elapsed + delay < 25 else { return nil }
            prefix = entity?.ifRange == nil ? 0 : received
        }
    }

    struct CacheAccess:Sendable {
        let generation:UInt
        private var disabled:Bool
        init(generation:UInt,hidden:Bool) {
            self.generation = generation
            disabled = hidden
        }
        mutating func hide() { disabled = true }
        // Clearing the on-disk cache permanently revokes publication by
        // this request. A new network window can still be scheduled.
        func allowsTransfer(hidden:Bool) -> Bool { !hidden && !disabled }
        func permits(_ current:UInt,hidden:Bool) -> Bool {
            allowsTransfer(hidden:hidden) && generation == current
        }
    }

    // CdnPlaybackDataSource.tryUpgradeDelegateToParallel. A voluntary
    // yield and a failed parallel read have different lifetimes. A failed
    // request stays serial, a later AVFoundation request starts fresh.
    struct ParallelGate:Sendable {
        private var resumeAt:Int64 = 0
        private var blocked = false
        mutating func fallBack(until end:Int64,failed:Bool) {
            resumeAt = max(resumeAt,end)
            blocked = blocked || failed
        }
        func allows(offset:Int64,access:CacheAccess,hidden:Bool) -> Bool {
            !blocked && offset >= resumeAt && access.allowsTransfer(hidden:hidden)
        }
    }

    // This string is only the track part of a key. The caller binds each
    // read to the authorized playback session, asset and representation.
    static func canonical(_ url:URL) -> String? {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              let scheme = parts.scheme?.lowercased(),scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(),!host.isEmpty,parts.user == nil,parts.password == nil,
              !parts.percentEncodedPath.isEmpty,parts.percentEncodedPath != "/" else { return nil }
        let path = parts.percentEncodedPath
        let port = parts.port
        let standard = port == nil || port == (scheme == "https" ? 443 : 80)
        if standard,path.hasPrefix("/upgcxcode/"),
           ["bilivideo.com","bilivideo.cn","bilivideo.net","akamaized.net","hdslb.com"]
            .contains(where:{ host == $0 || host.hasSuffix("." + $0) }) {
            return "bili-upgcxcode://" + path
        }
        let suffix = standard ? "" : (port.map { ":" + String($0) } ?? "")
        return scheme + "://" + host + suffix + path
    }

    struct Meter:Sendable {
        private var start:Int64?
        private var last:Int64?
        private var total = 0
        private var prior = 0
        private static func stamp(_ seconds:Double) -> Int64? {
            guard seconds.isFinite,seconds >= 0 else { return nil }
            return Int64(exactly:(seconds * 1000).rounded(.down))
        }
        private func sample(_ elapsed:Int64) -> Int {
            let value = Double(total) * 1000 / Double(max(1,elapsed))
            return Int(exactly:value.rounded(.down)) ?? Int.max
        }
        mutating func add(_ bytes:Int,now:Double) {
            guard bytes > 0,let time = Self.stamp(now) else { return }
            if let last,time < last || time-last > 5000 { self = Self() }
            last = time
            guard let start else {
                self.start = time
                total = bytes
                return
            }
            let elapsed = time-start
            if elapsed >= 1000 {
                if elapsed <= 5000 {
                    let rate = sample(elapsed)
                    // Preserve 30% of the previous sample between windows.
                    let blend = (Double(prior) * 3 + Double(rate) * 7) / 10
                    prior = prior == 0 ? rate : (Int(exactly:blend.rounded(.down)) ?? Int.max)
                } else { prior = 0 }
                self.start = time
                total = bytes
            } else {
                total = min(Int.max-bytes,total) + bytes
                if prior == 0 { prior = sample(max(200,elapsed)) }
            }
        }
        func speed(now:Double) -> Int {
            guard let time = Self.stamp(now),let last,let start,time >= last,time-last <= 3000 else { return 0 }
            return time-start < 250 ? prior : sample(time-start)
        }
    }

    struct Bucket:Sendable {
        private var next:Double = 0
        private var previous:Double?
        // Reserve one slot for both audio and video. The caller schedules a
        // cancellable delivery instead of sleeping on the I/O queue.
        mutating func delay(bytes:Int,limit:Int,now:Double) -> Double {
            guard now.isFinite,now >= 0 else { return 0 }
            guard limit > 0 else { self = Self(); return 0 }
            guard bytes > 0 else { return 0 }
            if let previous,now < previous { next = 0 }
            previous = now
            let span = max(1,(Double(bytes) * 1_000_000_000 / Double(limit)).rounded(.down))
            next = max(next,now - 0.250) + span / 1_000_000_000
            let nanos = (max(0,next-now) * 1_000_000_000).rounded()
            return (nanos / 1_000_000).rounded(.down) / 1000
        }
    }
}

// ConfigurableLruCacheEvictor. One serial media queue owns all calls to
// this object. The on-disk bytes have no URL, account or persistent index.
final class PlaybackRangeCache {
    private final class Span {
        let key:String
        let start:Int64
        let count:Int
        let file:URL
        var end:Int64 { start + Int64(count) }
        // The track index owns every live span. Links are non-owning so
        // clearing thousands of files does not recursively release a list.
        weak var older:Span?
        weak var newer:Span?
        init(key:String,start:Int64,count:Int,file:URL) {
            self.key = key
            self.start = start
            self.count = count
            self.file = file
        }
    }
    private final class Track {
        var spans:[Span] = []
        // Disjoint half-open intervals sorted by their original byte offset.
        func index(_ offset:Int64) -> Int {
            var lo = 0,hi = spans.count
            while lo < hi {
                let mid = lo + (hi-lo)/2
                if spans[mid].end <= offset { lo = mid+1 } else { hi = mid }
            }
            return lo
        }
    }
    private var tracks:[String:Track] = [:]
    private var first:Span?
    private var last:Span?
    private var entries = 0
    private(set) var used = 0
    private let directory:URL?

    // Run once per process. Never enumerate or remove siblings of our
    // dedicated cache. Ignore links, directories and unrecognized names.
    private static let workspace:URL? = {
        let files = FileManager.default
        guard let root = files.urls(for:.cachesDirectory,in:.userDomainMask).first else { return nil }
        // The standalone macOS policy runner must never purge the iOS app's
        // live playback data, even if both can see a common parent folder.
        #if os(iOS)
        let name = "BiliPai.PlaybackRanges-v1"
        #else
        let name = "BiliPai.PolicyTests.PlaybackRanges-v1"
        #endif
        var folder = root.appendingPathComponent(name,isDirectory:true)
        do {
            try files.createDirectory(at:folder,withIntermediateDirectories:true)
            let flags = try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard flags.isDirectory == true,flags.isSymbolicLink != true else { return nil }
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try folder.setResourceValues(options)
            let keys:Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey]
            let paths = try files.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys))
            for file in paths where file.pathExtension == "chunk" {
                guard UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil,
                      let metadata = try? file.resourceValues(forKeys:keys),
                      metadata.isRegularFile == true,metadata.isSymbolicLink != true else { continue }
                try? files.removeItem(at:file)
            }
            return folder
        } catch { return nil }
    }()

    init() { directory = Self.workspace }

    private func unlink(_ span:Span) {
        if first === span { first = span.newer }
        if last === span { last = span.older }
        span.older?.newer = span.newer
        span.newer?.older = span.older
        span.newer = nil
        span.older = nil
    }
    private func append(_ span:Span) {
        span.older = last
        last?.newer = span
        last = span
        if first == nil { first = span }
    }
    private func remove(_ span:Span) {
        guard let track = tracks[span.key] else { return }
        let index = track.index(span.start)
        guard index < track.spans.count,track.spans[index] === span else { return }
        unlink(span)
        track.spans.remove(at:index)
        if track.spans.isEmpty { tracks[span.key] = nil }
        used -= span.count
        entries -= 1
        try? FileManager.default.removeItem(at:span.file)
    }
    func trim(to bytes:Int) {
        let target = max(0,bytes)
        while used > target,let oldest = first { remove(oldest) }
    }
    func discard(key:String) {
        while let span = tracks[key]?.spans.last { remove(span) }
    }
    func clear() {
        for track in tracks.values {
            for span in track.spans { try? FileManager.default.removeItem(at:span.file) }
        }
        tracks.removeAll()
        first = nil
        last = nil
        entries = 0
        used = 0
    }
    // CacheDataSource reads only the gap before the next cached span.
    // A miss at byte zero must not evict a healthy middle-of-file preheat.
    func gapEnd(key:String,offset:Int64,upper:Int64) -> Int64 {
        guard offset >= 0,offset < upper,let track = tracks[key] else { return upper }
        let index = track.index(offset)
        guard index < track.spans.count,track.spans[index].start > offset else { return upper }
        return min(upper,track.spans[index].start)
    }
    func read(key:String,offset:Int64) -> Data? {
        guard offset >= 0,let track = tracks[key] else { return nil }
        let index = track.index(offset)
        guard index < track.spans.count else { return nil }
        let span = track.spans[index]
        guard span.start <= offset else { return nil }
        do {
            let info = try span.file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard info.isRegularFile == true,info.isSymbolicLink != true,info.fileSize == span.count
            else { remove(span); return nil }
            let file = try FileHandle(forReadingFrom:span.file)
            defer { try? file.close() }
            let skip = offset-span.start
            if skip > 0 { try file.seek(toOffset:UInt64(skip)) }
            guard let bytes = try file.readToEnd(),bytes.count == span.count-Int(skip)
            else { remove(span); return nil }
            if last !== span { unlink(span); append(span) }
            return bytes
        } catch {
            remove(span)
            return nil
        }
    }
    func store(_ data:Data,key:String,offset:Int64,limit:Int) {
        guard let directory,!key.isEmpty,key.utf8.count <= 16_384,offset >= 0,!data.isEmpty,
              offset <= Int64.max-Int64(data.count) else { return }
        trim(to:limit)
        guard data.count <= limit else { return }
        let file = directory.appendingPathComponent(UUID().uuidString + ".chunk")
        do {
            // Only publish a completed file. A failed write leaves the old
            // span usable and the caller still owns the network response.
            #if os(iOS)
            try data.write(to:file,options:[.withoutOverwriting,.completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to:file,options:.withoutOverwriting)
            #endif
        } catch {
            if (error as? CocoaError)?.code != .fileWriteFileExists {
                try? FileManager.default.removeItem(at:file)
            }
            return
        }
        let span = Span(key:key,start:offset,count:data.count,file:file)
        // Never splice bytes from two conflicting copies of one interval.
        if let track = tracks[key] {
            let index = track.index(offset)
            while index < track.spans.count,track.spans[index].start < span.end {
                remove(track.spans[index])
            }
        }
        trim(to:limit-data.count)
        // Bound bookkeeping independently of byte capacity for tiny probes.
        while entries >= 65_536,let oldest = first { remove(oldest) }
        let track = tracks[key] ?? Track()
        tracks[key] = track
        let index = track.index(offset)
        track.spans.insert(span,at:index)
        append(span)
        entries += 1
        used += span.count
    }
}
