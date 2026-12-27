// GPL-3.0 · NearbyProtocol, NearbyDuplexConnection and NearbyPlaybackBridge.
// Keep the wire DTOs separate from Media and the credentials in Library.
import Foundation
import CryptoKit
import Darwin

enum NearbyPolicy {
    static let port = 39327
    static let maxFrame = 32_768
    enum Issue:Error { case invalid,expired,unavailable }
    static func token() -> String {
        var random = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format:"%02x",UInt8.random(in:0...255,using:&random)) }.joined()
    }
    static func pin(_ data:Data) -> String {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
    static func verification(_ first:String,_ second:String) -> String {
        let value = pin(Data([first,second].sorted().joined(separator:":").utf8)).prefix(32).uppercased()
        return stride(from:0,to:32,by:4).map { String(value.dropFirst($0).prefix(4)) }.joined(separator:" ")
    }
    static func hex(_ value:String,_ length:Int = 32) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func local(_ address:String) -> Bool {
        // Numeric unicast only. Never resolve names from codes or messages.
        var v4 = in_addr()
        var v6 = in6_addr()
        guard (3...64).contains(address.utf8.count),address.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 46 || $0 == 58
        }) else { return false }
        if inet_pton(AF_INET,address,&v4) == 1 {
            let ip = UInt32(bigEndian:v4.s_addr)
            return ip >> 24 == 10 || ip >> 20 == 0xac1 || ip >> 16 == 0xc0a8 || ip >> 16 == 0xa9fe
        }
        guard inet_pton(AF_INET6,address,&v6) == 1 else { return false }
        return withUnsafeBytes(of:v6) { $0[0] & 0xfe == 0xfc || ($0[0] == 0xfe && $0[1] & 0xc0 == 0x80) }
    }
    static func clean(_ raw:String,_ count:Int) -> String {
        var value = ""
        var remaining = count
        for ch in raw {
            let cost = ch.utf16.count
            guard remaining >= cost else { break }
            if ch.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) }) {
                value.append(" ")
            } else { value.append(ch) }
            remaining -= cost
        }
        return value.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    enum Flight {
        enum Action { case send,cancel,stay }
        static func action(distance:Double,velocity:Double,height:Double) -> Action {
            guard height.isFinite,height > 0,distance.isFinite,velocity.isFinite else { return .stay }
            if distance >= 78 { return .cancel }
            if distance <= -min(98,height*0.16) || (distance <= -28 && velocity <= -750) { return .send }
            return .stay
        }
        static func seconds(velocity:Double?) -> Double {
            guard let velocity,velocity.isFinite else { return 0.31 }
            return (300 - 90 * min(3600,abs(velocity))/3600).rounded()/1000
        }
    }
    struct Peer:Codable,Equatable,Identifiable,Sendable {
        var id,name,pin,host:String
        var port:Int
        var deviceType = "phone"
        var valid:Bool {
            hex(pin,64) && id == String(pin.prefix(32)) && (1...40).contains(name.utf16.count) &&
                clean(name,40) == name && (1024...65535).contains(port) && local(host) &&
                ["phone","tablet","tv"].contains(deviceType)
        }
    }
    struct Code:Equatable,Sendable {
        let peer:Peer
        let token:String
        init?(peer:Peer,token:String) {
            guard peer.valid,hex(token) else { return nil }
            self.peer = peer
            self.token = token
        }
        init?(_ raw:String) {
            guard raw.utf16.count <= 2048,let url = URLComponents(string:raw.trimmingCharacters(in:.whitespacesAndNewlines)),
                  url.scheme == "bilipai-pair",url.host == "v1",url.path.isEmpty,url.port == nil,
                  url.user == nil,url.password == nil,url.fragment == nil,let items = url.queryItems else { return nil }
            var params = [String:String]()
            for item in items {
                guard let value = item.value,params.updateValue(value,forKey:item.name) == nil else { return nil }
            }
            guard let id = params["id"],let host = params["host"],let name = params["name"],
                  let pin = params["pin"],let port = Int(params["port"] ?? ""),let token = params["token"] else { return nil }
            self.init(peer:Peer(id:id,name:name,pin:pin,host:host,port:port,deviceType:params["type"] ?? "phone"),token:token)
        }
        var string:String? {
            var url = URLComponents()
            url.scheme = "bilipai-pair"
            url.host = "v1"
            url.queryItems = [("host",peer.host),("port",String(peer.port)),("id",peer.id),("name",peer.name),
                              ("type",peer.deviceType),("pin",peer.pin),("token",token)].map { URLQueryItem(name:$0.0,value:$0.1) }
            return url.string?.replacingOccurrences(of:"+",with:"%2B")
        }
    }
    static func cover(_ raw:String) -> String {
        let value = raw.hasPrefix("//") ? "https:" + raw :
            (raw.hasPrefix("http://") ? "https://" + raw.dropFirst(7) : raw)
        guard value.utf16.count <= 1024,let url = URLComponents(string:value),
              url.scheme == "https",url.user == nil,url.password == nil,url.port == nil,
              let host = url.host,host == "hdslb.com" || host.hasSuffix(".hdslb.com") else { return "" }
        return value
    }
    static func bv(_ value:String) -> Bool {
        value.utf8.count == 12 && value.prefix(2).uppercased() == "BV" &&
            value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }
    struct Item:Codable,Equatable,Sendable {
        var bvid = "",cid = 0,title = "",cover = "",owner = "",duration = 0
        var isBangumi = false,seasonId = 0,epId = 0
        var valid:Bool {
            title.utf16.count <= 120 && owner.utf16.count <= 48 && duration >= 0 && cid >= 0 &&
                NearbyPolicy.cover(cover) == cover &&
                (isBangumi ? seasonId > 0 && epId > 0 && (bvid.isEmpty || bv(bvid)) : bv(bvid))
        }
        func matches(_ video:Video) -> Bool {
            if video.mediaType == "bangumi" { return isBangumi && epId == video.epId && seasonId == video.seasonId }
            return video.mediaType == "video" && !isBangumi && bvid.lowercased() == video.bvid.lowercased() &&
                (cid == 0 || cid == video.cid)
        }
    }
    struct Queue:Codable,Equatable,Sendable {
        var items:[Item]
        var currentIndex:Int
        var playMode = ""
        var isExternal = false
        var externalSource = ""
        func valid(for video:Video) -> Bool {
            (1...24).contains(items.count) && items.indices.contains(currentIndex) &&
                items[currentIndex].matches(video) && playMode.utf16.count <= 24 && externalSource.utf16.count <= 24 &&
                items.allSatisfy(\.valid)
        }
        static func window(_ items:[Item],index:Int,mode:String,external:String,video:Video) -> Self? {
            guard items.count > 1,let match = (items.indices.contains(index) && items[index].matches(video) ?
                index : items.firstIndex(where:{ $0.matches(video) })) else { return nil }
            let end = min(items.count,max(0,match - 6) + 24)
            var result = Self(items:[],currentIndex:-1,playMode:mode,isExternal:!external.isEmpty,externalSource:external)
            for i in max(0,end-24)..<end where items[i].valid {
                if i == match { result.currentIndex = result.items.count }
                result.items.append(items[i])
            }
            return result.items.count > 1 && result.valid(for:video) ? result : nil
        }
    }
    struct Video:Codable,Equatable,Sendable {
        var bvid = "",cid = 0,positionMs = 0,speed:Float = 1
        var title = "",cover = "",mediaType = "video",seasonId = 0,epId = 0,roomId = 0,uname = ""
        var playing = true,updatedAtMs = 0
        var queue:Queue?
        var qualityId = 0,qualityLabel = ""
        var danmakuEnabled:Bool?
        var audioQualityId = 0,audioQualityLabel = "",audioLang = "",audioLangLabel = ""
        var audioOnly = false
        var valid:Bool {
            guard title.utf16.count <= 200,uname.utf16.count <= 64,NearbyPolicy.cover(cover) == cover,
                  (0...100000).contains(qualityId),(0...100000).contains(audioQualityId),
                  qualityLabel.utf16.count <= 24,audioQualityLabel.utf16.count <= 24,
                  audioLang.utf16.count <= 16,audioLangLabel.utf16.count <= 24,
                  (0...604800000).contains(positionMs),speed.isFinite,(0.25...4).contains(speed),
                  queue?.valid(for:self) != false else { return false }
            switch mediaType {
            case "video":return bv(bvid) && cid > 0
            case "bangumi":return seasonId > 0 && epId > 0 && (bvid.isEmpty || bv(bvid)) && cid >= 0
            case "live":return roomId > 0 && queue == nil
            default:return false
            }
        }
        var key:String {
            switch mediaType {
            case "bangumi":return "bangumi:\(seasonId):\(epId)"
            case "live":return "live:\(roomId)"
            default:return "video:\(bvid):\(cid)"
            }
        }
        func stillPlaying(_ latest:Self,elapsed:TimeInterval) -> Bool {
            guard key == latest.key,playing == latest.playing,audioOnly == latest.audioOnly,
                  speed == latest.speed,elapsed.isFinite,elapsed >= 0 else { return false }
            guard mediaType != "live" else { return true }
            let advance = playing ? elapsed * 1000 * Double(speed) : 0
            let delta = Double(latest.positionMs) - Double(positionMs)
            return latest.positionMs >= 0 && delta >= -3000 && delta <= advance + 3000
        }
        var qualityText:String {
            let raw = clean(qualityLabel,24)
            if !raw.isEmpty && raw != "自动" { return raw }
            let live = [30000:"杜比",25000:"4K",20000:"4K",10000:"原画",400:"蓝光",250:"超清",150:"高清",80:"流畅"]
            let ordinary = [129:"HDR Vivid",127:"8K",126:"杜比视界",125:"HDR",120:"4K",116:"1080P60",
                            112:"1080P+",100:"智能修复",80:"1080P",74:"720P60",64:"720P",32:"480P",16:"360P"]
            return (mediaType == "live" ? live : ordinary)[qualityId] ?? ""
        }
        var audioText:String {
            let raw = clean(audioQualityLabel,24)
            if !raw.isEmpty && raw != "自动" { return raw }
            return [30250:"杜比全景声",30251:"Hi-Res",30280:"192K",30232:"132K",30216:"64K"][audioQualityId] ?? ""
        }
        var languageText:String {
            let language = clean(audioLang,16)
            let label = clean(audioLangLabel,24)
            return language.isEmpty || label.isEmpty ? language : label
        }
        func preferenceSummary(speed includeSpeed:Bool) -> String {
            var values = [qualityText]
            if audioQualityId == 30250 || audioQualityId == 30251 { values.append(audioText) }
            values.append(languageText)
            if includeSpeed,mediaType != "live",speed.isFinite,abs(speed - 1) >= 0.01 {
                values.append(speed.formatted(.number.precision(.fractionLength(0...2))) + "×")
            }
            if let enabled = danmakuEnabled { values.append(enabled ? "弹幕开" : "弹幕关") }
            return values.filter { !$0.isEmpty }.joined(separator:" · ")
        }
        var presence:Self {
            var light = self
            light.queue = nil
            return light
        }
    }
    // NearbyHandoffHost samples every six seconds. Wall-clock timestamps,
    // covers and sub-bucket progress are deliberately not part of the key.
    struct Presence:Equatable,Sendable {
        let key:String
        let bucket,quality,audio:Int
        let language:String
        let speed:Float
        let playing,audioOnly:Bool
        let danmaku:Bool?
        init(_ video:Video) {
            key = video.key
            bucket = video.mediaType == "live" ? 0 : video.positionMs / 5000
            quality = video.qualityId
            audio = video.audioQualityId
            language = video.audioLang
            speed = video.speed
            playing = video.playing
            audioOnly = video.audioOnly
            danmaku = video.danmakuEnabled
        }
    }
    static func autoReceive(enabled:Bool,pull:Bool,replaces:Bool) -> Bool {
        enabled && !pull && !replaces
    }
    static func listenPort(_ raw:String) -> Int? {
        guard (4...5).contains(raw.utf8.count),raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(raw),(1024...65535).contains(number) else { return nil }
        return number
    }
    static func listenAddress(_ requested:String,available:[String]) -> String? {
        let safe = available.filter { !$0.contains(":") && local($0) }
        return safe.contains(requested) ? requested : safe.first
    }
    static func reconnectDelay(own:String,peer:String) -> TimeInterval {
        !own.isEmpty && !peer.isEmpty && own < peer ? 0 : 1.8
    }
    struct Message:Codable,Sendable {
        var version = 3
        var requestId = "",replyTo = "",transferId = ""
        var kind:String
        var id:String
        var name = "",deviceType = "phone",token = ""
        var video:Video?
        var peer:Peer?
        var accepted = false
        var valid:Bool {
            guard version == 3,hex(id),(1...24).contains(kind.utf8.count),name.utf16.count <= 40,
                  deviceType.utf16.count <= 16,token.isEmpty || hex(token),
                  transferId.isEmpty || hex(transferId),video?.valid != false,peer?.valid != false,
                  (requestId.isEmpty && hex(replyTo)) || (replyTo.isEmpty && hex(requestId)) else { return false }
            return kind != "presence" || video?.queue == nil
        }
        func frame() throws -> Data {
            guard valid else { throw Issue.invalid }
            let body = try JSONEncoder().encode(self)
            guard body.count <= maxFrame else { throw Issue.invalid }
            var size = UInt32(body.count).bigEndian
            var data = withUnsafeBytes(of:&size) { Data($0) }
            data.append(body)
            return data
        }
        static func length(_ header:Data) throws -> Int {
            guard header.count == 4 else { throw Issue.invalid }
            let size = header.reduce(0) { ($0 << 8) | Int($1) }
            guard (1...maxFrame).contains(size) else { throw Issue.invalid }
            return size
        }
        static func read(_ body:Data,from pin:String) throws -> Self {
            guard (1...maxFrame).contains(body.count) else { throw Issue.invalid }
            let message = try JSONDecoder().decode(Self.self,from:body)
            guard message.valid,message.id == String(pin.prefix(32)) else { throw Issue.invalid }
            return message
        }
    }
}
