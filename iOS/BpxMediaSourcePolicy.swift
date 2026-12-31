// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai 710 BpxOfflineCodec, BpxCompatibility, BpxSandboxRuntime,
// BpxPolicy and BpxNetworkGuard. This type only reads data. The isolated
// runtime is responsible for preventing script network and storage access.
import Foundation
import CryptoKit

struct BpxMediaSource:Identifiable,Sendable {
    struct Mount:Identifiable,Sendable,Hashable {
        let id,title,entry,slot:String
        let priority:Int
    }
    // BpxSearchSourcesEntryBar sorts within each installed extension.
    // Sorting the manifest itself would change the default detail resolver.
    var searches:[Mount] {
        mounts.filter { $0.slot == "search.source" }.sorted { $0.priority > $1.priority }
    }
    struct SearchSubmission:Equatable,Sendable {
        let query:String
        let scope:HistoryScope
        let id = UUID()
        init?(_ text:String,scope:HistoryScope,hidden:Bool) {
            let value = text.trimmed
            guard !hidden,!value.isEmpty else { return nil }
            query = value
            self.scope = scope
        }
        func permits(_ input:String,current:HistoryScope,loggedIn:Int?,hidden:Bool) -> Bool {
            !hidden && scope.accepts(current,loggedIn:loggedIn) && input.trimmed.utf8.elementsEqual(query.utf8)
        }
    }
    let source,id,title,version,author,summary,provider:String
    let declaresUserDomains:Bool
    private(set) var mounts:[Mount]
    private let form:BpxForm
    var settings:[String:Any] { form.typed([:]) }

    private static let handlers = [
        "channel.feed":"loadChannelFeed","search.source":"search",
        "media.detail":"loadMediaDetail","media.resolve":"resolveMedia"
    ]
    private static func integer(_ raw:Any?,fallback:Int) -> Int? {
        guard let raw else { return fallback }
        guard let number = raw as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(number.stringValue)
    }
    private static func flag(_ raw:Any?) -> Bool? {
        guard let number = raw as? NSNumber,CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
    private static func grants(_ raw:Any?) throws -> Bool {
        let denied = Failure("离线媒体源仅允许外部播放。不能申请脚本联网、存储、播放器控制或其他权限。")
        guard let values = raw as? [String:Any],flag(values["externalPlayback"]) == true else { throw denied }
        for (key,value) in values {
            switch key {
            case "externalPlayback":break
            case "userDomains":guard flag(value) != nil else { throw denied }
            case "networkDomains","videoContext","events","managedAi":
                guard (value as? [String])?.isEmpty == true else { throw denied }
            case "storage","clipboardWrite","openExternalLink","draftRead","playerControl":
                guard flag(value) == false else { throw denied }
            default:throw denied
            }
        }
        return flag(values["userDomains"]) == true
    }

    // The official external-vod template declares a dormant user endpoint.
    // Preserve an empty setting for its demo path, never authorize the host.
    private static func offlineForm(_ raw:Any?,userDomains:Bool) throws -> BpxForm {
        guard let fields = (raw ?? []) as? [[String:Any]] else { throw Failure("媒体源设置格式有误。") }
        if userDomains,!fields.contains(where:{ $0["type"] as? String == "url" }) {
            throw Failure("声明 userDomains 的扩展应提供 URL 设置。")
        }
        var offline = [[String:Any]]()
        for var field in fields {
            switch field["type"] as? String {
            case "header","divider":continue
            case "url":
                guard field["default"] == nil || field["default"] is NSNull else {
                    throw Failure("自定义端点不能设置默认值。")
                }
                field["type"] = "text"
                field["default"] = ""
            case "secret":throw Failure("离线媒体源无法申请密钥。")
            default:break
            }
            offline.append(field)
        }
        return try BpxForm(offline)
    }

    // The literal reader consumes exactly the first manifest. Only the
    // handlers object, the package terminator and comments may follow it.
    // Refuse a second manifest or an executable trailing reassignment.
    private static func finishPackage(_ bytes:ArraySlice<UInt8>) throws {
        let invalid = Failure("媒体源必须仅静态声明一份 globalThis.BPX 清单与处理函数。")
        var code = [UInt8]()
        var index = bytes.startIndex
        var depth = 1
        while index < bytes.endIndex {
            let byte = bytes[index]
            index += 1
            if byte == 47,index < bytes.endIndex {
                if bytes[index] == 47 {
                    index += 1
                    while index < bytes.endIndex,bytes[index] != 10,bytes[index] != 13 { index += 1 }
                    code.append(32)
                    continue
                }
                if bytes[index] == 42 {
                    index += 1
                    while index+1 < bytes.endIndex,bytes[index] != 42 || bytes[index+1] != 47 { index += 1 }
                    guard index+1 < bytes.endIndex else { throw invalid }
                    index += 2
                    code.append(32)
                    continue
                }
            }
            if depth == 0 {
                if ![9,10,13,32].contains(byte) { code.append(byte) }
                continue
            }
            if byte == 34 || byte == 39 || byte == 96 {
                var terminated = false
                while index < bytes.endIndex {
                    let item = bytes[index]
                    index += 1
                    if item == 92 { index += 1;continue }
                    if item == byte { terminated = true;break }
                }
                guard terminated else { throw invalid }
                code.append(32)
                continue
            }
            if byte == 123 { depth += 1 }
            if byte == 125 { depth -= 1 }
            code.append(byte)
            if depth == 0 { code.append(0) }
        }
        guard depth == 0,let split = code.firstIndex(of:0) else { throw invalid }
        let tail = String(decoding:code[(split+1)...],as:UTF8.self).filter { !$0.isWhitespace }
        guard ["}","};",",}",",};"].contains(tail) else { throw invalid }
        let handlers = String(decoding:code[..<split],as:UTF8.self)
        let unavailable = #"\b(?:globalThis|BiliPai|localStorage|sessionStorage|indexedDB|XMLHttpRequest|WebSocket|WebTransport|Worker|importScripts|fetch|postMessage|eval)\b|\bimport\s*\("#
        guard handlers.range(of:unavailable,options:.regularExpression) == nil else {
            throw Failure("离线处理函数不能访问宿主全局对象、存储或网络接口。")
        }
    }

    init(_ source:String) throws {
        guard !source.isEmpty,source.utf8.count <= BpxLocalTrack.maxSource,!source.contains("\0") else {
            throw Failure("媒体扩展必须为 192 KiB 以内的 UTF-8 脚本。")
        }
        var reader = TrackManifestReader(source)
        let manifest = try reader.manifest()
        try Self.finishPackage(reader.remainingBytes)
        guard Self.integer(manifest["bpxVersion"],fallback:2) == 2,
              let minimum = Self.integer(manifest["minAppVersionCode"],fallback:1),(1...Pai.upstreamBuild).contains(minimum) else {
            throw Failure("仅支持与上游构建 \(Pai.upstreamBuild) 兼容的 BPX v2 媒体源。")
        }
        guard let id = manifest["id"] as? String,id.utf8.count <= 64,
              id.range(of:#"^[a-z0-9]+(\.[a-z0-9_]+){1,4}\z"#,options:.regularExpression) != nil,
              let title = (manifest["name"] as? String)?.trimmed,!title.isEmpty,
              let author = ((manifest["author"] as? [String:Any])?["name"] as? String)?.trimmed,!author.isEmpty,
              let version = (manifest["version"] ?? "1.0.0") as? String,
              version.range(of:#"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?\z"#,options:.regularExpression) != nil
        else { throw Failure("媒体源 ID、名称、作者或版本号无效。") }
        let domains = try Self.grants(manifest["permissions"])
        let allowed:Set<String> = ["bpxVersion","id","name","version","description","license","licenseNote","author",
                                   "mounts","permissions","settings","rules","skin","composer","minAppVersionCode"]
        guard Set(manifest.keys).isSubset(of:allowed),(manifest["skin"] ?? NSNull()) is NSNull,
              (manifest["composer"] ?? NSNull()) is NSNull,((manifest["rules"] ?? []) as? [Any])?.isEmpty == true else {
            throw Failure("清单包含离线媒体源不支持的声明。")
        }
        let invalid = Failure("仅支持频道、搜索、详情和解析播放源四种挂载，同一插槽的 ID 不能重复。")
        guard let entries = manifest["mounts"] as? [[String:Any]],!entries.isEmpty else { throw invalid }
        var mounts = [Mount]()
        var seen = [String:Set<String>]()
        for row in entries {
            guard let slot = row["slot"] as? String,let fallback = Self.handlers[slot],
                  let key = (row["id"] ?? "main") as? String,!key.trimmed.isEmpty,
                  key.rangeOfCharacter(from:.controlCharacters) == nil,seen[slot,default:[]].insert(key).inserted,
                  let label = (row["title"] ?? "") as? String,
                  let priority = Self.integer(row["priority"],fallback:0),Int32(exactly:priority) != nil,
                  row["entry"] == nil || row["entry"] is NSNull || row["entry"] is String else { throw invalid }
            let entry = ((row["entry"] as? String)?.trimmed ?? "").or(fallback)
            guard entry.range(of:#"^[A-Za-z_$][A-Za-z0-9_$]{0,127}\z"#,options:.regularExpression) != nil,
                  !["__proto__","prototype","constructor"].contains(entry) else { throw invalid }
            mounts.append(.init(id:key,title:label.trimmed.or(title),entry:entry,slot:slot,priority:priority))
        }
        self.source = source
        self.id = id
        self.title = title
        self.version = version
        self.author = author
        self.summary = manifest["description"] as? String ?? ""
        self.mounts = mounts
        declaresUserDomains = domains
        form = try Self.offlineForm(manifest["settings"],userDomains:domains)
        // An ID and a version are not publisher authentication. The caller
        // grants each distinct byte sequence its own local namespace.
        provider = "bpx." + SHA256.hash(data:Data(source.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    func validate(_ result:Wire,for mount:Mount) throws {
        guard mounts.contains(mount) else { throw Failure("此挂载不属于当前媒体源。") }
        guard let object = result.valueMap,JSONSerialization.isValidJSONObject(object),
              let bytes = try? JSONSerialization.data(withJSONObject:object,options:[.withoutEscapingSlashes]),
              bytes.count <= BpxStoragePolicy.maxResultBytes else { throw Failure("媒体源返回格式错误或内容超过 1 MiB。") }
        switch mount.slot {
        case "channel.feed","search.source":
            try Output.feed(object,"items")
            if mount.slot == "channel.feed" { _ = try Output.rows(object,"categories") }
        case "media.detail":try Output.detail(object)
        case "media.resolve":try Output.playable(object,required:true)
        default:throw Failure("不支持此媒体挂载。")
        }
    }

    private enum Output {
        typealias Object = [String:Any]
        static func rows(_ object:Object,_ key:String) throws -> [Object] {
            guard let values = (object[key] ?? []) as? [Object] else { throw Failure("媒体源的 \(key) 应为对象列表。") }
            return values
        }
        private static func text(_ object:Object,_ key:String) throws -> String {
            guard let value = object[key],!(value is NSNull) else { return "" }
            guard let text = value as? String else { throw Failure("媒体源的 \(key) 应为文字。") }
            return text.trimmed
        }
        private static func title(_ object:Object) throws {
            guard !(try text(object,"title")).isEmpty else { throw Failure("条目、详情或选集缺少标题。") }
        }
        private static func media(_ object:Object,_ key:String,required:Bool = false) throws {
            let raw = try text(object,key)
            if raw.isEmpty && !required { return }
            guard let scheme = raw.range(of:"://"),["http","https"].contains(raw[..<scheme.lowerBound].lowercased()),
                  let url = BpxMenuPolicy.mediaURL(raw),url.user == nil,url.password == nil else {
                throw Failure("外部媒体地址必须使用不含凭据的公网 HTTP 或 HTTPS。")
            }
            let authority = raw[scheme.upperBound...].prefix { !"/?#".contains($0) }
            guard !authority.isEmpty,!authority.contains("%"),!authority.contains("@"),
                  authority.utf8.allSatisfy({ $0 < 128 }) else { throw Failure("媒体来源主机格式不一致。") }
        }
        private static func dictionary(_ item:Object,_ key:String) throws -> [String:String] {
            guard let values = (item[key] ?? [String:String]()) as? [String:String],values.count <= 24 else {
                throw Failure("\(key) 必须为不超过 24 项的文字字典。")
            }
            return values
        }
        private static func validateHeaders(_ stream:Object) throws {
            let headers = try dictionary(stream,"headers")
            let forbidden:Set<String> = ["authorization","proxy-authorization","cookie","cookie2","set-cookie",
                                         "host","content-length","transfer-encoding","connection","x-api-key"]
            var seen = Set<String>()
            for (key,value) in headers {
                let name = key.lowercased()
                guard key.range(of:#"^[A-Za-z0-9!#$%&'*+.^_|\x60~-]+\z"#,options:.regularExpression) != nil,
                      !forbidden.contains(name),seen.insert(name).inserted,
                      value.rangeOfCharacter(from:.controlCharacters) == nil,
                      name != "user-agent" || value.utf8.count <= 512 else {
                    throw Failure("媒体请求头含凭据、重复项或无效字段。")
                }
            }
        }
        private static func checkTypes(_ item:Object,strings:[String] = [],flags:[String] = [],numbers:[String] = []) throws {
            for key in strings { _ = try text(item,key) }
            for key in flags where item[key] != nil {
                guard BpxMediaSource.flag(item[key]) != nil else { throw Failure("媒体源的 \(key) 应为布尔值。") }
            }
            for key in numbers where item[key] != nil && !(item[key] is NSNull) {
                guard let number = item[key] as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite else { throw Failure("媒体源的 \(key) 应为有限数值。") }
            }
        }
        static func playable(_ item:Object,required:Bool) throws {
            // The shared player also reads legacy videoUrl. BPX must send
            // every playable URL through a validated streams entry instead.
            guard try text(item,"videoUrl").isEmpty,try text(item,"openUri").isEmpty else {
                throw Failure("媒体源未获准使用旧版直链字段或打开外部链接。")
            }
            try checkTypes(item,strings:["id","title","subtitle","mediaId","detailId","mediaKind"],
                           flags:["isLive","playable"],numbers:["durationSec","defaultStreamIndex"])
            try media(item,"coverUrl")
            let streams = try rows(item,"streams")
            guard !required || !streams.isEmpty else { throw Failure("未解析到可播放线路。") }
            guard streams.count <= 32 else { throw Failure("播放线路不能超过 32 条。") }
            for stream in streams {
                try media(stream,"url",required:true)
                try media(stream,"audioUrl")
                try validateHeaders(stream)
                try checkTypes(stream,strings:["id","title","mimeType","quality"],flags:["isLive"],numbers:["expiresAtMs"])
            }
            guard item["subtitles"] != nil || item["danmaku"] != nil || item["chapters"] != nil || item["markers"] != nil else { return }
            let tracks = try rows(item,"subtitles")
            guard tracks.count <= 32 else { throw Failure("外挂字幕轨不能超过 32 条。") }
            for track in tracks {
                try checkTypes(track,strings:["id","label","language","mimeType"],flags:["isDefault"])
                try media(track,"url")
                for cue in try rows(track,"cues") {
                    try checkTypes(cue,strings:["content"],numbers:["fromSec","toSec"])
                }
            }
            for line in try rows(item,"danmaku") {
                try checkTypes(line,strings:["text","mode","color"],numbers:["timeSec","timeMs"])
            }
            for key in ["chapters","markers"] {
                for marker in try rows(item,key) {
                    try checkTypes(marker,strings:["label","color"],numbers:["startSec","endSec"])
                }
            }
            if let issue = ExternalMediaTracks(raw:Wire(item)).validationError { throw Failure(issue) }
        }
        static func feed(_ object:Object,_ key:String) throws {
            let items = try rows(object,key)
            guard items.count <= 200 else { throw Failure("单次返回条目不能超过 200 条。") }
            for item in items {
                try title(item)
                let bv = try text(item,"bvid")
                guard bv.isEmpty || bv.range(of:#"^BV[0-9A-Za-z]{10}\z"#,options:.regularExpression) != nil else {
                    throw Failure("媒体源返回了无效的 BV 号。")
                }
                _ = try dictionary(item,"meta")
                try playable(item,required:false)
            }
        }
        static func detail(_ object:Object) throws {
            try title(object)
            try playable(object,required:false)
            try media(object,"backdropUrl")
            let groups = try rows(object,"groups")
            guard groups.count <= 32 else { throw Failure("分季或分组数量不能超过 32。") }
            for group in groups {
                try checkTypes(group,strings:["id","title"])
                let episodes = try rows(group,"episodes")
                guard episodes.count <= 500 else { throw Failure("单组内选集不能超过 500 条。") }
                for episode in episodes {
                    try title(episode)
                    _ = try dictionary(episode,"meta")
                    try playable(episode,required:false)
                }
            }
            try feed(object,"related")
        }
    }
}
