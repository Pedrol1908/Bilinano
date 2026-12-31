// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai 711 BpxOfflineCodec, BpxCompatibility, BpxSettingsPolicy and
// BpxPolicy. The isolated runtime enforces the approved domains per call.
import Foundation
import CryptoKit

struct BpxMediaChannelChanged:LocalizedError {
    var errorDescription:String? { "直播频道列表已经变化，请刷新频道列表后重新选择。" }
}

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
    let declaresUserDomains,usesHTTP,officialIPTV:Bool
    let networkDomains,urlKeys:Set<String>
    private(set) var mounts:[Mount]
    let form:BpxForm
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
    private static func grants(_ raw:Any?,usesHTTP:Bool,officialIPTV:Bool) throws -> (user:Bool,domains:Set<String>) {
        let denied = Failure("媒体源必须申请外部播放，只可声明所需的网络权限。仅内置直播模板可使用本地缓存。")
        guard let values = raw as? [String:Any],flag(values["externalPlayback"]) == true else { throw denied }
        var domains = Set<String>()
        for (key,value) in values {
            switch key {
            case "externalPlayback":break
            case "userDomains":guard flag(value) != nil else { throw denied }
            case "networkDomains":
                guard let list = value as? [String],usesHTTP || list.isEmpty else { throw denied }
                domains = try BpxImagePolicy.domains(list.map(\.trimmed))
                if !domains.isEmpty { _ = try BpxHTTPPolicy.Access(declared:domains,authorized:domains) }
            case "videoContext","events","managedAi":
                guard (value as? [String])?.isEmpty == true else { throw denied }
            case "storage":guard let storage = flag(value),!storage || officialIPTV else { throw denied }
            case "clipboardWrite","openExternalLink","draftRead","playerControl":
                guard flag(value) == false else { throw denied }
            default:throw denied
            }
        }
        let user = flag(values["userDomains"]) == true
        guard !usesHTTP || user || !domains.isEmpty else { throw Failure("联网媒体源需要声明精确的公网域名或启用用户填写的 URL。") }
        return (user,domains)
    }

    private static func mediaForm(_ raw:Any?,userDomains:Bool) throws -> (form:BpxForm,urls:Set<String>) {
        guard let fields = (raw ?? []) as? [[String:Any]] else { throw Failure("媒体源设置格式有误。") }
        var editable = [[String:Any]]()
        var urls = Set<String>()
        for var field in fields {
            if let value = field.removeValue(forKey:"defaultValue"),!(value is NSNull) {
                guard field["default"] == nil || field["default"] is NSNull else { throw Failure("设置项包含重复的默认值。") }
                field["default"] = value
            }
            switch field["type"] as? String {
            case "header","divider":continue
            case "url":
                guard let key = field["key"] as? String,field["default"] == nil || field["default"] is NSNull else {
                    throw Failure("自定义端点不能设置默认值。")
                }
                urls.insert(key)
                field["type"] = "text"
                field["default"] = ""
                field["multiline"] = false
            case "secret":throw Failure("媒体源无法申请密钥。")
            default:break
            }
            editable.append(field)
        }
        guard !userDomains || !urls.isEmpty else { throw Failure("声明 userDomains 的扩展应提供 URL 设置。") }
        return (try BpxForm(editable),urls)
    }

    // Never take authorization from a free-form text field, a hidden setting
    // or an unused URL in a local demo like the external-vod template.
    private func resolvedSettings(_ raw:[String:String]) throws -> (values:[String:String],domains:Set<String>) {
        var values = form.resolved(raw)
        var domains = networkDomains
        if officialIPTV { values["userAgent"] = try IPTVPolicy.agent(values["userAgent"] ?? "") }
        let urls = form.fields.filter { urlKeys.contains($0.key) }
        let shown = Set(urls.filter { usesHTTP && $0.visible(values) }.map(\.key))
        for field in urls {
            let key = field.key
            let text = shown.contains(key) ? (values[key] ?? "").trimmed : ""
            guard !text.isEmpty else { values[key] = "";continue }
            guard let host = IPTVPolicy.subscriptionURL(text)?.host,declaresUserDomains || networkDomains.contains(host)
            else { throw Failure("请填写授权范围内、不含凭据的公网 HTTPS 地址。") }
            let access = try BpxHTTPPolicy.Access(declared:[host],authorized:[host])
            values[key] = try access.target(text).absoluteString
            domains.insert(host)
        }
        // A URL can itself control another field. Re-evaluate after clearing
        // hidden inputs and normalizing addresses before publishing any grant.
        guard urls.allSatisfy({ $0.visible(values) || values[$0.key] == "" }) else {
            throw Failure("设置可见性已改变，请重新确认订阅地址。")
        }
        if let issue = form.issue(values) { throw Failure(issue) }
        if !domains.isEmpty { _ = try BpxHTTPPolicy.Access(declared:domains,authorized:domains) }
        return (values,domains)
    }
    func validatedValues(_ raw:[String:String]) throws -> [String:String] {
        try resolvedSettings(raw).values
    }
    func allowedDomains(_ values:[String:String]) throws -> Set<String> {
        try resolvedSettings(values).domains
    }

    // The literal reader consumes exactly the first manifest. Only the
    // handlers object, the package terminator and comments may follow it.
    // Refuse a second manifest or an executable trailing reassignment.
    private static func finishPackage(_ bytes:ArraySlice<UInt8>,usesHTTP:Bool) throws {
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
                let start = index
                var terminated = false
                while index < bytes.endIndex {
                    let item = bytes[index]
                    index += 1
                    if item == 92 { index += 1;continue }
                    if item == byte { terminated = true;break }
                }
                guard terminated else { throw invalid }
                // Keep just the method key and a marker for literal GET.
                // Strings and comments must not grant a network capability.
                if usesHTTP {
                    let token = String(decoding:bytes[start..<(index-1)],as:UTF8.self)
                    if token == "method" { code.append(contentsOf:" method ".utf8);continue }
                    if token.trimmed.uppercased() == "GET" { code.append(1);continue }
                }
                code.append(32)
                continue
            }
            guard byte != 1 else { throw invalid }
            if byte == 123 { depth += 1 }
            if byte == 125 { depth -= 1 }
            code.append(byte)
            if depth == 0 { code.append(0) }
        }
        guard depth == 0,let split = code.firstIndex(of:0) else { throw invalid }
        let tail = String(decoding:code[(split+1)...],as:UTF8.self).filter { !$0.isWhitespace }
        guard ["}","};",",}",",};"].contains(tail) else { throw invalid }
        let handlers = String(decoding:code[..<split],as:UTF8.self)
        let bridge = #"\bBiliPai\s*\.\s*http\s*\.\s*"#
        let call = bridge + #"(?:get|request)\s*\("#
        guard usesHTTP == (handlers.range(of:call,options:.regularExpression) != nil) else {
            throw Failure("媒体源须在处理函数中直接调用 BiliPai.http.get 或 BiliPai.http.request。")
        }
        // The HTTP host also enforces GET for computed options at runtime.
        if handlers.range(of:bridge + #"request\s*\("#,options:.regularExpression) != nil,
           handlers.range(of:#"\bmethod\s*:(?!\s*\x01)"#,options:.regularExpression) != nil {
            throw Failure("媒体源只支持 GET 请求。")
        }
        let other = handlers.replacingOccurrences(of:call,with:"(",options:.regularExpression)
        let unavailable = #"\b(?:globalThis|BiliPai|localStorage|sessionStorage|indexedDB|XMLHttpRequest|WebSocket|WebTransport|Worker|importScripts|fetch|postMessage|eval)\b|\bimport\s*\("#
        guard other.range(of:unavailable,options:.regularExpression) == nil else {
            throw Failure("媒体源不能访问其他宿主全局对象、存储或网络接口。")
        }
    }

    init(_ source:String) throws {
        guard !source.isEmpty,source.utf8.count <= BpxLocalTrack.maxSource,!source.contains("\0") else {
            throw Failure("媒体扩展必须为 192 KiB 以内的 UTF-8 脚本。")
        }
        // Only the bundled sample may declare constants before the manifest
        // and define helpers afterwards. Never trust its ID or version alone.
        let official = Pai.samples["iptv-live-template.bpx.js"]?.utf8.elementsEqual(source.utf8) == true
        let declaration:String
        if official {
            guard let start = source.range(of:"globalThis.BPX = {") else { throw Failure("直播模板缺少静态清单。") }
            declaration = String(source[start.lowerBound...])
        } else { declaration = source }
        var reader = TrackManifestReader(declaration)
        let manifest = try reader.manifest(allowMediaHTTP:true)
        if !official { try Self.finishPackage(reader.remainingBytes,usesHTTP:reader.usesHTTP) }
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
        let grants = try Self.grants(manifest["permissions"],usesHTTP:reader.usesHTTP,officialIPTV:official)
        let allowed:Set<String> = ["bpxVersion","id","name","version","description","license","licenseNote","author",
                                   "mounts","permissions","settings","rules","skin","composer","minAppVersionCode"]
        guard Set(manifest.keys).isSubset(of:allowed),(manifest["skin"] ?? NSNull()) is NSNull,
              (manifest["composer"] ?? NSNull()) is NSNull,((manifest["rules"] ?? []) as? [Any])?.isEmpty == true else {
            throw Failure("清单包含媒体源不支持的声明。")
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
        let settings = try Self.mediaForm(manifest["settings"],userDomains:grants.user)
        declaresUserDomains = grants.user
        networkDomains = grants.domains
        usesHTTP = reader.usesHTTP
        officialIPTV = official
        form = settings.form
        urlKeys = settings.urls
        // An ID and a version are not publisher authentication. The caller
        // grants each distinct byte sequence its own local namespace.
        provider = "bpx." + SHA256.hash(data:Data(source.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    private func resultObject(_ result:Wire,for mount:Mount) throws -> [String:Any] {
        guard mounts.contains(mount) else { throw Failure("此挂载不属于当前媒体源。") }
        guard let object = result.valueMap,JSONSerialization.isValidJSONObject(object),
              let bytes = try? JSONSerialization.data(withJSONObject:object,options:[.withoutEscapingSlashes]),
              bytes.count <= BpxStoragePolicy.maxResultBytes else { throw Failure("媒体源返回格式错误或内容超过 1 MiB。") }
        return object
    }

    // The cookbook assigns ch_N by insertion order. Keep that number only
    // for the JS invocation. A shelf entry must survive a playlist reorder.
    private struct PlaylistItem {
        let number,group,title:String
        var identity:String { ExternalMediaPolicy.key(group,title) }
        private init(_ number:String?,_ group:String?,_ title:String?) throws {
            guard let number,number.range(of:#"^(?:ch_(?:0|[1-9][0-9]*)|demo_hls_1)\z"#,options:.regularExpression) != nil,
                  let group,!group.trimmed.isEmpty,let title,!title.trimmed.isEmpty else { throw BpxMediaChannelChanged() }
            self.number = number
            self.group = group.trimmed
            self.title = title.trimmed
        }
        init(row:[String:Any]) throws {
            try self.init(row["mediaId"] as? String,row["badge"] as? String,row["title"] as? String)
            guard row["id"] as? String == number,BpxMediaSource.flag(row["isLive"]) == true else {
                throw BpxMediaChannelChanged()
            }
        }
        init(input:[String:Any]) throws {
            let meta = input["meta"] as? [String:String]
            try self.init(meta?["playlistNumber"],meta?["playlistGroup"],input["itemTitle"] as? String)
            guard input["mediaId"] as? String == identity,BpxMediaSource.flag(input["isLive"]) == true else {
                throw BpxMediaChannelChanged()
            }
        }
        func verify(_ object:[String:Any],count:Int) throws {
            // resolveMedia silently falls back to channels[0] on a miss.
            // The group also disambiguates stations sharing the same name.
            let subtitle = group + " · \(count) 条线路"
            guard BpxMediaSource.flag(object["isLive"]) == true,
                  let name = object["title"] as? String,title.utf8.elementsEqual(name.trimmed.utf8),
                  let detail = object["subtitle"] as? String,subtitle.utf8.elementsEqual(detail.utf8)
            else { throw BpxMediaChannelChanged() }
        }
    }

    func handlerInput(_ input:[String:Any],for mount:Mount) throws -> [String:Any] {
        guard mounts.contains(mount) else { throw Failure("此挂载不属于当前媒体源。") }
        guard officialIPTV,mount.slot == "media.resolve" else { return input }
        let item = try PlaylistItem(input:input)
        var fields = input
        fields["mediaId"] = item.number
        fields.removeValue(forKey:"meta")
        return fields
    }

    func output(_ result:Wire,for mount:Mount,input:[String:Any]) throws -> Wire {
        guard officialIPTV else {
            try validate(result,for:mount)
            return result
        }
        // Apply the size and collection bounds before dropping bad URLs,
        // then validate the exact object handed to the channel or player.
        var object = try resultObject(result,for:mount)
        switch mount.slot {
        case "channel.feed","search.source":
            let items = try Output.rows(object,"items")
            guard items.count <= 200 else { throw Failure("单次返回条目不能超过 200 条。") }
            object["items"] = try items.map { raw -> [String:Any] in
                let channel = try PlaylistItem(row:raw)
                var row = try Output.playlist(raw)
                guard row["meta"] == nil else { throw Failure("直播模板返回了未声明的频道属性。") }
                let id = channel.identity
                row["id"] = id
                row["mediaId"] = id
                row["meta"] = ["playlistNumber":channel.number,"playlistGroup":channel.group]
                return row
            }
            if mount.slot == "search.source" {
                // The bundled search ignores page and always slices 0..<50.
                // Keep total for the UI and never ask for the same slice.
                object["hasMore"] = false
            }
        case "media.resolve":
            let channel = try PlaylistItem(input:input)
            let count = try Output.rows(object,"streams").count
            try channel.verify(object,count:count)
            object = try Output.playlist(object)
            let kept = try Output.rows(object,"streams").count
            object["subtitle"] = channel.group + " · \(kept) 条线路"
        default:throw Failure("不支持此直播挂载。")
        }
        let cleaned = Wire(object)
        try validate(cleaned,for:mount)
        return cleaned
    }

    func validate(_ result:Wire,for mount:Mount) throws {
        let object = try resultObject(result,for:mount)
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
        // The upstream playlist accepts a wider URL and container set than
        // this AVPlayer path. Discard only unusable covers and routes. Never
        // relax the remaining fields or reuse an invalid header.
        static func playlist(_ item:Object) throws -> Object {
            var cleaned = item
            if item["coverUrl"] != nil {
                let cover = (item["coverUrl"] as? String) ?? ""
                if IPTVPolicy.media(cover) == nil || (try? media(item,"coverUrl",required:true)) == nil {
                    cleaned.removeValue(forKey:"coverUrl")
                }
            }
            guard item["streams"] != nil else { return cleaned }
            let routes = try rows(item,"streams")
            guard routes.count <= IPTVPolicy.lineLimit else { throw Failure("单个直播频道的线路过多。") }
            var kept = [Object]()
            for route in routes {
                try validateHeaders(route)
                try checkTypes(route,strings:["id","title","mimeType","quality"],flags:["isLive"],numbers:["expiresAtMs"])
                guard BpxMediaSource.flag(route["isLive"]) != false else { throw BpxMediaChannelChanged() }
                guard let address = route["url"] as? String,let url = IPTVPolicy.media(address),
                      (try? media(route,"url",required:true)) != nil else { continue }
                let audio = try text(route,"audioUrl")
                if !audio.isEmpty {
                    guard IPTVPolicy.media(audio) != nil,(try? media(route,"audioUrl")) != nil else { continue }
                }
                let mime = try text(route,"mimeType").components(separatedBy:";")[0].trimmed.lowercased()
                guard !["mpd","flv"].contains(url.pathExtension.lowercased()),
                      !["video/x-flv","video/flv","application/dash+xml"].contains(mime) else { continue }
                kept.append(route)
            }
            cleaned["streams"] = kept
            return cleaned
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
