// GPL-3.0 · DanmakuProto, SpecialDanmakuIndexReader and SpecialDanmakuWindow.
import Foundation


// Do not persist a remote URL or take an absolute path from a manifest.
extension SpecialDanmakuPolicy {
    struct Asset:Codable,Equatable,Sendable {
        let key:String
        let aid,cid,slot,bytes:Int
        init?(item:Media,slot:Int,bytes:Int) {
            guard CacheJob.valid(item),item.aid > 0,item.episodeHidesBullets != true,
                  (1...SpecialDanmakuPolicy.sourceLimit).contains(slot),
                  (1...SpecialDanmakuPolicy.fileLimit).contains(bytes) else { return nil }
            key = item.key
            aid = item.aid
            cid = item.cid
            self.slot = slot
            self.bytes = bytes
        }
        var name:String { "dm_special_\(slot).pb" }
        func matches(_ item:Media) -> Bool { Asset(item:item,slot:slot,bytes:bytes) == self }
    }
    static func saved(_ copy:SavedVideo,for source:BulletWindow.Source) -> [Asset] {
        guard source.offline,let inventory = copy.resources,inventory.requested.danmaku,
              source.key == copy.item.key,source.aid == copy.item.aid,source.cid == copy.item.cid,
              let list = inventory.specialDanmaku,list.count <= sourceLimit else { return [] }
        var slots = Set<Int>()
        return list.filter { $0.matches(copy.item) && slots.insert($0.slot).inserted }.sorted { $0.slot < $1.slot }
    }
    static func standardCount(_ metadata:Int?,duration:Int) -> Int {
        let maximum = CacheInventory.count(duration:86400)
        if let metadata,metadata > 0 { return min(metadata,maximum) }
        return CacheInventory.count(duration:duration)
    }
}

enum SpecialDanmakuPolicy {
    static let sourceLimit = 4
    static let fileLimit = 16*1024*1024
    static let page = 16*1024
    static let envelopeLimit = 96*1024
    static let horizon = 3.0
    static let refresh = 1.5
    enum Invalid:Error { case address,range,truncated,format,limit }
    static func resource(_ bytes:Data) -> URL? {
        guard !bytes.isEmpty,bytes.count <= 4096,let raw = String(data:bytes,encoding:.utf8)?.trimmed,
              raw.hasPrefix("//") || raw.hasPrefix("https://") || raw.hasPrefix("http://"),
              !raw.contains("\\"),!raw.contains("#"),
              raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              let url = OfficialVibration.Source.file(raw),url.scheme == "https",
              url.user == nil,url.password == nil,!url.path.isEmpty else { return nil }
        return url
    }
    static func length(status:Int,header:String?,body:Int64,offset:Int,count:Int,known:Int?) -> Int? {
        guard (0..<fileLimit).contains(offset),(1...envelopeLimit).contains(count) else { return nil }
        let total:Int
        if status == 206,let header,header.hasPrefix("bytes "),header.utf8.count <= 90 {
            let sides = header.dropFirst(6).split(separator:"/",omittingEmptySubsequences:false)
            guard sides.count == 2 else { return nil }
            let span = sides[0].split(separator:"-",omittingEmptySubsequences:false)
            guard span.count == 2,[span[0],span[1],sides[1]].allSatisfy({
                !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
            }),let first = Int(span[0]),let last = Int(span[1]),let size = Int(sides[1]),
                  first == offset,first <= last,last < size,size <= fileLimit,
                  last+1 == min(size,offset+count),body == -1 || body == Int64(last-first+1)
            else { return nil }
            total = size
        } else if status == 200,header == nil,body > 0,body <= Int64(fileLimit) {
            total = Int(body)
        } else { return nil }
        guard offset < total,known == nil || known == total else { return nil }
        return total
    }
    struct Entry:Sendable,Equatable {
        let offset,length,ms,mode:Int
        var start:Double { Double(ms)/1000 }
        func cursor(_ clock:DanmakuPlaybackTime) -> Double {
            mode == 7 || mode == 9 ? clock.media : clock.ordinaryCursor
        }
        func eligible(_ clock:DanmakuPlaybackTime,end:Double?) -> Bool {
            let time = cursor(clock)
            guard start < time + SpecialDanmakuPolicy.horizon + (mode == 7 ? 0.1 : 0) else { return false }
            if let end { return end >= time && end > 0 }
            // Cold seeks must inspect earlier authored durations, even when
            // their start is outside the regular segment window.
            return mode == 7 || mode == 9 || start+50 >= time
        }
    }
    static func fresh(_ loaded:DanmakuPlaybackTime?,now:DanmakuPlaybackTime,limit:Double = refresh) -> Bool {
        guard let loaded,loaded.offset == now.offset else { return false }
        let distance = now.media-loaded.media
        return distance >= 0 && distance < limit
    }
    // A → B → A can leave the original indexed slice available while the
    // read for B is in flight. Reinstall A independently of cancelling B.
    struct Seek:Sendable {
        let cancelReader:Bool
        let reuseRows:Bool
        init(loaded:DanmakuPlaybackTime?,reading:DanmakuPlaybackTime?,target:DanmakuPlaybackTime,replay:Bool) {
            cancelReader = replay || !SpecialDanmakuPolicy.fresh(reading,now:target,limit:SpecialDanmakuPolicy.horizon)
            reuseRows = SpecialDanmakuPolicy.fresh(loaded,now:target)
        }
    }

    // Skip opaque payloads by offset. A varint can straddle any two pages.
    // No strings or programs are retained in the source index.
    struct Indexer {
        let total:Int
        let read:@Sendable (Int,Int) async throws -> Data
        private var position = 0
        private var buffer = Data()
        private var base = 0
        private var budget = 400_000
        init(total:Int,prefix:Data,read:@escaping @Sendable (Int,Int) async throws -> Data) {
            self.total = total
            self.read = read
            buffer = prefix
        }
        private mutating func number(_ end:Int) async throws -> UInt64 {
            var value:UInt64 = 0
            for shift in stride(from:0,through:63,by:7) {
                guard position < end else { throw Invalid.truncated }
                if position-base >= buffer.count {
                    let size = min(page,total-position)
                    try Task.checkCancellation()
                    buffer = try await read(position,size)
                    guard buffer.count == size else { throw Invalid.truncated }
                    base = position
                }
                let byte = buffer[buffer.startIndex+(position-base)]
                position += 1
                if shift == 63,byte > 1 { throw Invalid.format }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw Invalid.format
        }
        private mutating func tag(_ end:Int) async throws -> Int {
            guard budget > 0 else { throw Invalid.limit }
            budget -= 1
            let raw = try await number(end)
            guard raw >= 8,raw <= UInt64(UInt32.max) else { throw Invalid.format }
            return Int(raw)
        }
        private mutating func delimited(_ end:Int) async throws -> Int {
            let size = try await number(end)
            guard size <= UInt64(end-position) else { throw Invalid.truncated }
            return position + Int(size)
        }
        private mutating func skip(_ wire:Int,_ end:Int) async throws {
            switch wire {
            case 0: _ = try await number(end)
            case 1,5:
                let size = wire == 1 ? 8 : 4
                guard size <= end-position else { throw Invalid.truncated }
                position += size
            case 2:
                let stop = try await delimited(end)
                position = stop
            default: throw Invalid.format
            }
        }
        mutating func entries() async throws -> [Entry] {
            let end = total
            guard end > 0,end <= fileLimit,buffer.count <= end else { throw Invalid.limit }
            var result:[Entry] = []
            while position < end {
                try Task.checkCancellation()
                let offset = position
                let field = try await tag(end)
                guard field == 10 else { try await skip(field & 7,end); continue }
                let stop = try await delimited(end)
                guard stop-offset <= envelopeLimit else { position = stop; continue }
                var ms = 0,mode = 1
                while position < stop {
                    let key = try await tag(stop)
                    switch key {
                    case 16: ms = Int(Int32(truncatingIfNeeded:try await number(stop)))
                    case 24: mode = Int(Int32(truncatingIfNeeded:try await number(stop)))
                    default: try await skip(key & 7,stop)
                    }
                }
                if ms >= 0,(1...7).contains(mode) || mode == 9 {
                    guard result.count < 16_384 else { throw Invalid.limit }
                    result.append(Entry(offset:offset,length:stop-offset,ms:ms,mode:mode))
                }
            }
            return result
        }
    }
}
