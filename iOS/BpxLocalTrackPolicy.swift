// GPL-3.0 · BpxOfflineCodec, BpxCompatibility, BpxSettingsPolicy and BpxModels
import Foundation
import CryptoKit

// A literal-only reader. Never run a script to read its manifest. Require the
// canonical globalThis.BPX declaration so a comment or string cannot supply it.
private struct TrackManifestReader {
    private let bytes:[UInt8]
    private var i = 0
    private let problem = Failure("需要静态声明 globalThis.BPX 的 manifest 和 handlers，清单中请使用字面量。")
    init(_ script:String) {
        bytes = Array(script.utf8)
        if bytes.starts(with:[0xEF,0xBB,0xBF]) { i = 3 }
    }
    private var next:UInt8? { i < bytes.count ? bytes[i] : nil }
    private mutating func take(_ byte:UInt8) -> Bool {
        guard next == byte else { return false }
        i += 1
        return true
    }
    private mutating func whitespace() throws {
        while let c = next {
            if [9,10,13,32].contains(c) { i += 1; continue }
            guard c == 47,i + 1 < bytes.count else { break }
            if bytes[i+1] == 47 {
                i += 2
                while let byte = next,byte != 10,byte != 13 { i += 1 }
            } else if bytes[i+1] == 42 {
                i += 2
                while i+1 < bytes.count && (bytes[i] != 42 || bytes[i+1] != 47) { i += 1 }
                guard i+1 < bytes.count else { throw problem }
                i += 2
            } else { break }
        }
    }
    private mutating func require(_ byte:UInt8) throws {
        try whitespace()
        guard take(byte) else { throw problem }
    }
    private mutating func quoted() throws -> String {
        guard let quote = next,quote == 34 || quote == 39 else { throw problem }
        i += 1
        var json:[UInt8] = [34]
        while let c = next {
            i += 1
            if c == quote {
                json.append(34)
                guard let value = try JSONSerialization.jsonObject(with:Data(json),options:.fragmentsAllowed) as? String
                else { throw problem }
                return value
            }
            if c == 92 {
                guard let escaped = next else { throw problem }
                i += 1
                if escaped != 39 { json.append(92) }
                json.append(escaped)
            } else {
                if c == 34 { json.append(92) }
                json.append(c)
            }
        }
        throw problem
    }
    private mutating func name() throws -> String {
        try whitespace()
        if next == 34 || next == 39 { return try quoted() }
        let start = i
        while let c = next,(65...90).contains(c) || (97...122).contains(c) ||
                c == 95 || c == 36 || (i > start && (48...57).contains(c)) { i += 1 }
        guard i > start else { throw problem }
        return String(decoding:bytes[start..<i],as:UTF8.self)
    }
    private mutating func literal(_ depth:Int) throws -> Any {
        guard depth < 24 else { throw problem }
        try whitespace()
        if take(123) {
            var result:[String:Any] = [:]
            try whitespace()
            while !take(125) {
                let key = try name()
                guard result[key] == nil,!["__proto__","prototype","constructor"].contains(key) else { throw problem }
                try require(58)
                result[key] = try literal(depth+1)
                try whitespace()
                if !take(44) { try require(125); break }
                try whitespace()
            }
            return result
        }
        if take(91) {
            var values:[Any] = []
            try whitespace()
            while !take(93) {
                values.append(try literal(depth+1))
                try whitespace()
                if !take(44) { try require(93); break }
                try whitespace()
            }
            return values
        }
        if next == 34 || next == 39 { return try quoted() }
        let start = i
        while let c = next,![9,10,13,32,44,47,93,125].contains(c) { i += 1 }
        guard i > start,i-start <= 64 else { throw problem }
        let value = try JSONSerialization.jsonObject(with:Data(bytes[start..<i]),options:.fragmentsAllowed)
        guard value is NSNull || (value as? NSNumber)?.doubleValue.isFinite == true else { throw problem }
        return value
    }
    mutating func manifest() throws -> [String:Any] {
        guard try name() == "globalThis" else { throw problem }
        try require(46)
        guard try name() == "BPX" else { throw problem }
        try require(61)
        try require(123)
        guard try name() == "manifest" else { throw problem }
        try require(58)
        guard let result = try literal(0) as? [String:Any] else { throw problem }
        try require(44)
        guard try name() == "handlers" else { throw problem }
        try require(58)
        try require(123)
        // Match the upstream forbidden-global preflight. The actual capability
        // boundary is the isolated worker with no host APIs and a denying CSP.
        let handlers = String(decoding:bytes[i...],as:UTF8.self)
        let blocked = #"\b(eval|XMLHttpRequest|localStorage|sessionStorage|WebSocket|WebTransport|RTCPeerConnection|fetch|importScripts|indexedDB|postMessage|document|window|navigator)\b|\bBiliPai\s*\.\s*(http|ws|storage)\b"#
        guard handlers.range(of:blocked,options:.regularExpression) == nil else {
            throw Failure("脚本引用了离线轨道不允许的全局接口。")
        }
        return result
    }
}

struct BpxLocalTrack:Identifiable,Sendable {
    static let maxSource = 192 * 1024
    let source,id,title,author,version,summary,license:String
    let entry,digest:String
    // Only single-mount, local scripts are admitted. A track mount can
    // never subscribe to events or issue a player control action.
    struct Subscription:Sendable {
        let events:Set<BpxControl.Event>
        let position,canControl:Bool
        func accepts(_ event:BpxControl.Event) -> Bool { events.isEmpty || events.contains(event) }
    }
    let subscription:Subscription?
    var slot:String { subscription == nil ? "player.track" : "player.control" }
    let metadata:Bool
    let protocolVersion:Int
    private let defaults:Data
    var settings:[String:Any] {
        (try? JSONSerialization.jsonObject(with:defaults)) as? [String:Any] ?? [:]
    }
    private static func integer(_ raw:Any?,default fallback:Int) -> Int? {
        guard let raw else { return fallback }
        guard let number = raw as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(number.stringValue)
    }
    private static func identifier(_ text:String) -> Bool {
        text.range(of:#"^[A-Za-z_$][A-Za-z0-9_$]{0,127}\z"#,options:.regularExpression) != nil &&
            !["__proto__","constructor","prototype"].contains(text)
    }
    private static func flag(_ raw:Any) -> Bool? {
        guard let n = raw as? NSNumber,CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }
    private static func permissions(_ value:Any?) throws -> Bool {
        guard let value else { return false }
        let denied = Failure("仅允许 player.track 读取公开视频元数据，不允许联网、存储、事件或其他权限。")
        guard let grants = value as? [String:Any] else { throw denied }
        var metadata = false
        for (key,value) in grants {
            switch key {
            case "videoContext":
                guard let fields = value as? [String],fields.isEmpty || fields == ["metadata"] else { throw denied }
                metadata = fields == ["metadata"]
            case "events","networkDomains":
                guard (value as? [String])?.isEmpty == true else { throw denied }
            case "storage","externalPlayback","clipboardWrite","openExternalLink","draftRead","playerControl":
                guard flag(value) == false else { throw denied }
            default:throw denied
            }
        }
        return metadata
    }
    private static func playerPermissions(_ raw:Any?) throws -> (Bool,Subscription) {
        let denied = Failure("此播放器事件扩展申请了不支持的权限或事件。仅允许本机运行。")
        guard let values = (raw ?? [:]) as? [String:Any] else { throw denied }
        var fields = Set<String>()
        var events = Set<BpxControl.Event>()
        var control = false
        for (key,value) in values {
            switch key {
            case "videoContext":
                guard let names = value as? [String],names.allSatisfy({ ["metadata","playbackPosition"].contains($0) }) else { throw denied }
                fields = Set(names)
            case "playerControl":
                guard let allowed = flag(value) else { throw denied }
                control = allowed
            case "events":
                guard let names = value as? [String] else { throw denied }
                for name in names {
                    guard let event = BpxControl.Event(rawValue:name) else { throw denied }
                    events.insert(event)
                }
            case "networkDomains":
                guard (value as? [String])?.isEmpty == true else { throw denied }
            case "storage","externalPlayback","clipboardWrite","openExternalLink","draftRead":
                guard flag(value) == false else { throw denied }
            default:throw denied
            }
        }
        return (fields.contains("metadata"),Subscription(events:events,position:fields.contains("playbackPosition"),canControl:control))
    }
    private static func settingDefaults(_ raw:Any?) throws -> Data {
        let unsupported = Failure("该脚本的设置项无效，或要求输入密钥和其他非默认值。")
        guard let fields = (raw ?? []) as? [[String:Any]] else { throw unsupported }
        var result:[String:Any] = [:]
        for field in fields {
            guard let type = field["type"] as? String,let key = field["key"] as? String,
                  !key.trimmed.isEmpty,!["__proto__","constructor","prototype"].contains(key) else { throw unsupported }
            if type == "header" || type == "divider" { continue }
            guard result[key] == nil else { throw unsupported }
            let value = field["default"]
            if value == nil,field["required"] as? Bool == true { throw unsupported }
            switch type {
            case "switch":
                guard let flag = Self.flag(value ?? false) else { throw unsupported }
                result[key] = flag
            case "slider":
                guard let low = (field["min"] ?? 0) as? NSNumber,let high = (field["max"] ?? 100) as? NSNumber,
                      let n = (value ?? low) as? NSNumber,high.doubleValue > low.doubleValue,
                      (low.doubleValue...high.doubleValue).contains(n.doubleValue) else { throw unsupported }
                result[key] = n
            case "select","segment":
                guard let options = field["options"] as? [[String:Any]],
                      let first = options.first?["value"] as? String,let chosen = (value ?? first) as? String,
                      options.contains(where:{ $0["value"] as? String == chosen }) else { throw unsupported }
                result[key] = chosen
            case "text":
                guard let text = (value ?? "") as? String else { throw unsupported }
                result[key] = text
            case "stringList":
                guard let list = (value ?? []) as? [String] else { throw unsupported }
                result[key] = list
            default:throw unsupported
            }
        }
        return try JSONSerialization.data(withJSONObject:result)
    }
    init(_ source:String) throws {
        guard !source.isEmpty,source.utf8.count <= Self.maxSource else { throw Failure("扩展必须是 192 KB 以内的 UTF-8 文件。") }
        var reader = TrackManifestReader(source)
        let manifest = try reader.manifest()
        guard let level = Self.integer(manifest["bpxVersion"],default:2),(1...2).contains(level),
              let minimum = Self.integer(manifest["minAppVersionCode"],default:1),(1...700).contains(minimum)
        else { throw Failure("仅支持 BPX 1 和 2，兼容上游构建 700。") }
        guard let id = manifest["id"] as? String,id.count <= 64,
              id.range(of:#"^[a-z0-9]+(\.[a-z0-9_]+){1,4}\z"#,options:.regularExpression) != nil,
              let title = (manifest["name"] as? String)?.trimmed,!title.isEmpty,
              let author = ((manifest["author"] as? [String:Any])?["name"] as? String)?.trimmed,!author.isEmpty,
              let version = (manifest["version"] ?? "1.0.0") as? String,
              version.range(of:#"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?\z"#,options:.regularExpression) != nil
        else { throw Failure("扩展标识、名称、作者或版本无效。") }
        guard let mounts = manifest["mounts"] as? [[String:Any]],mounts.count == 1,
              let mount = mounts.first,let slot = mount["slot"] as? String,
              slot == "player.track" || (slot == "player.control" && level == 2)
        else { throw Failure("只支持一个播放轨道挂载或 BPX 2 播放控制挂载。") }
        let entry:String
        if slot == "player.control" {
            guard let handler = mount["entry"] as? String,Self.identifier(handler) else {
                throw Failure("请在 player.control 中明确指定处理函数。")
            }
            entry = handler
            let grants = try Self.playerPermissions(manifest["permissions"])
            metadata = grants.0
            subscription = grants.1
        } else {
            guard let handler = (mount["entry"] ?? "loadTracks") as? String,Self.identifier(handler)
            else { throw Failure("播放轨道的处理函数名无效。") }
            entry = handler
            metadata = try Self.permissions(manifest["permissions"])
            subscription = nil
        }
        self.source = source
        self.id = id
        self.title = title
        self.author = author
        self.version = version
        self.entry = entry
        self.protocolVersion = level
        summary = manifest["description"] as? String ?? ""
        license = manifest["license"] as? String ?? ""
        defaults = try Self.settingDefaults(manifest["settings"])
        digest = SHA256.hash(data:Data(source.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    func context(_ input:[String:Any]) throws -> [String:Any] {
        if let subscription {
            guard let name = input["event"] as? String,let event = BpxControl.Event(rawValue:name),
                  subscription.accepts(event) else { throw Failure("未订阅该播放事件。") }
            var output:[String:Any] = ["event":name]
            if metadata {
                for key in ["bvid","aid","cid","durationSec"] { output[key] = input[key] }
            }
            if subscription.position {
                for key in ["positionMs","rate","isPlaying"] { output[key] = input[key] }
            }
            return output
        }
        guard metadata else { return [:] }
        guard let bv = input["bvid"] as? String,bv.range(of:#"^BV[A-Za-z0-9]{10}\z"#,options:.regularExpression) != nil,
              let cid = Self.integer(input["cid"],default:0),cid > 0 else { throw Failure("当前视频信息不完整。") }
        return ["bvid":bv,"cid":cid,"aid":max(0,Self.integer(input["aid"],default:0) ?? 0),
                "title":input["title"] as? String ?? "","desc":input["desc"] as? String ?? "",
                "url":"https://www.bilibili.com/video/" + bv,
                "durationSec":max(0,Self.integer(input["durationSec"],default:0) ?? 0)]
    }
}
