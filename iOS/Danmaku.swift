// GPL-3.0 · translation of danmaku-engine/parser/DanmakuProto.kt and DanmakuParser.kt.
import Foundation
import Compression

struct Bullet: Sendable, Equatable {
    var start = 0.0
    var mode = 1
    var size = 25
    var color = 0xFFFFFF
    var text = ""
    var bold = false
    var userID = ""
    var id = ""
    var likes = 0
    var duplicateCount = 1
    var isSelf = false
    var originalText:String?
    var advanced:AdvancedDanmaku?
    var rawText:String { originalText ?? text }
    func mine(_ mid:Int) -> Bool { isSelf || (mid > 0 && Int(userID.trimmed) == mid) }
    static func validID(_ raw:String) -> String {
        guard !raw.isEmpty,raw.utf8.count <= 20,let number = UInt64(raw),number > 0 else { return "" }
        return String(number)
    }
    static func confirmed(_ data:Wire,text:String,time:Double,mode:Int,size:Int,color:Int,uid:Int) -> Bullet {
        let id = [data["dmid_str"],data["dmid"],data["idStr"],data["id"]].map { validID($0.text) }.first { !$0.isEmpty }
        return Bullet(start:time,mode:mode,size:size,color:color,text:"『 \(text) 』",
            userID:String(uid),id:id ?? "local-" + UUID().uuidString,isSelf:true,originalText:text)
    }
    mutating func decodeContent(_ content:String) -> Bool {
        guard !content.isEmpty,start.isFinite,start >= 0,start <= Double(Int32.max)/1000 else { return false }
        if mode == 7 {
            guard let parsed = AdvancedDanmakuParser.parse(content,startTimeMs:Int((start * 1000).rounded())) else { return false }
            advanced = parsed
            text = parsed.content
        } else {
            guard (1...6).contains(mode) else { return false }
            text = String(content.prefix(768))
        }
        return true
    }
}

private struct Reader {
    var data: Data
    var cursor = 0
    var available: Int { data.count - cursor }
    mutating func integer() throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard available > 0 else { throw Failure("弹幕数据不完整") }
            let byte = data[data.startIndex + cursor]
            cursor += 1
            if shift == 63 && byte > 1 { throw Failure("弹幕数值过大") }
            value |= UInt64(byte & 127) << shift
            if byte < 128 { return value }
        }
        throw Failure("无效弹幕")
    }
    mutating func block(_ length: Int) throws -> Data {
        guard (0...available).contains(length) else { throw Failure("弹幕长度异常") }
        let begin = data.startIndex + cursor
        cursor += length
        return data[begin..<(begin + length)]
    }
    mutating func field() throws -> (id: Int, value: Int, bytes: Data) {
        let tag = try integer()
        let number = Int(tag >> 3)
        switch tag & 7 {
        case 0: return (number, Int(truncatingIfNeeded: try integer()), Data())
        case 1: _ = try block(8)
        case 2:
            let count = try integer()
            guard count <= UInt64(available) else { throw Failure("弹幕分段超出范围") }
            return (number, 0, try block(Int(count)))
        case 5: _ = try block(4)
        default: throw Failure("未知弹幕字段")
        }
        return (number, 0, Data())
    }
    mutating func entry() throws -> Bullet? {
        var b = Bullet()
        var content = Data()
        var stringID = ""
        while available > 0 {
            let f = try field()
            switch f.id {
            case 1: if f.value > 0 { b.id = String(f.value) }
            case 2: b.start = Double(f.value) / 1000
            case 3: b.mode = f.value
            case 4: b.size = min(36, max(12, f.value))
            case 5: b.color = f.value & 0xffffff
            case 6: b.userID = String(decoding:f.bytes.prefix(64),as:UTF8.self)
            case 7: content = f.bytes
            case 12: if f.bytes.count <= 20 { stringID = Bullet.validID(String(decoding:f.bytes,as:UTF8.self)) }
            case 15: b.likes = max(0,f.value)
            case 28: b.duplicateCount = max(1,f.value)
            case 29: b.isSelf = f.value != 0
            default: break
            }
        }
        if b.id.isEmpty { b.id = stringID }
        guard content.count <= 65_536,let value = String(data:content,encoding:.utf8),
              b.decodeContent(value) else { return nil }
        return b
    }
}

enum Danmaku {
    static func parse(_ bytes: Data) throws -> [Bullet] {
        var reader = Reader(data: bytes)
        var rows: [Bullet] = []
        while reader.available > 0 {
            let f = try reader.field()
            if f.id == 2 && f.value == 1 { return [] }
            if f.id == 1 {
                var nested = Reader(data: f.bytes)
                if let item = try nested.entry() { rows.append(item) }
            }
        }
        return rows.sorted { $0.start < $1.start }
    }
    static func load(cid: Int, segment: Int) async throws -> [Bullet] {
        let bytes = try await Service.shared.segment(cid: cid, number: segment)
        let rules = PaiRules.active(scope:"danmaku")
        if bytes.first == 123 {
            let payload = try Wire(data:bytes)
            throw Failure("弹幕服务暂不可用",payload["code"].int)
        }
        return try parse(bytes).compactMap { rules.transform($0) }
    }
}

// A request owns only a single segment. Retain a pending neighbor when the
// anchor moves one segment, and reject an old response even on an A-B-A seek.
// VideoPlayerDanmakuLoadPolicy. Durations use the AVPlayer time base (seconds).
struct BulletDurationGate {
    static let pollMilliseconds = 100
    static let maximumWait = 0.6
    private var began:Double?
    var waiting:Bool { began != nil }

    static func hint(player:Double,metadata:Double) -> Double {
        if player.isFinite,player > 0 { return player }
        return metadata.isFinite ? max(0,metadata) : 0
    }
    mutating func deferFirstWindow(cid:Int,enabled:Bool,cached:Bool,hint:Double,now:Double) -> Bool {
        guard cid > 0,enabled,!cached,hint <= 0,now.isFinite else { began = nil; return false }
        if let start = began {
            guard now >= start,now < start + Self.maximumWait else { began = nil; return false }
        } else { began = now }
        return true
    }
}

struct BulletWindow {
    struct Source:Equatable,Sendable {
        let session:UUID
        let key:String
        let cid:Int
        let offline:Bool
    }
    struct Request:Equatable,Sendable {
        let source:Source
        let segment:Int
        let token = UUID()
        let allowXML:Bool
    }
    private(set) var source:Source?
    private(set) var segments:[Int] = []
    private(set) var pending:Request?
    private var loaded:[Int:[Bullet]] = [:]
    private var retryAt:[Int:Double] = [:]
    private var local:[Bullet] = []
    private var anchor = 1
    private var initial = true

    @discardableResult mutating func move(to source:Source,time:Double,duration:Double) -> Bool {
        let changed = source != self.source
        if changed { self = BulletWindow(); self.source = source }
        let current = DanmakuSegmentWindow.index(positionMs:time * 1000)
        let total = duration.isFinite && duration > 0 ? (Int(exactly:ceil(duration / 360)) ?? Int.max) : max(3,current)
        anchor = min(current,total)
        let window = DanmakuSegmentWindow.window(positionMs:time * 1000,totalSegments:total)
        guard segments != window else { return changed }
        segments = window
        loaded = loaded.filter { window.contains($0.key) }
        retryAt = retryAt.filter { window.contains($0.key) }
        if let pending,!window.contains(pending.segment) { self.pending = nil }
        return true
    }
    mutating func next(now:Double) -> Request? {
        guard let source,pending == nil,loaded.count < segments.count else { return nil }
        let order = [anchor] + segments.filter { $0 != anchor }
        for number in order where loaded[number] == nil && (retryAt[number] ?? 0) <= now {
            let request = Request(source:source,segment:number,allowXML:initial && !source.offline && number == anchor)
            pending = request
            initial = false
            return request
        }
        return nil
    }
    // nil is a failure, [] is a successful response with zero comments.
    @discardableResult mutating func accept(_ request:Request,rows:[Bullet]?,now:Double,wholeVideo:Bool = false) -> Bool {
        guard pending == request,segments.contains(request.segment),request.source == source else { return false }
        pending = nil
        guard let rows else { retryAt[request.segment] = now + 15; return false }
        if wholeVideo {
            for index in segments where loaded[index] == nil {
                loaded[index] = rows.filter { DanmakuSegmentWindow.index(positionMs:($0.start * 1000).rounded()) == index }
                retryAt[index] = nil
            }
        } else {
            loaded[request.segment] = rows
            retryAt[request.segment] = nil
        }
        return true
    }
    @discardableResult mutating func add(_ entry:Bullet,for identity:Source) -> Bool {
        guard source == identity,!identity.offline,entry.isSelf,!entry.id.isEmpty,
              !local.contains(where:{ $0.id == entry.id }) else { return false }
        local.append(entry)
        return true
    }
    var rows:[Bullet] {
        var ids = Set<String>()
        var output = local.filter { segments.contains(DanmakuSegmentWindow.index(positionMs:($0.start * 1000).rounded())) }
        for row in output { ids.insert(row.id) }
        for segment in segments {
            for row in loaded[segment] ?? [] where row.id.isEmpty || ids.insert(row.id).inserted {
                output.append(row)
            }
        }
        return output.sorted { $0.start < $1.start }
    }
}

// The UUID changes only when the source list changes, never on a clock tick.
struct BulletSnapshot:Sendable {
    let revision = UUID()
    var rows:[Bullet] = []
    var isEmpty:Bool { rows.isEmpty }
}

struct BulletOptions:Equatable,Sendable {
    var words = ""
    var top = false
    var bottom = false
    var scroll = false
    var color = false
    var merge = true
    var seconds = 15
    var count = 2
    var suppress = 0
    var advanced = true

    func visible(_ rows:[Bullet]) -> [Bullet] {
        let filter = BulletFilter(words,top:top,bottom:bottom,scroll:scroll,color:color)
        var source:[Bullet] = []
        source.reserveCapacity(rows.count)
        for row in rows {
            if Task.isCancelled { return [] }
            if (advanced || row.mode != 7) && filter.allows(row) { source.append(row) }
        }
        guard merge || suppress > 0 else { return source }
        var other:[Bullet] = []
        var candidates:[DanmakuMergeItem] = []
        for (index,row) in source.enumerated() {
            guard row.advanced == nil,!row.isSelf,let ms = Int(exactly:(row.start * 1000).rounded()),ms >= 0 else {
                other.append(row)
                continue
            }
            // Keep indices independent from protocol IDs. There can be many
            // anonymous rows, all of which remain selectable when merging is off.
            candidates.append(DanmakuMergeItem(id:String(index),timeMs:ms,text:row.text,userID:row.userID,likes:row.likes))
        }
        let batches = DanmakuMergerPolicy.merge(candidates,intervalMs:min(15,max(1,seconds))*1000,
            countThreshold:min(10,max(2,count)),suppressThreshold:min(20,max(0,suppress)),mergeIntoSingle:merge)
        for batch in batches {
            guard let index = Int(batch.id),source.indices.contains(index) else { continue }
            var base = source[index]
            if batch.count > 1 {
                base.originalText = base.rawText
                base.text = batch.text
                base.likes = batch.likes
                base.duplicateCount = batch.count
            }
            other.append(base)
        }
        return other.sorted { $0.start < $1.start }
    }
}

struct BulletPresentation:Sendable {
    let revision:UUID
    let options:BulletOptions
    let standard:[Bullet]
    let advanced:TimedDanmakuWindow<Bullet>
    static func make(_ snapshot:BulletSnapshot,_ options:BulletOptions) async -> Self {
        let rows = options.visible(snapshot.rows)
        // The upstream overlay holds each candidate for an extra 100 ms.
        // Canvas still applies the original sub-millisecond visibility check.
        let special = TimedDanmakuWindow(rows.filter { $0.advanced != nil }) { row in
            (row.start,row.start + Double(row.advanced?.durationMs ?? 0)/1000 + 0.1)
        }
        return Self(revision:snapshot.revision,options:options,
                    standard:rows.filter { $0.advanced == nil },advanced:special)
    }
    func active(at time:Double,duration:Double) -> ArraySlice<Bullet> {
        var low = 0,high = standard.count
        while low < high {
            let mid = low + (high - low) / 2
            if standard[mid].start < time-duration { low = mid+1 } else { high = mid }
        }
        return standard[low...].prefix { $0.start <= time }
    }
}

// The legacy endpoint returns one whole video. Never resolve an external
// entity, load a font URL or evaluate a script embedded in a comment.
private final class BulletXML:NSObject,XMLParserDelegate {
    private var fields:[String]?
    private var text = ""
    private var rows:[Bullet] = []
    private var root = false
    private var depth = 0
    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,
                qualifiedName:String?,attributes attrs:[String:String] = [:]) {
        depth += 1
        if depth == 1 { root = name == "i" }
        if depth > 32 || !root || Task.isCancelled { parser.abortParsing(); return }
        if name == "d",let attributes = attrs["p"],attributes.utf8.count <= 1024 {
            fields = attributes.components(separatedBy:",")
            text = ""
        }
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) {
        guard fields != nil else { return }
        guard text.utf8.count + string.utf8.count <= 65_536 else { fields = nil; return }
        text += string
    }
    func parser(_ parser:XMLParser,foundCDATA data:Data) {
        self.parser(parser,foundCharacters:String(decoding:data,as:UTF8.self))
    }
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        defer { depth -= 1 }
        guard name == "d",let values = fields else { return }
        fields = nil
        guard values.count >= 4,let time = Double(values[0]),let mode = Int(values[1]) else { return }
        var row = Bullet(start:time,mode:mode,size:min(36,max(12,Int(values[2]) ?? 25)),
            color:(Int(values[3]) ?? 0xffffff) & 0xffffff)
        if values.count > 6 { row.userID = String(values[6].prefix(64)) }
        if values.count > 7 { row.id = Bullet.validID(values[7]) }
        if row.decodeContent(text) { rows.append(row) }
        if rows.count > 100_000 { parser.abortParsing() }
    }
    func parse(_ data:Data) throws -> [Bullet] {
        guard let content = String(data:data,encoding:.utf8),!content.contains("<!DOCTYPE"),
              !content.contains("<!ENTITY"),!content.utf8.contains(0) else { throw Failure("弹幕文本无效") }
        let parser = XMLParser(data:data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        guard parser.parse(),root,depth == 0,rows.count <= 100_000 else { throw Failure("弹幕 XML 无效") }
        return rows.sorted { $0.start < $1.start }
    }
}

extension Danmaku {
    static func parseXML(_ bytes:Data) throws -> [Bullet] {
        let limit = 8 * 1024 * 1024
        guard !bytes.isEmpty,bytes.count <= limit else { throw Failure("弹幕文本大小异常") }
        if bytes.first == 60 || bytes.starts(with:[0xef,0xbb,0xbf]) || bytes.first(where:{ ![9,10,13,32].contains($0) }) == 60 {
            return try BulletXML().parse(bytes)
        }
        let source = [UInt8](bytes)
        var data = [UInt8](repeating:0,count:limit + 1)
        let length = compression_decode_buffer(&data,limit+1,source,source.count,nil,COMPRESSION_ZLIB)
        guard length > 0,length <= limit else { throw Failure("弹幕解压失败") }
        return try BulletXML().parse(Data(data.prefix(length)))
    }

    static func load(_ request:BulletWindow.Request) async throws -> (rows:[Bullet],whole:Bool) {
        guard !request.source.offline else { throw CancellationError() }
        let cid = request.source.cid
        do {
            return (try await load(cid:cid,segment:request.segment),false)
        } catch {
            try Task.checkCancellation()
            guard request.allowXML else { throw error }
            if let failure = error as? Failure,failure.code != 0,failure.code != 404 { throw error }
            if let url = error as? URLError,url.code == .cancelled || url.code == .notConnectedToInternet { throw error }
            let data = try await Service.shared.fallbackBullets(cid:cid)
            try Task.checkCancellation()
            let rules = PaiRules.active(scope:"danmaku")
            return (try parseXML(data).compactMap { rules.transform($0) },true)
        }
    }
}
