// GPL-3.0 · DanmakuProtocol, LiveDanmakuClient, LiveRealtimeMessagePolicy
import Foundation
import Compression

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

struct LiveLine: Identifiable,Sendable {
    let id, username, text:String
    let uid:Int
    var level:Int?
    var rank:Int?
    var privileged = false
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
            id = (extra?["id_str"].text ?? "").or(meta[4].text + "-" + String(uid) + "-" + text)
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
        } else { return nil }
    }
    func allows(owner:Int,words:BulletFilter,blocked:Set<Int>,minLevel:Int,formal:Bool) -> Bool {
        if amount != nil || uid > 0 && uid == owner { return true }
        if blocked.contains(uid) || !words.allows(Bullet(text:text)) { return false }
        if privileged { return true }
        if let level, level >= 0, level < minLevel { return false }
        if formal,let rank,rank < 10000 { return false }
        return true
    }
}
