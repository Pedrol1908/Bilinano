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
    // Display-only values. Preserve protocol size, RGB and sender identity
    // on the cached source for exports, local echo matching and re-filtering.
    var pluginOpacity = 1.0
    var pluginScale = 1.0
    var pluginFontSize:Double { pluginScale == 1 ? Double(size) : min(192,max(12,Double(size)*pluginScale)) }
    // DanmakuProto field 6 and XML p[6] are opaque sender hashes, even
    // when every character is a digit. Never put our MID into this field.
    var userID = ""
    var id = ""
    var likes = 0
    // Folded rows display a combined total but only the representative dmid
    // is sent to the vote endpoint. Never use the group total for that write.
    var originalLikes:Int?
    var targetLikes:Int { max(0,originalLikes ?? likes) }
    var duplicateCount = 1
    var isSelf = false
    var originalText:String?
    var advanced:AdvancedDanmaku?
    var bas:BasScene?
    var basOverride:Int?
    // nil identifies HTTP, XML and legacy files. A missing gRPC field is zero.
    var weight:Int?
    // Only PlayerTools' scoped send acknowledgement creates a local echo.
    // This is transient. Cached protobuf/XML carries no local account ID.
    var localMID:Int?
    var vipGradient = false
    var colorfulType = 0
    var gradientStyle:DanmakuColorPolicy.GradientStyle?
    var gradientStops:[Int] { gradientStyle?.fill ?? DanmakuColorPolicy.stops }
    mutating func applyGradient(_ style:DanmakuColorPolicy.GradientStyle?) {
        guard !special,colorfulType != 0 else { return }
        gradientStyle = style
        vipGradient = colorfulType == DanmakuColorPolicy.gradientCode || style != nil
    }
    var exportPool = 0
    var special:Bool { advanced != nil || bas != nil }
    var rawText:String { originalText ?? text }
    func mine(_ mid:Int) -> Bool {
        guard isSelf else { return false }
        guard let localMID else { return true } // field 29, scoped to this response
        return localMID > 0 && mid == localMID
    }
    static func validID(_ raw:String) -> String {
        guard !raw.isEmpty,raw.utf8.count <= 20,let number = UInt64(raw),number > 0 else { return "" }
        return String(number)
    }
    static func confirmed(_ data:Wire,text:String,time:Double,mode:Int,size:Int,color:Int,uid:Int) -> Bullet {
        // Keep a successful send visible even when it has no reliable
        // server ID. A temporary ID cannot acquire a write target.
        let fields = [data["dmid_str"],data["dmid"],data["idStr"],data["id"]].filter(\.exists)
        let id = fields.first.flatMap { first -> String? in
            guard uid > 0,let value = first.actionCount.intValue,value > 0,
                  fields.allSatisfy({ $0.actionCount.intValue == value && $0.text == String(value) })
            else { return nil }
            return String(value)
        }
        return Bullet(start:time,mode:mode,size:size,color:color,text:"『 \(text) 』",
            id:id ?? "local-" + UUID().uuidString,isSelf:uid > 0,originalText:text,localMID:uid > 0 ? uid : nil)
    }
    mutating func decodeContent(_ content:String) -> Bool {
        guard !content.isEmpty,start.isFinite,start >= 0,start <= Double(Int32.max)/1000 else { return false }
        if mode == 9 {
            guard let scene = BasScene.parse(content) else { return false }
            bas = scene
            text = scene.content
        } else if mode == 7 {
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
        guard (1...0x1fffffff).contains(number) else { throw Failure("弹幕字段编号无效") }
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
    mutating func entry(_ bas:inout BasScene.Budget,weighted:Bool) throws -> Bullet? {
        var b = Bullet()
        if weighted { b.weight = 0 }
        var content = Data()
        var stringID = ""
        var seenSelf = false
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
            case 9: if weighted { b.weight = max(0,Int(Int32(truncatingIfNeeded:f.value))) }
            case 11: if (0...2).contains(f.value) { b.exportPool = f.value }
            case 12: if f.bytes.count <= 20 { stringID = Bullet.validID(String(decoding:f.bytes,as:UTF8.self)) }
            case 15: b.likes = max(0,f.value)
            case 24: b.colorfulType = Int(Int32(truncatingIfNeeded:f.value))
            case 28: b.duplicateCount = max(1,f.value)
            case 29:
                // An invalid or repeated self marker cannot authorize recall.
                b.isSelf = !seenSelf && f.value == 1
                seenSelf = true
            default: break
            }
        }
        if b.id.isEmpty { b.id = stringID }
        if b.mode == 9 && !bas.admit(content.count) { return nil }
        guard content.count <= 65_536,let value = String(data:content,encoding:.utf8),
              b.decodeContent(value) else { return nil }
        if b.special { b.colorfulType = 0 }
        else if b.duplicateCount > 1 {
            // DanmakuParser.formatDanmakuTextWithCount. Server counts already
            // describe this row, independently of the local merge preference.
            // Copying, repeating and author checks still use the plain text.
            b.originalText = b.text
            b.text += " x\(b.duplicateCount)"
        }
        return b
    }
    mutating func colorfulSource() throws -> (type:Int,src:String)? {
        var type = 0
        var source = Data()
        while available > 0 {
            let field = try self.field()
            if field.id == 1 { type = Int(Int32(truncatingIfNeeded:field.value)) }
            if field.id == 2 { source = field.bytes }
        }
        guard type != 0,!source.isEmpty,source.count <= DanmakuColorPolicy.GradientStyle.maxBytes,
              let value = String(data:source,encoding:.utf8) else { return nil }
        return (type,value)
    }
}

enum Danmaku {
    // DanmakuProto.parseWebViewReply. Older replies use field 3, newer
    // replies use field 4. Text and flag messages can occupy the other slot.
    static func metadataCount(_ data:Data) throws -> Int? { try metadata(data).count }
    // DanmakuProto.parseCommandDm. A corrupt optional command must never
    // discard a valid segment count, nor consume unbounded parser work.
    struct Metadata:Sendable {
        var count:Int?
        var cards:[CommandDanmaku] = []
        var special:[URL] = []
    }
    private static func command(_ bytes:Data,index:Int) throws -> CommandDanmaku? {
        var reader = Reader(data:bytes)
        var id = "",alternate = "",name = "",content = "",extra = ""
        var progress = 0,fields = 0
        while reader.available > 0 {
            fields += 1
            guard fields <= 64 else { return nil }
            let f = try reader.field()
            switch f.id {
            case 1: if f.value > 0 { id = String(f.value) }
            case 4: name = String(decoding:f.bytes,as:UTF8.self)
            case 5: content = String(decoding:f.bytes,as:UTF8.self)
            case 6: progress = Int(Int32(truncatingIfNeeded:f.value))
            case 9: extra = String(decoding:f.bytes,as:UTF8.self)
            case 10: alternate = Bullet.validID(String(decoding:f.bytes,as:UTF8.self))
            default: break
            }
        }
        let key = id.or(alternate).or("row_\(index)")
        return CommandDanmaku.parse(id:"cmd_"+key,name:name,content:content,extra:extra,progress:progress)
    }
    static func metadata(_ data:Data) throws -> Metadata {
        try checkServiceReply(data)
        var reader = Reader(data:data)
        var result = Metadata()
        var bytes = 2_000_000,seen = Set<String>(),index = 0
        while reader.available > 0 {
            try Task.checkCancellation()
            let field = try reader.field()
            guard !field.bytes.isEmpty else { continue }
            if field.id == 3 || field.id == 4 {
                if let count = try? segmentConfig(field.bytes) { result.count = count }
            } else if field.id == 5 || field.id == 6 {
                // Legacy specialDms=5, current specialDms=6. Binary flag
                // messages that share field 5 are not resource URLs.
                if result.special.count < SpecialDanmakuPolicy.sourceLimit,
                   let url = SpecialDanmakuPolicy.resource(field.bytes),!result.special.contains(url) {
                    result.special.append(url)
                }
            } else if (7...9).contains(field.id),field.bytes.count <= min(65_536,bytes),index < 512 {
                index += 1
                bytes -= field.bytes.count
                if let card = try? command(field.bytes,index:index),seen.insert(card.id).inserted {
                    result.cards.append(card)
                }
            }
        }
        return result
    }
    private static func segmentConfig(_ data:Data) throws -> Int? {
        var inner = Reader(data:data)
        var page = 0,total = 0
        while inner.available > 0 {
            let field = try inner.field()
            if field.id == 1 { page = field.value }
            if field.id == 2 { total = field.value }
        }
        return page >= 1000 && (1...10_000).contains(total) ? total : nil
    }
    // JSON account and risk-control errors can arrive with HTTP 200. A
    // protobuf message can also start with LF (field 1), so require valid JSON.
    private static func checkServiceReply(_ bytes:Data) throws {
        let body = bytes.starts(with:[0xef,0xbb,0xbf]) ? bytes.dropFirst(3) : bytes[...]
        guard body.first(where:{ ![9,10,13,32].contains($0) }) == 123,
              let payload = try? Wire(data:Data(body)) else { return }
        throw Failure("弹幕服务暂不可用",payload["code"].int)
    }
    // Server-closed, ordinary empty data and failed reads are different
    // outcomes. Only an explicit restriction blocks a user-initiated post.
    struct Closed:Error {}
    enum Restriction:Equatable,Sendable {
        case closed,denied,postingDisabled
        var message:String {
            switch self {
            case .closed: return "UP 主已关闭弹幕"
            case .postingDisabled: return "当前视频不允许发送弹幕"
            case .denied: return "弹幕请求被拒绝，请稍后再试或在官方页面验证"
            }
        }
    }
    static func postProgress(_ time:Double) -> Int? {
        guard time.isFinite,time >= 0,time <= Double(Int32.max)/1000 else { return nil }
        return Int(time*1000)
    }
    static func restriction(_ error:Error) -> Restriction? {
        if error is Closed { return .closed }
        if error is CancellationError { return nil }
        let code = (error as? Failure)?.code ?? (error as NSError).code
        if code == 36704 || code == 36711 { return .postingDisabled }
        if [NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication,
            401,403,412,429,451,-101,-102,-104,-111,-352,-403,-412,-509,-10403].contains(code) ||
            SourceRecovery.classify(status:code,error:error as NSError) == .denied { return .denied }
        return nil
    }
    // Cancellation ends this request without an XML fallback. Only a denial
    // or explicit closure is terminal for the entire playback session.
    static func stopRequests(_ error:Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || restriction(error) != nil
    }
    static func parse(_ bytes:Data,rejectClosed:Bool = false,weighted:Bool = false) throws -> [Bullet] {
        try parseSegment(bytes,rejectClosed:rejectClosed,weighted:weighted).rows
    }
    static func parseSegment(_ bytes:Data,rejectClosed:Bool = false,weighted:Bool = false) throws -> BatchResult {
        var reader = Reader(data: bytes)
        var rows: [Bullet] = []
        var styles:[Int:DanmakuColorPolicy.GradientStyle] = [:]
        var remaining = 256*1024
        var closed = false
        var budget = BasScene.Budget()
        while reader.available > 0 {
            try Task.checkCancellation()
            let f = try reader.field()
            if f.id == 2 && f.value == 1 { closed = true }
            if f.id == 1 {
                var nested = Reader(data: f.bytes)
                if let item = try nested.entry(&budget,weighted:weighted) { rows.append(item) }
            } else if f.id == 5,!f.bytes.isEmpty,f.bytes.count <= remaining,
                      styles.count < DanmakuColorPolicy.GradientStyle.maxTypes {
                remaining -= f.bytes.count
                var nested = Reader(data:f.bytes)
                if let entry = try? nested.colorfulSource(),styles[entry.type] == nil,
                   let parsed = DanmakuColorPolicy.GradientStyle(entry.src) {
                    styles[entry.type] = parsed
                }
            }
        }
        if closed {
            if rejectClosed { throw Closed() }
            return .init(rows:[],whole:false,weighted:weighted)
        }
        // field 5 can follow every element it styles. Apply the palette only
        // after the enclosing DmSegMobileReply has been consumed.
        for index in rows.indices where rows[index].colorfulType != 0 {
            let type = rows[index].colorfulType
            rows[index].applyGradient(styles[type])
        }
        rows.sort { $0.start < $1.start }
        return .init(rows:rows,whole:false,weighted:weighted,styles:styles)
    }
    static func parseOnline(_ bytes:Data,weighted:Bool = false) throws -> [Bullet] {
        try Task.checkCancellation()
        try checkServiceReply(bytes)
        return try parse(bytes,rejectClosed:true,weighted:weighted)
    }
    // Only the gRPC source carries the cloud filter's scale. In particular
    // an empty gRPC response cannot be identified by inspecting its rows.
    // Preserve the playback window and its pending request. The detector
    // samples standard rows only and never falls back to full XML.
    static func sponsorBatch(_ indices:[Int],cached:[Int:[Bullet]],cid:Int,scope:HistoryScope) async
        -> (rows:[SponsorSocial.Cue],stop:Bool) {
        await withTaskGroup(of:([SponsorSocial.Cue],Bool).self) { group in
            for index in indices {
                let local = cached[index]
                group.addTask(priority:.utility) {
                    do {
                        let rows:[Bullet]
                        if let local { rows = local }
                        else { rows = try await load(cid:cid,segment:index,scope:scope,requireWeights:false).rows }
                        try Task.checkCancellation()
                        let cues:[SponsorSocial.Cue] = rows.compactMap { value in
                            guard !value.special,value.localMID == nil,!value.text.isEmpty else { return nil }
                            return .init(time:value.start,text:value.text)
                        }
                        return (cues,false)
                    } catch { return ([],Task.isCancelled || stopRequests(error)) }
                }
            }
            var result = [SponsorSocial.Cue]()
            for await (rows,stop) in group {
                if stop { group.cancelAll(); return ([],true) }
                result += rows
            }
            return (result,false)
        }
    }
    struct BatchResult:Sendable {
        var rows:[Bullet]
        let whole:Bool
        let weighted:Bool
        var styles:[Int:DanmakuColorPolicy.GradientStyle] = [:]
    }
    static func load(cid:Int,segment:Int,scope:HistoryScope,requireWeights:Bool) async throws -> BatchResult {
        let payload = try await Service.shared.segmentPayload(cid:cid,number:segment,scope:scope,
                                                               requireWeights:requireWeights)
        try Task.checkCancellation()
        let trusted = requireWeights && payload.weighted && payload.cacheable
        try checkServiceReply(payload.bytes)
        return try parseSegment(payload.bytes,rejectClosed:true,weighted:trusted)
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

// DanmakuManager.prepareForSeekScrub pauses the rendering timeline only.
// A scrub on a player with danmaku disabled still owns its seek gesture.
// Bind the gesture to the loaded pair, not to the optional segment cache.
struct DanmakuSeekScrub:Equatable {
    struct Owner:Equatable {
        let session,pair:UUID
        let media:String?
        let scope:HistoryScope?
        let revision:UInt
    }
    let id = UUID()
    let owner:Owner
    func accepts(_ gesture:UUID,owner current:Owner) -> Bool {
        gesture == id && owner == current
    }
}

struct BulletWindow {
    struct Source:Equatable,Sendable {
        let session:UUID
        let key:String
        let cid:Int
        let offline:Bool
        var aid = 0
        var scope:HistoryScope? = nil
    }
    struct Request:Equatable,Sendable {
        let source:Source
        let segment:Int
        // DanmakuManager.windowGeneration. An overlapping segment can
        // belong to an obsolete window even when its CID is unchanged.
        let window:[Int]
        let token = UUID()
        let allowXML:Bool
        var requireWeights = false
    }
    private(set) var source:Source?
    private(set) var segments:[Int] = []
    private(set) var pending:Request?
    // The weight bit belongs to each segment request, not to Source.
    // Retain the same CID's metadata, post restrictions, votes and recalls.
    private(set) var requireWeights = false
    private var cloud:[Int:[Bullet]] = [:]
    private var refresh = Set<Int>()
    private var temporary = Set<Int>()
    private var switching = false
    var weightStatus:String {
        guard requireWeights,!stopped else { return "" }
        if cloud[anchor] != nil { return "当前分段已使用云端权重" }
        if temporary.contains(anchor) { return "当前分段暂用普通弹幕，不按云端权重过滤" }
        if retryAt[anchor] != nil { return "云端权重暂不可用，稍后重试" }
        return "正在获取当前分段的云端权重"
    }
    private func missing(_ index:Int) -> Bool { loaded[index] == nil || refresh.contains(index) }
    private mutating func changeWeights(_ requested:Bool) -> Bool {
        let enabled = requested && source?.offline == false
        guard !stopped,enabled != requireWeights else { return false }
        requireWeights = enabled
        pending = nil
        retryAt.removeAll()
        temporary.removeAll()
        refresh = Set(segments)
        switching = !loaded.isEmpty
        // A quick on/off/on transition may still have a valid cloud copy.
        // Never replace that copy with an HTTP fallback or a stale response.
        if enabled {
            for (index,rows) in cloud {
                loaded[index] = rows
                weightedSegments.insert(index)
            }
        }
        return true
    }
    private mutating func install(_ rows:[Bullet],segment:Int,weighted:Bool,now:Double) {
        refresh.remove(segment)
        retryAt[segment] = nil
        if requireWeights,weighted {
            cloud[segment] = rows
            temporary.remove(segment)
        }
        if requireWeights,!weighted,cloud[segment] == nil {
            // One opportunistic retry after the repository's 30 s cooldown.
            // A second successful HTTP fallback lives in this window only.
            if temporary.insert(segment).inserted {
                refresh.insert(segment)
                retryAt[segment] = now + 30
            }
        }
        loaded[segment] = requireWeights ? (cloud[segment] ?? rows) : rows
        if weighted || (requireWeights && cloud[segment] != nil) { weightedSegments.insert(segment) }
        else { weightedSegments.remove(segment) }
    }
    private var loaded:[Int:[Bullet]] = [:]
    // The player fetches the current segment first. Resolve palettes in
    // segment order even if a predecessor arrives after preheating a neighbor.
    // Keep a bounded set of colors for the current CID, never media payloads.
    private struct Palette {
        var styles:[Int:(segment:Int,style:DanmakuColorPolicy.GradientStyle)] = [:]
        mutating func accept(_ values:[Int:DanmakuColorPolicy.GradientStyle],segment:Int) {
            for (type,style) in values where type != 0 {
                if let first = styles[type] {
                    guard first.segment >= segment else { continue }
                } else if styles.count >= DanmakuColorPolicy.GradientStyle.maxTypes { continue }
                styles[type] = (segment,style)
            }
        }
        func lookup(_ type:Int,segment:Int) -> DanmakuColorPolicy.GradientStyle? {
            guard let first = styles[type],first.segment <= segment else { return nil }
            return first.style
        }
    }
    // HTTP fallbacks and trusted weighted replies are distinct source
    // timelines. Returning to a cached cloud segment restores its own palette.
    private var weightedSegments = Set<Int>()
    private var plainPalette = Palette()
    private var weightedPalette = Palette()
    private func palette(_ segment:Int) -> Palette {
        weightedSegments.contains(segment) ? weightedPalette : plainPalette
    }
    // PortraitPageSupplement uses the same segment as the playing timeline.
    // Read only server/cache rows. Do not include local echoes or extensions,
    // take ownership of pending requests, or treat a loaded [] as a miss.
    enum DensitySegment:Equatable,Sendable {
        case ready([Bullet]), pending, missing, cooldown, blocked
    }
    func densitySegment(_ identity:Source,index:Int,now:Double) -> DensitySegment {
        guard index > 0,now.isFinite else { return .blocked }
        guard source == identity else { return .missing }
        guard !stopped else { return .blocked }
        if let rows = loaded[index] {
            return .ready(recalled.isEmpty ? rows : rows.filter { !recalled.contains($0.id) })
        }
        if let limit = retryAt[index],limit > now { return .cooldown }
        if pending?.segment == index || (segments.contains(index) && (metadata != nil || pending != nil)) {
            return .pending
        }
        return .missing
    }
    func sponsorCache(_ identity:Source,indices:[Int]) -> [Int:[Bullet]] {
        guard source == identity,!identity.offline,!stopped else { return [:] }
        var cache = [Int:[Bullet]]()
        for index in indices {
            if let rows = loaded[index] { cache[index] = rows.filter { !recalled.contains($0.id) } }
        }
        return cache
    }
    private var retryAt:[Int:Double] = [:]
    // addLocalDanmaku renders on the current offset clock after a successful
    // post. Keep the actual submitted millisecond for later seeks and for
    // matching a server echo when the submit endpoint gave no usable DMID.
    private struct Echo {
        let posted:Bullet
        var visible:Bullet
    }
    private struct EchoKey:Hashable {
        let progress,mode,size,rgb:Int
        let gradient:Bool
        let content:Data
        init?(_ row:Bullet) {
            guard row.isSelf,!row.special,(1...6).contains(row.mode),!row.rawText.isEmpty,
                  let ms = Int(exactly:(row.start*1000).rounded()),ms >= 0 else { return nil }
            progress = ms
            mode = row.mode
            size = row.size
            rgb = row.color & 0xFFFFFF
            gradient = row.vipGradient
            content = Data(row.rawText.utf8)
        }
    }
    private var local:[Echo] = []
    private var retimed = false
    @discardableResult private mutating func restorePostTimes() -> Bool {
        guard retimed else { return false }
        for index in local.indices { local[index].visible = local[index].posted }
        local.sort { $0.visible.start < $1.visible.start }
        retimed = false
        return true
    }
    private var supplemental:[Bullet] = []
    private var supplementChanged = false
    mutating func supplement(_ incoming:[Bullet],for identity:Source) -> Bool {
        guard source == identity,!stopped,incoming != supplemental else { return false }
        // Special files have their own short lookahead. Do not wait for a
        // six-minute neighbor before publishing an already active scene.
        if incoming.isEmpty { roll = nil }
        supplementChanged = true
        supplemental = incoming
        return true
    }
    private(set) var votes:[String:DanmakuVote] = [:]
    private(set) var reported = Set<String>()
    private(set) var recalled = Set<String>()
    private(set) var retainedSource:Source?
    private var anchor = 1
    private var initial = true

    struct Metadata:Equatable,Sendable {
        let source:Source
        let token = UUID()
    }
    private(set) var metadata:Metadata?
    private var checkedMetadata = false
    private var metadataTotal:Int?
    private(set) var stopped = false
    private var displayed:[Int] = []
    // ByteDanceDanmakuEngine.rollWindowForward retains the overlapping
    // renderer until the next window is ready. Keep only its identity here,
    // never an evicted segment or a chain of snapshots.
    private var displayedRevision:UUID?
    private var roll:BulletSnapshot.Roll?
    private var lastSeek:UInt = 0
    private var lastOffset:Double = 0

    private var needsMetadata:Bool {
        guard let source else { return false }
        return !source.offline && source.aid > 0 && !checkedMetadata && !stopped
    }
    mutating func beginMetadata() -> Metadata? {
        guard let source,needsMetadata,metadata == nil else { return nil }
        let request = Metadata(source:source)
        metadata = request
        return request
    }
    @discardableResult mutating func finishMetadata(_ request:Metadata,count:Int?,stop:Bool) -> Bool {
        guard request == metadata,request.source == source else { return false }
        metadata = nil
        checkedMetadata = true
        if stop { stopLoading(); return true }
        if let count,(1...10_000).contains(count) { metadataTotal = count }
        return true
    }
    private mutating func stopLoading() {
        stopped = true
        pending = nil
        cloud.removeAll()
        refresh.removeAll()
        temporary.removeAll()
        switching = false
        loaded.removeAll()
        weightedSegments.removeAll()
        plainPalette = Palette()
        weightedPalette = Palette()
        local.removeAll()
        retimed = false
        supplemental.removeAll()
        supplementChanged = false
        retryAt.removeAll()
    }

    // Turning the layer off cancels readers and releases every segment.
    // Keep only server confirmations for the exact login and playback source.
    mutating func reset(keeping hidden:Source? = nil) {
        var empty = BulletWindow()
        if let hidden,hidden == (source ?? retainedSource),!hidden.offline,!stopped,
           let scope = hidden.scope,scope.primary > 0,
           !recalled.isEmpty || !reported.isEmpty || !votes.isEmpty {
            empty.retainedSource = hidden
            empty.recalled = recalled
            empty.reported = reported
            empty.votes = votes
        }
        self = empty
    }

    @discardableResult mutating func move(to source:Source,time:Double,duration:Double,requireWeights requested:Bool = false,
                                         cachedSegments:Int? = nil,seekRevision:UInt = 0,offset:Double = 0,
                                         discontinuity:Bool = false) -> Bool {
        let changed = source != self.source
        if changed {
            if retainedSource != source { self = BulletWindow() }
            retainedSource = nil
            self.source = source
        }
        let switched = changeWeights(requested)
        let continuous = !discontinuity && !changed && !switched && !switching && !stopped &&
            lastSeek == seekRevision && lastOffset == offset && time.isFinite
        // An explicit seek can land inside the very segment we were
        // prefetching. Release the old displayed window at once.
        let interrupted = !continuous && roll != nil
        let jumped = discontinuity || lastOffset != offset || lastSeek != seekRevision
        let restore = jumped && restorePostTimes()
        // A weight switch may be holding the old timeline for an adjacent
        // prefetch. An explicit seek must release that hold as well as roll.
        // Keep the segment refresh requests; only the paint handoff changes.
        let releaseSwitch = jumped && switching
        if releaseSwitch { switching = false }
        lastSeek = seekRevision
        lastOffset = offset
        if !continuous { roll = nil }
        let current = DanmakuSegmentWindow.index(positionMs:time * 1000)
        let estimated = duration.isFinite && duration > 0 ? (Int(exactly:ceil(duration / 360)) ?? Int.max) : max(3,current)
        let stored = cachedSegments.flatMap { source.offline && (1...240).contains($0) ? $0 : nil }
        let total = metadataTotal ?? stored ?? max(1,estimated)
        let previous = anchor
        anchor = min(current,total)
        let window = DanmakuSegmentWindow.window(positionMs:time * 1000,totalSegments:total)
        guard segments != window || previous != anchor else {
            return changed || switched || interrupted || restore || releaseSwitch
        }
        roll = nil
        if continuous,anchor > previous,anchor - previous == 1,displayed == segments,
           displayed.contains(anchor),loaded[anchor] != nil,let displayedRevision {
            roll = .init(from:displayedRevision,anchor:anchor,offset:offset)
        }
        segments = window
        loaded = loaded.filter { window.contains($0.key) }
        cloud = cloud.filter { window.contains($0.key) }
        weightedSegments.formIntersection(window)
        refresh.formIntersection(window)
        // Discard temporary HTTP rows on eviction, not the backoff for actual failures.
        for index in temporary where !window.contains(index) { retryAt[index] = nil }
        temporary.formIntersection(window)
        // Offline failures are terminal for this window. Network deadlines
        // survive a quick seek away and back to the same failed segment.
        if source.offline { retryAt = retryAt.filter { window.contains($0.key) } }
        if let pending {
            let needsAnchor = previous != anchor && missing(anchor) && retryAt[anchor] == nil
            if DanmakuSegmentWindow.shouldCancelPending(pending:pending.window,positionMs:time * 1000,totalSegments:total)
                || (needsAnchor && pending.segment != anchor) {
                self.pending = nil
            }
        }
        return true
    }
    // Hold the already rendered timeline while filling a new neighbor. A
    // first visit or a seek outside it must never display a previous source.
    mutating func snapshot(replacing old:BulletSnapshot,echo:Bool = false,extensions:[Bullet] = [],
                           replay:Bool = false) -> BulletSnapshot? {
        // DanmakuManager.repeat_loop: a loop can land in the very same
        // segment. Rebuild the timeline even if its rows compare equal.
        if replay || echo || switching || stopped { roll = nil }
        if replay,!stopped,source != nil {
            restorePostTimes()
            displayed.removeAll()
        }
        let filling = roll != nil && displayed != segments && displayed.contains(anchor) &&
            loaded[anchor] != nil && segments.contains(where:{ loaded[$0] == nil && retryAt[$0] == nil })
        if filling && !supplementChanged { return nil }
        if switching {
            if !echo,!stopped,displayed.contains(anchor),segments.contains(where:{ missing($0) && retryAt[$0] == nil }) {
                return nil
            }
            switching = false
        }
        let fresh = displayed.isEmpty
        supplementChanged = false
        if !filling { displayed = segments }
        var updated = rows
        if !stopped,!extensions.isEmpty,source?.offline == false {
            updated += extensions.filter { segments.contains(DanmakuSegmentWindow.index(positionMs:$0.start*1000)) }
            updated.sort { $0.start < $1.start }
        }
        let transition = roll
        if !filling { roll = nil }
        guard fresh || updated != old.rows else { return nil }
        var result = BulletSnapshot(rows:updated)
        if transition?.from == old.revision,!updated.isEmpty,!old.isEmpty {
            result.roll = transition
            // The neighbor may finish after this independent special-file
            // handoff. Continue only from the actual published revision.
            if filling { roll = .init(from:result.revision,anchor:anchor,offset:lastOffset) }
        }
        displayedRevision = result.revision
        return result
    }
    mutating func next(now:Double) -> Request? {
        guard let source,!stopped,!needsMetadata,pending == nil,(loaded.count < segments.count || !refresh.isEmpty),now.isFinite else { return nil }
        retryAt = retryAt.filter { segments.contains($0.key) || $0.value > now }
        let order = [anchor] + segments.filter { $0 != anchor }
        let missing = order.filter { self.missing($0) }
        // Two slow failures must not keep a healthy, untried neighbor waiting
        // forever. Once every segment has been tried, retry the oldest due one.
        let fresh = missing.first { retryAt[$0] == nil }
        let due = missing.filter { (retryAt[$0] ?? .infinity) <= now }
        let oldest = due.min { (retryAt[$0] ?? .infinity) < (retryAt[$1] ?? .infinity) }
        guard let number = fresh ?? oldest else { return nil }
        let request = Request(source:source,segment:number,window:segments,allowXML:initial && !source.offline && number == anchor,
                              requireWeights:requireWeights)
        pending = request
        initial = false
        return request
    }
    // An obsolete read is neither a transient failure nor an empty result.
    mutating func discard(_ request:Request) {
        if pending == request { pending = nil }
    }
    // nil is a failure, [] is a successful response with zero comments.
    @discardableResult mutating func accept(_ request:Request,rows:[Bullet]?,now:Double,wholeVideo:Bool = false,
        stop:Bool = false,weighted:Bool = false,styles:[Int:DanmakuColorPolicy.GradientStyle] = [:]) -> Bool {
        guard pending == request,request.requireWeights == requireWeights,request.window == segments,
              segments.contains(request.segment),request.source == source else { return false }
        pending = nil
        if stop { stopLoading(); return false }
        guard let rows else {
            retryAt[request.segment] = request.source.offline ? .infinity : now + 15
            return false
        }
        if weighted { weightedPalette.accept(styles,segment:request.segment) }
        else if !requireWeights || cloud[request.segment] == nil {
            plainPalette.accept(styles,segment:request.segment)
        }
        if wholeVideo {
            for index in segments where loaded[index] == nil {
                let slice = rows.filter { DanmakuSegmentWindow.index(positionMs:($0.start * 1000).rounded()) == index }
                install(slice,segment:index,weighted:false,now:now)
            }
        } else {
            install(rows,segment:request.segment,weighted:weighted,now:now)
        }
        return true
    }
    @discardableResult mutating func add(_ entry:Bullet,for identity:Source,displayTime:Double? = nil) -> Bool {
        if let scope = identity.scope,entry.localMID != nil,!entry.mine(scope.primary) { return false }
        guard source == identity,!stopped,!identity.offline,entry.isSelf,!entry.id.isEmpty,
              entry.start.isFinite,entry.start >= 0,!entry.special,(1...6).contains(entry.mode),
              !recalled.contains(entry.id),!local.contains(where:{ $0.posted.id == entry.id }) else { return false }
        var visible = entry
        if let time = displayTime,entry.localMID != nil,let ms = Danmaku.postProgress(time) {
            visible.start = Double(ms)/1000
            if visible.start != entry.start { retimed = true }
        }
        // Upper bound, so distinct sends at the same position stay in order.
        var low = 0,high = local.count
        while low < high {
            let mid = low+(high-low)/2
            if local[mid].visible.start <= visible.start { low = mid+1 } else { high = mid }
        }
        local.insert(Echo(posted:entry,visible:visible),at:low)
        return true
    }
    // A late XML/segment response must not resurrect a confirmed recall.
    // All three collections reset together when move(to:) replaces the source.
    @discardableResult mutating func remember(_ result:DanmakuAction.Result,for target:DanmakuActionTarget,
                                              fallbackCount:Int) -> Bool {
        guard target.source == source,target.source.scope == target.scope,
              !stopped,!recalled.contains(target.dmid) else { return false }
        let id = target.dmid
        switch result {
        case .stats(let state): votes[id] = state
        case .liked(let value):
            let previous = votes[id] ?? DanmakuVote(count:fallbackCount,liked:false)
            votes[id] = previous.confirming(value)
        case .existingLike(let value):
            // A duplicate response confirms state, not a new counter change.
            votes[id] = DanmakuVote(count:votes[id]?.count ?? fallbackCount,liked:value)
        case .reported:
            guard !target.mine,reported.insert(id).inserted else { return false }
        case .recalled:
            guard target.mine else { return false }
            recalled.insert(id)
            votes[id] = nil
            local.removeAll { $0.posted.id == id }
        case .blocked: break
        }
        return true
    }
    var rows:[Bullet] {
        var ids = recalled
        var output = [Bullet]()
        var confirmed = [String:Int]()
        var provisional = [EchoKey:[Int]]()
        for echo in local {
            var row = echo.visible
            let segment = DanmakuSegmentWindow.index(positionMs:(row.start*1000).rounded())
            guard !recalled.contains(row.id),segments.contains(segment) else { continue }
            if row.vipGradient,let style = palette(segment).lookup(DanmakuColorPolicy.gradientCode,segment:segment) {
                row.applyGradient(style)
            }
            if row.id.hasPrefix("local-") {
                if let mid = source?.scope?.primary,mid > 0,row.localMID == mid,let key = EchoKey(echo.posted) {
                    provisional[key,default:[]].append(output.count)
                }
            } else { confirmed[row.id] = output.count }
            output.append(row)
        }
        for segment in segments {
            let colors = palette(segment)
            for var row in loaded[segment] ?? [] where row.id.isEmpty || ids.insert(row.id).inserted {
                if row.colorfulType != 0,let style = colors.lookup(row.colorfulType,segment:segment) {
                    row.applyGradient(style)
                }
                var matched = confirmed[row.id]
                if matched == nil,!provisional.isEmpty,row.localMID == nil,row.isSelf,
                   !row.id.isEmpty,Bullet.validID(row.id) == row.id,let key = EchoKey(row) {
                    // One self-marked row consumes at most one provisional
                    // receipt. Never infer identity from an author's hash or
                    // transfer the matched DMID into a writable local target.
                    matched = provisional[key]?.popLast()
                }
                if let index = matched {
                    if output[index].vipGradient,let style = row.gradientStyle {
                        output[index].applyGradient(style)
                    }
                } else { output.append(row) }
            }
        }
        ids.formUnion(confirmed.keys)
        for row in supplemental where row.id.isEmpty || ids.insert(row.id).inserted {
            output.append(row)
        }
        return output.sorted { $0.start < $1.start }
    }
}

// Change the UUID on source edits and explicit loop boundaries, never on a clock tick.
struct BulletSnapshot:Sendable {
    let revision = UUID()
    var rows:[Bullet] = []
    var isEmpty:Bool { rows.isEmpty }
    init(rows:[Bullet] = []) { self.rows = rows }
    struct Roll:Sendable {
        let from:UUID
        let anchor:Int
        let offset:Double
    }
    fileprivate var roll:Roll? = nil
    func canContinue(from previous:UUID?,time:Double,offset:Double) -> Bool {
        guard let roll,roll.from == previous,roll.offset == offset,time.isFinite else { return false }
        return DanmakuSegmentWindow.index(positionMs:time * 1000) == roll.anchor
    }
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
    var weight = 0
    var plugins:DanmakuPluginPolicy = .disabled

    // DanmakuManager filters the original layer before static-to-scroll
    // projection. Only ordinary comments have the self type/color exemption.
    // Mode 7 has no cloud weight. BAS checks weight, style and its own text.
    private func allows(_ row:Bullet,filter:BulletFilter,minimum:Int) -> Bool {
        switch row.mode {
        case 1...6:guard !row.special else { return false }
        case 7:guard advanced,row.advanced != nil,row.bas == nil else { return false }
        case 9:guard advanced,row.bas != nil,row.advanced == nil else { return false }
        default:return false
        }
        if row.mode != 7,!row.isSelf,let cloud = row.weight,cloud < minimum { return false }
        guard filter.allows(row) else { return false }
        // The manager tests the actual label, including xN and 『 』. Keep
        // original-text filters effective for repeat, block and local posts.
        if !words.isEmpty,let raw = row.originalText,raw != row.text {
            var label = row
            label.originalText = nil
            return filter.allows(label)
        }
        return true
    }
    private func projected(_ rows:[Bullet],hint:inout String?) -> [Bullet] {
        let filter = BulletFilter(words,top:top,bottom:bottom,scroll:scroll,color:color)
        let pipeline = DanmakuPluginPolicy.Pipeline(plugins)
        let minimum = min(11,max(0,weight))
        var source:[Bullet] = []
        source.reserveCapacity(rows.count)
        for original in rows {
            if Task.isCancelled { return [] }
            // Preserve a JSON #00000000 style in the plugin result, but
            // invisible ink has no lane, tap target or hot-bar substitute.
            guard let row = pipeline.project(original,hint:&hint),row.pluginOpacity > 0 else { continue }
            if allows(row,filter:filter,minimum:minimum) { source.append(row) }
        }
        return source
    }
    func visible(_ rows:[Bullet]) -> [Bullet] {
        var hint:String?
        return merged(projected(rows,hint:&hint))
    }
    // DanmakuManager.buildDanmakuCacheFromSource builds its hot index from
    // the filtered timeline before duplicate grouping. In particular a reply
    // in the next segment must not add its votes to an earlier hot candidate.
    func presentation(_ rows:[Bullet]) -> (visible:[Bullet],hot:HotDanmakuPolicy.Index) {
        var hint:String?
        return presentation(rows,hint:&hint)
    }
    fileprivate func presentation(_ rows:[Bullet],hint:inout String?) -> (visible:[Bullet],hot:HotDanmakuPolicy.Index) {
        let source = projected(rows,hint:&hint)
        let hot = HotDanmakuPolicy.Index(source)
        return (merged(source),hot)
    }
    private func merged(_ source:[Bullet]) -> [Bullet] {
        guard merge || suppress > 0 else { return source }
        var other:[Bullet] = []
        var candidates:[DanmakuMergeItem] = []
        for (index,row) in source.enumerated() {
            guard !row.special,!row.isSelf,let ms = Int(exactly:(row.start * 1000).rounded()),ms >= 0 else {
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
                base.originalLikes = base.targetLikes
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
    // The same source revision can be projected with different block rules.
    // Only counters belong to this projection; media taps retain source IDs.
    let projection = UUID()
    let options:BulletOptions
    let standard:[Bullet]
    let hot:HotDanmakuPolicy.Index
    let advanced:TimedDanmakuWindow<Bullet>
    var pluginHint:String? = nil
    static func make(_ snapshot:BulletSnapshot,_ options:BulletOptions) async -> Self {
        var hint:String?
        let (rows,hot) = options.presentation(snapshot.rows,hint:&hint)
        let special = TimedDanmakuWindow(rows.filter { $0.special }) { row in
            if let scene = row.bas { return scene.window(row.start) }
            return row.advanced?.displayWindow ?? (.nan,.nan)
        }
        let standard = rows.filter { !$0.special }
        return Self(revision:snapshot.revision,options:options,
                    standard:standard,hot:hot,advanced:special,pluginHint:hint)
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
    private var budget = BasScene.Budget()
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
        if values.count > 5,let pool = Int(values[5]),(0...2).contains(pool) { row.exportPool = pool }
        if values.count > 6 { row.userID = String(values[6].prefix(64)) }
        if values.count > 7 { row.id = Bullet.validID(values[7]) }
        if row.mode == 9 && !budget.admit(text.utf8.count) { return }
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

    static func load(_ request:BulletWindow.Request) async throws -> BatchResult {
        guard !request.source.offline,let scope = request.source.scope else { throw CancellationError() }
        let cid = request.source.cid
        do {
            return try await load(cid:cid,segment:request.segment,scope:scope,requireWeights:request.requireWeights)
        } catch {
            try Task.checkCancellation()
            guard request.allowXML,!stopRequests(error) else { throw error }
            if let failure = error as? Failure,failure.code != 0,failure.code != 404 { throw error }
            if let url = error as? URLError,url.code == .cancelled || url.code == .notConnectedToInternet { throw error }
            let data = try await Service.shared.fallbackBullets(cid:cid)
            try Task.checkCancellation()
            try checkServiceReply(data)
            return .init(rows:try parseXML(data),whole:true,weighted:false)
        }
    }
}
