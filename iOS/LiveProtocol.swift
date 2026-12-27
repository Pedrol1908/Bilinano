// GPL-3.0 · DanmakuProtocol, LiveDanmakuClient, LiveRealtimeMessagePolicy
import Foundation
import Compression

// Android picks the font by fullscreen state and the other scoped
// values by window direction. A video rectangle is not the window.
struct LiveBulletStyle:Equatable,Sendable {
    var fullscreen = false
    var scale = 1.0
    var opacity = 0.9
    var speed = 1.0
    var duration = DanmakuFlow.defaultScroll
    var pinned = DanmakuFlow.defaultPinned
    var fixed = false
    var moving = false
    var massive = false
    var hideScroll = false
    var hideTop = false
    var hideBottom = false
    var hideColor = false
    var area = 1.0
    var spacing = 1.2

    static func clamp(_ value:Double,_ range:ClosedRange<Double>,fallback:Double) -> Double {
        value.isFinite ? min(range.upperBound,max(range.lowerBound,value)) : fallback
    }
    var font:Double { (fullscreen ? 18 : 15) * Self.clamp(scale,0.5...2.5,fallback:1) }
    var line:Double { font * Self.clamp(spacing,1...3,fallback:1.2) }
    var share:Double { Self.clamp(area,0.25...1,fallback:1) }
    func flow(displayScale:Double) -> DanmakuFlow {
        DanmakuFlow(duration:duration,pinnedDuration:pinned,speedFactor:speed,
                    fixedVelocity:fixed,staticToScroll:moving,displayScale:displayScale)
    }
    func lanes(height:Double,stroke:Double,density:Double) -> Int {
        // Inputs are points. The upstream estimator adds 12 physical pixels.
        let visible = height * share
        guard visible.isFinite,visible >= line else { return 0 }
        let factor = density.isFinite && density > 0 ? density : 1
        let estimate = (font + DanmakuContrast.width(stroke) + 12/factor) * (line/font)
        let minimum = share <= 0.25 ? 2 : share <= 0.5 ? 3 : share <= 0.75 ? 5 : 6
        // The room holds at most 120 events. More empty lanes have no effect.
        let estimated = max(minimum,Int(min(120,visible/estimate)))
        let requested = massive ? min(40,estimated*2) : estimated
        return min(requested,Int(min(120,visible/line)))
    }
}

struct LiveBulletProfiles:RawRepresentable,Equatable,Sendable {
    static let key = "liveDanmakuProfiles"
    struct Slot:Codable,Equatable,Sendable {
        var scale:Double?
        var opacity:Double?
        var speed:Double?
        var duration:Double?
        var pinned:Double?
        var fixed:Bool?
        var moving:Bool?
        var massive:Bool?
        var hideScroll:Bool?
        var hideTop:Bool?
        var hideBottom:Bool?
        var hideColor:Bool?
        mutating func sanitize() {
            scale = scale.map { LiveBulletStyle.clamp($0,0.5...2.5,fallback:1) }
            opacity = opacity.map { LiveBulletStyle.clamp($0,0...1,fallback:0.8) }
            speed = speed.map(DanmakuFlow.factor)
            duration = duration.map { LiveBulletStyle.clamp($0,1...50,fallback:8) }
            pinned = pinned.map { LiveBulletStyle.clamp($0,1...50,fallback:4) }
        }
    }
    var portrait = Slot()
    var landscape = Slot()
    init() {}
    init?(rawValue:String) {
        guard rawValue.utf8.count <= 8192,
              let slots = try? JSONDecoder().decode([Slot].self,from:Data(rawValue.utf8)),slots.count == 2
        else { return nil }
        portrait = slots[0]
        landscape = slots[1]
        portrait.sanitize()
        landscape.sanitize()
    }
    var rawValue:String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var slots = [portrait,landscape]
        slots[0].sanitize()
        slots[1].sanitize()
        guard let data = try? encoder.encode(slots) else { return "[{},{}]" }
        return String(decoding:data,as:UTF8.self)
    }
    func resolve(wide:Bool,full:Bool,legacy:LiveBulletStyle) -> LiveBulletStyle {
        let current = wide ? landscape : portrait
        let other = wide ? portrait : landscape
        let font = full ? landscape : portrait
        let opposite = full ? portrait : landscape
        var output = legacy
        output.fullscreen = full
        output.scale = LiveBulletStyle.clamp(font.scale ?? opposite.scale ?? legacy.scale,0.5...2.5,fallback:1)
        output.opacity = LiveBulletStyle.clamp(current.opacity ?? other.opacity ?? legacy.opacity,0...1,fallback:0.8)
        output.speed = DanmakuFlow.factor(current.speed ?? legacy.speed)
        output.duration = LiveBulletStyle.clamp(current.duration ?? legacy.duration,1...50,fallback:8)
        output.pinned = LiveBulletStyle.clamp(current.pinned ?? legacy.pinned,1...50,fallback:4)
        output.fixed = current.fixed ?? legacy.fixed
        output.moving = current.moving ?? legacy.moving
        output.massive = current.massive ?? legacy.massive
        output.hideScroll = current.hideScroll ?? legacy.hideScroll
        output.hideTop = current.hideTop ?? legacy.hideTop
        output.hideBottom = current.hideBottom ?? legacy.hideBottom
        output.hideColor = current.hideColor ?? legacy.hideColor
        output.spacing = LiveBulletStyle.clamp(legacy.spacing,1...3,fallback:1.2)
        output.area = legacy.share
        return output
    }
    mutating func setScale(_ value:Double,full:Bool,legacy:LiveBulletStyle) {
        // Freeze the other font's inherited value in the same write. Without
        // this, a first fullscreen edit would silently rescale inline playback.
        let preserved = resolve(wide:!full,full:!full,legacy:legacy).scale
        let next = LiveBulletStyle.clamp(value,0.5...2.5,fallback:1)
        if full {
            if portrait.scale == nil { portrait.scale = preserved }
            landscape.scale = next
        } else {
            if landscape.scale == nil { landscape.scale = preserved }
            portrait.scale = next
        }
    }
}

struct LivePacket {
    let op:Int
    let body:Data
    static func encode(_ op:UInt32, body:Data, version:UInt16 = 1) -> Data {
        var packet = Data()
        func append<T:FixedWidthInteger>(_ number:T) {
            withUnsafeBytes(of:number.bigEndian) { packet.append(contentsOf:$0) }
        }
        append(UInt32(body.count+16)); append(UInt16(16)); append(version); append(op); append(UInt32(1))
        packet.append(body)
        return packet
    }
    private static let frameLimit = 2*1024*1024
    static func decode(_ frame:Data) throws -> [Self] {
        guard (16...frameLimit).contains(frame.count) else { throw Failure("直播数据帧长度无效") }
        var budget = frameLimit*4, remaining = 4096, output = [Self]()
        func visit(_ data:Data, depth:Int) throws {
            guard depth <= 2 else { throw Failure("直播消息嵌套太深") }
            var i = data.startIndex
            func read(_ n:Int,_ length:Int) -> Int {
                var value = 0
                for j in n..<(n+length) { value = (value << 8) | Int(data[i+j]) }
                return value
            }
            while i < data.endIndex {
                guard remaining > 0, data.endIndex-i >= 16 else { throw Failure("直播数据帧不完整") }
                remaining -= 1
                let size = read(0,4), header = read(4,2), version = read(6,2), op = read(8,4)
                guard header >= 16,size >= header,size <= data.endIndex-i else { throw Failure("直播数据帧越界") }
                let part = data.subdata(in:i+header..<i+size)
                if op == 5 && (version == 3 || version == 2) {
                    guard depth < 2, budget > 0 else { throw Failure("直播压缩数据超限") }
                    let decoded = try decompress(part,brotli:version == 3,limit:budget)
                    budget -= decoded.count
                    try visit(decoded,depth:depth+1)
                } else if part.count <= 262144 {
                    output.append(LivePacket(op:op,body:part))
                }
                i += size
            }
        }
        try visit(frame,depth:0)
        return output
    }
    private static func decompress(_ data:Data,brotli:Bool,limit:Int) throws -> Data {
        // Apple COMPRESSION_ZLIB decodes raw DEFLATE. Strip and validate the RFC 1950 wrapper.
        guard !data.isEmpty else { throw Failure("直播压缩内容为空") }
        var input = [UInt8](data)
        var expected:Int?
        if !brotli {
            guard input.count > 6,input[0] & 15 == 8,input[1] & 32 == 0,
                  (Int(input[0])*256+Int(input[1])) % 31 == 0 else { throw Failure("直播压缩头无效") }
            expected = input.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
            input = Array(input.dropFirst(2).dropLast(4))
        }
        var capacity = min(65536,limit+1)
        while true {
            var buffer = [UInt8](repeating:0,count:capacity)
            let count = compression_decode_buffer(&buffer,capacity,input,input.count,nil,brotli ? COMPRESSION_BROTLI : COMPRESSION_ZLIB)
            guard count > 0, count <= limit else { throw Failure("直播压缩数据无效或过大") }
            if count < capacity {
                if let expected {
                    var a = 1,b = 0
                    for byte in buffer.prefix(count) { a = (a+Int(byte)) % 65521; b = (b+a) % 65521 }
                    guard expected == (b << 16) + a else { throw Failure("直播压缩校验失败") }
                }
                return Data(buffer.prefix(count))
            }
            capacity = min(limit+1,capacity*2)
        }
    }
    static func servers(_ rows:[Wire]) -> [URL] {
        var seen = Set<URL>()
        return rows.sorted { $0["wss_port"].int == 443 && $1["wss_port"].int != 443 }.compactMap { row -> URL? in
            let host = row["host"].text.lowercased(), port = row["wss_port"].int
            guard host.hasSuffix(".bilibili.com") || host.hasSuffix(".bilivideo.com"),
                  host.range(of:"^[a-z0-9.-]+$",options:.regularExpression) != nil, (1...65535).contains(port),
                  let url = URL(string:"wss://\(host):\(port)/sub"),seen.insert(url).inserted else { return nil }
            return url
        }
    }
}

extension Wire {
    subscript(index:Int) -> Wire {
        let values = list
        return values.indices.contains(index) ? values[index] : Wire()
    }
}

// LiveMessageEmote and LiveDanmakuFilterPolicy match the longest named
// resource first. A bracket pair or a Unicode emoji alone is not evidence.
enum LiveEmotes {
    private static func containsImage(_ value:Wire) -> Bool {
        !value["url"].text.trimmed.isEmpty || !value["emoticon_url"].text.trimmed.isEmpty
    }
    static func only(_ text:String,direct:Wire,inline:Wire) -> Bool {
        if containsImage(direct) { return true }
        guard let dictionary = inline.valueMap,!dictionary.isEmpty,dictionary.count <= 512,text.utf8.count <= 16384 else { return false }
        let tags = dictionary.compactMap { key,raw -> String? in
            guard !key.trimmed.isEmpty,containsImage(Wire(raw)),text.contains(key) else { return nil }
            return key
        }.sorted { $0.utf16.count > $1.utf16.count }
        guard !tags.isEmpty else { return false }
        var remainder = text[...]
        var matched = false
        while !remainder.isEmpty {
            if let tag = tags.first(where:{ remainder.hasPrefix($0) }) {
                remainder = remainder.dropFirst(tag.count)
                matched = true
            } else if remainder.first?.isWhitespace == true {
                remainder.removeFirst()
            } else { return false }
        }
        return matched
    }
}

struct LiveLikeTarget:Equatable,Hashable,Sendable {
    let room:Int
    let anchor:Int
    let scope:HistoryScope
    func fields(count:Int,csrf:String) -> [String:String]? {
        guard room > 0,scope.primary > 0,count > 0,count <= Int(Int32.max),!csrf.isEmpty else { return nil }
        var form = ["room_id":String(room),"uid":String(scope.primary),"click_time":String(count),
                    "web_location":"444.8","csrf":csrf]
        if anchor > 0 { form["anchor_id"] = String(anchor) }
        return form
    }
    // LiveChatSection counts touch-down once, then repeats after 650 ms.
    static func count(held:TimeInterval) -> Int {
        guard held.isFinite,held >= 0.65 else { return 1 }
        let ms = Int(min(held,Double(Int32.max)/1000)*1000 + 0.0001)
        return 2 + (ms - 650)/80
    }
    static let mergeDelay = 800
}

struct LiveLine: Identifiable,Sendable {
    let id, username, text:String
    let uid:Int
    init(notice: String, username: String = "系统") {
        self.id = "notice-" + UUID().uuidString
        self.username = username
        self.text = notice
        self.uid = 0
        self.system = true
    }
    var level:Int?
    var rank:Int?
    var privileged = false
    var imageOnly = false
    var system = false
    private(set) var overlayStart:Double?
    private(set) var overlayColor = 0xFFFFFF
    private(set) var overlayMode = 1
    func overlayRow(since:Double,owner:Int,filter:BulletFilter) -> Bullet? {
        guard !system,amount == nil,let start = overlayStart,start >= since,start.isFinite else { return nil }
        let row = Bullet(start:start,mode:overlayMode,color:overlayColor,text:text,
                         id:id,isSelf:owner > 0 && uid == owner)
        return filter.allows(row) ? row : nil
    }
    var medal = ""
    var amount:Int?
    var expiry:Int?
    init?(_ row:Wire) {
        let user = row["user"]
        username = user["base"]["name"].text.or(row.first("nickname","uname"))
        text = row.first("text","message")
        guard !text.isEmpty else { return nil }
        id = row.first("id_str","id").or(row["timeline"].text + username + text)
        uid = Int(row["uid"].text) ?? user["uid"].int
        level = Int(row["user_level"][0].text) ?? Int(user["level"].text)
        rank = Int(row["user_rank"].text)
        privileged = row["isadmin"].yes || row["guard_level"].int > 0
        imageOnly = LiveEmotes.only(text,direct:row["emoticon"],inline:row["emots"])
    }
    init?(message event:Wire,now:Int = Int(Date.now.timeIntervalSince1970)) {
        let command = event["cmd"].text
        if command.hasPrefix("DANMU_MSG") {
            let info = event["info"]
            let user = info[2], meta = info[0], modern = meta[15]["user"]
            text = info[1].text
            guard !text.trimmed.isEmpty,user.isList,meta.isList else { return nil }
            uid = modern["uid"].int > 0 ? modern["uid"].int : user[0].int
            username = modern["base"]["name"].text.or(user[1].text)
            level = Int(info[4][0].text)
            rank = Int(user[5].text)
            privileged = user[2].yes || info[7].int > 0
            medal = modern["medal"]["name"].text.or(info[3][1].text)
            let extra = try? Wire(data:Data(meta[15]["extra"].text.utf8))
            // Extra payload has priority. Zero is the server's default white,
            // distinct from an explicitly selected opaque black overlay.
            let raw = Int(extra?["color"].text ?? "") ?? Int(meta[3].text) ?? 0xFFFFFF
            overlayColor = raw == 0 ? 0xFFFFFF : raw & 0xFFFFFF
            let mode = Int(extra?["mode"].text ?? "") ?? Int(meta[1].text) ?? 1
            overlayMode = (1...6).contains(mode) ? mode : 1
            overlayStart = ProcessInfo.processInfo.systemUptime + 0.05
            imageOnly = LiveEmotes.only(text,direct:meta[13],inline:extra?["emots"] ?? Wire())
            id = (extra?["id_str"].text ?? "").or(meta[4].text + "-" + String(uid) + "-" + text)
        } else if command == "ROOM_SILENT_ON" || command == "ROOM_SILENT_OFF" {
            system = true
            username = "系统"
            uid = 0
            id = "system-" + UUID().uuidString
            text = command == "ROOM_SILENT_ON" ? "直播间已开启等级禁言" : "直播间已关闭等级禁言"
        } else if ["SEND_GIFT","COMBO_SEND","SPECIAL_GIFT"].contains(command) {
            let data = event["data"]
            system = true
            username = "礼物"
            uid = 0
            let uname = data.first("uname","username").or("有人")
            let giftName = data.first("giftName","gift_name").or(command == "SPECIAL_GIFT" ? "特殊礼物" : "礼物")
            let count = max(1,data["num"].int > 0 ? data["num"].int : (data["total_num"].int > 0 ? data["total_num"].int : 1))
            text = uname + " 赠送 " + giftName + " x" + String(count)
            id = "gift-" + data.first("id","giftId","gift_id").or(UUID().uuidString)
        } else if ["GUARD_BUY","USER_TOAST_MSG"].contains(command) {
            let data = event["data"]
            system = true
            username = "舰队"
            uid = 0
            let uname = data.first("username","uname").or("有人")
            let level = data["guard_level"].int > 0 ? data["guard_level"].int : data["guardLevel"].int
            let guardName = level == 1 ? "总督" : (level == 2 ? "提督" : (level == 3 ? "舰长" : data.first("role_name").or("大航海")))
            let count = max(1,data["num"].int)
            let suffix = count > 1 ? " x" + String(count) : ""
            let verb = command == "USER_TOAST_MSG" ? "续费" : "开通"
            text = uname + " " + verb + " " + guardName + suffix
            id = "guard-" + data.first("id","msg_id").or(UUID().uuidString)
        } else if ["INTERACT_WORD","INTERACT_WORD_V2"].contains(command) {
            let data = event["data"]
            let uname = data.first("uname","username")
            guard !uname.isEmpty else { return nil }
            system = true
            username = "互动"
            uid = data["uid"].int
            let kind = data["msg_type"].int
            text = kind == 2 ? uname + " 关注了主播" : (kind == 3 ? uname + " 分享了直播间" : uname + " 进入直播间")
            id = "interact-" + data.first("id","msg_id").or(UUID().uuidString)
        } else if ["SUPER_CHAT_MESSAGE","SUPER_CHAT_MESSAGE_JPN"].contains(command) {
            let data = event["data"]
            text = data["message"].text
            let key = data.first("id","message_id")
            guard !key.isEmpty,!text.trimmed.isEmpty else { return nil }
            id = "sc-" + key
            username = data["user_info"].first("uname","name").or("醒目留言")
            uid = data["uid"].int
            amount = data["price"].int
            let lifetime = min(86400,max(1,Int(data.first("time","duration")) ?? 60))
            expiry = data["end_time"].int > 0 ? data["end_time"].int : now + lifetime
            guard (expiry ?? 0) > now else { return nil }
        } else if command == "ROOM_BLOCK_MSG" {
            system = true
            username = "系统"
            uid = 0
            text = "有用户被禁言"
            id = "block-" + UUID().uuidString
        } else if command == "WARNING" || command == "CUT_OFF" || command == "CUT_OFF_V2" {
            system = true
            username = "系统"
            uid = 0
            let explicit = event.first("msg","message").trimmed.or(event["data"]["msg"].text.trimmed)
            text = !explicit.isEmpty ? explicit : (command == "WARNING" ? "直播间收到警告" : "直播间已被切断")
            id = "notice-" + UUID().uuidString
        } else if command == "PREPARING" {
            system = true
            username = "系统"
            uid = 0
            text = "主播暂未开播"
            id = "preparing-" + UUID().uuidString
        } else { return nil }
    }
    func allows(owner:Int,words:BulletFilter,blocked:Set<Int>,minLevel:Int,formal:Bool,hideImages:Bool = false) -> Bool {
        if system || amount != nil || uid > 0 && uid == owner { return true }
        if hideImages && imageOnly { return false }
        if blocked.contains(uid) || !words.allows(Bullet(text:text)) { return false }
        if privileged { return true }
        if let level, level >= 0, level < minLevel { return false }
        if formal,let rank,rank < 10000 { return false }
        return true
    }
}
