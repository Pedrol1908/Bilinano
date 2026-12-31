// GPL-3.0 · BpxOfflineCodec, BpxCompatibility, BpxSettingsPolicy and BpxModels
import Foundation
import CryptoKit

// A literal-only reader. Never run a script to read its manifest. Require the
// canonical globalThis.BPX declaration so a comment or string cannot supply it.
struct TrackManifestReader {
    private let bytes:[UInt8]
    private var i = 0
    private(set) var usesHTTP = false
    // After manifest(), the next byte is inside the handlers object.
    var remainingBytes:ArraySlice<UInt8> { bytes[i...] }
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
    mutating func manifest(allowDetailHTTP:Bool = false,allowMediaHTTP:Bool = false) throws -> [String:Any] {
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
        // boundary is the isolated worker, its CSP and the host's per-call
        // authorization. A declaration alone never creates an HTTP bridge.
        let handlers = String(decoding:bytes[i...],as:UTF8.self)
        let blocked = #"\b(eval|XMLHttpRequest|localStorage|sessionStorage|WebSocket|WebTransport|RTCPeerConnection|fetch|importScripts|indexedDB|postMessage|document|window|navigator)\b|\bBiliPai\s*\.\s*ws\b"#
        guard handlers.range(of:blocked,options:.regularExpression) == nil else {
            throw Failure("脚本引用了不允许的全局接口。")
        }
        let http = #"\bBiliPai\s*\.\s*http\b"#
        usesHTTP = handlers.range(of:http,options:.regularExpression) != nil
        if usesHTTP {
            let method = allowMediaHTTP ? "(?:get|request)" : "get"
            guard allowDetailHTTP != allowMediaHTTP,
                  handlers.range(of:http + #"(?!\s*\.\s*"# + method + #"\s*\()"#,options:.regularExpression) == nil else {
                throw Failure("只允许授权后的详情面板或媒体来源发起只读查询。")
            }
        }
        if handlers.range(of:#"\bBiliPai\s*\.\s*storage\b"#,options:.regularExpression) != nil {
            guard let grants = result["permissions"] as? [String:Any],
                  let flag = grants["storage"] as? NSNumber,CFGetTypeID(flag) == CFBooleanGetTypeID(),flag.boolValue
            else { throw Failure("此扩展没有声明本机存储权限。") }
        }
        return result
    }
}

struct BpxLocalTrack:Identifiable,Sendable {
    static let hostBuild = 711
    static let maxSource = 192 * 1024
    let source,id,title,author,version,summary,license:String
    let entry,digest:String
    // An installation can contain several entry points. Callers select
    // the mount explicitly so an event field cannot change the handler.
    enum Mount:String,Sendable {
        case track = "player.track",control = "player.control",detail = "detail.companion",action = "action.menu"
        case composer = "comment.composer",lifecycle
        var timeout:Double {
            switch self {
            case .track:return 12
            case .control,.lifecycle:return 2
            case .detail:return 25
            case .action,.composer:return 10
            }
        }
    }
    let trackEntry:String?
    var controlEntry:String? { subscription != nil ? entry : nil }
    struct Panel:Sendable {
        let name:String
        let entry:String
        let priority:Int
        let subtitles:Bool
    }
    let panel:Panel?
    struct Action:Equatable,Identifiable,Sendable {
        let id:String
        let title:String
        let target:BpxMenuPolicy.Target
        let entry:String
        let priority:Int
    }
    let actions:[Action]
    let composer:BpxComposerPolicy.Spec?
    let draftRead:Bool
    let managedSummary:Bool
    let imageDomains:Set<String>
    // A manifest sets the ceiling. Only the installation record can grant access.
    let httpDomains:Set<String>
    func restoredHTTPDomains(_ saved:[String]?,enabled:Bool,installation:UUID?) -> Set<String> {
        guard enabled,installation != nil,let saved else { return [] }
        return httpDomains.intersection(saved)
    }
    let storage:Bool
    static let supportedEvents:Set<String> = ["installed","updated","enabled","settingsChanged","restored","accountChanged","resumed"]
    let lifecycleEvents:Set<String>
    // iOS installs local files disabled. Keep only the kind of change, never
    // an identity, settings snapshot or event payload from the importing user.
    enum FirstActivation:String,Codable,Sendable { case installed,updated }
    func activationEvents(_ pending:FirstActivation?) -> [String] {
        var events:[String] = []
        if let pending,lifecycleEvents.contains(pending.rawValue) { events.append(pending.rawValue) }
        if lifecycleEvents.contains("enabled") { events.append("enabled") }
        return events
    }
    func event(name:String,sequence:Int) throws -> [String:Any] {
        guard lifecycleEvents.contains(name),sequence > 0 else { throw Failure("扩展未订阅此事件。") }
        return ["type":name,"sequence":sequence,"version":version]
    }
    let clipboardWrite,openExternalLink,comments,playbackPosition:Bool
    func handler(_ mount:Mount,action:Action? = nil,invocation:BpxComposerPolicy.Invocation? = nil) -> String? {
        switch mount {
        case .track:return trackEntry
        case .control:return controlEntry
        case .detail:return panel?.entry
        case .lifecycle:return lifecycleEvents.isEmpty ? nil : "onEvent"
        case .composer:
            guard let invocation else { return nil }
            return composer?.handler(tab:invocation.tab,key:invocation.key)
        case .action:
            guard let action,actions.contains(action) else { return nil }
            return action.entry
        }
    }
    struct Subscription:Sendable {
        let events:Set<BpxControl.Event>
        let position,canControl:Bool
        var lifecycleOnly = false
        func accepts(_ event:BpxControl.Event) -> Bool { !lifecycleOnly && (events.isEmpty || events.contains(event)) }
    }
    let subscription:Subscription?
    var slot:String {
        var names = [Mount.track,.control,.detail].filter { handler($0) != nil }.map(\.rawValue)
        if !actions.isEmpty { names.append(Mount.action.rawValue) }
        if composer != nil { names.append(Mount.composer.rawValue) }
        return names.joined(separator:" + ")
    }
    let metadata:Bool
    let protocolVersion:Int
    let form:BpxForm
    var settings:[String:Any] { form.typed([:]) }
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
        let denied = Failure("轨道只能读取已授权的公开视频元数据和本机存储。")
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
    init(_ source:String) throws {
        guard !source.isEmpty,source.utf8.count <= Self.maxSource else { throw Failure("扩展必须是 192 KB 以内的 UTF-8 文件。") }
        var reader = TrackManifestReader(source)
        let manifest = try reader.manifest(allowDetailHTTP:true)
        guard let level = Self.integer(manifest["bpxVersion"],default:2),(1...2).contains(level),
              let minimum = Self.integer(manifest["minAppVersionCode"],default:1),(1...Self.hostBuild).contains(minimum)
        else { throw Failure("仅支持 BPX 1 和 2，兼容上游构建 \(Self.hostBuild)。") }
        guard let id = manifest["id"] as? String,id.count <= 64,
              id.range(of:#"^[a-z0-9]+(\.[a-z0-9_]+){1,4}\z"#,options:.regularExpression) != nil,
              let title = (manifest["name"] as? String)?.trimmed,!title.isEmpty,
              let author = ((manifest["author"] as? [String:Any])?["name"] as? String)?.trimmed,!author.isEmpty,
              let version = (manifest["version"] ?? "1.0.0") as? String,
              version.range(of:#"^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?\z"#,options:.regularExpression) != nil
        else { throw Failure("扩展标识、名称、作者或版本无效。") }
        let unsupported = Failure("支持播放菜单、播放轨道、详情面板、评论输入和 BPX 2 播放事件。请移除重复或不支持的挂载。")
        guard let mounts = manifest["mounts"] as? [[String:Any]],!mounts.isEmpty else { throw unsupported }
        var track:String?
        var controller:String?
        var companion:(name:String,handler:String,priority:Int)?
        var composerMount:(priority:Int,entry:String?)?
        var entries:[Action] = []
        var menuIDs = Set<String>()
        for mount in mounts {
            guard let key = mount["slot"] as? String,let kind = Mount(rawValue:key) else { throw unsupported }
            switch kind {
            case .lifecycle:
                // Host lifecycle notifications are permission events, never a mount.
                throw unsupported
            case .composer:
                guard let priority = Self.integer(mount["priority"],default:0),Int32(exactly:priority) != nil,
                      mount["entry"] == nil || mount["entry"] is String else { throw unsupported }
                if let first = composerMount {
                    composerMount = (max(priority,first.priority),first.entry)
                } else { composerMount = (priority,mount["entry"] as? String) }
            case .track:
                guard track == nil,let name = (mount["entry"] ?? "loadTracks") as? String,Self.identifier(name)
                else { throw unsupported }
                track = name
            case .control:
                guard level == 2,controller == nil,let name = mount["entry"] as? String,Self.identifier(name)
                else { throw Failure("请在 BPX 2 的 player.control 中明确指定唯一处理函数。") }
                controller = name
            case .detail:
                guard companion == nil,let name = (mount["entry"] ?? "onOpenSheet") as? String,Self.identifier(name),
                      let priority = Self.integer(mount["priority"],default:0),Int32(exactly:priority) != nil,
                      let label = (mount["title"] ?? "") as? String else { throw unsupported }
                companion = (label.trimmed.isEmpty ? title : label.trimmed,name,priority)
            case .action:
                guard let identifier = (mount["id"] ?? "main") as? String,!identifier.trimmed.isEmpty,
                      menuIDs.insert(identifier).inserted,
                      mount["target"] == nil || mount["target"] is String,
                      let target = BpxMenuPolicy.Target.resolve(mount["target"] as? String),
                      let priority = Self.integer(mount["priority"],default:0),Int32(exactly:priority) != nil,
                      let label = (mount["title"] ?? "") as? String,
                      mount["entry"] == nil || mount["entry"] is String else { throw unsupported }
                let handler = BpxMenuPolicy.handler(mount["entry"] as? String)
                guard Self.identifier(handler) else { throw unsupported }
                entries.append(Action(id:identifier,title:label.trimmed.isEmpty ? title : label.trimmed,
                                      target:target,entry:handler,priority:priority))
            }
        }
        trackEntry = track
        actions = entries
        let settingsForm = try BpxForm(manifest["settings"])
        var composerDomains = Set<String>()
        if let composerMount {
            if let grants = manifest["permissions"] as? [String:Any],let raw = grants["networkDomains"] {
                guard let names = raw as? [String] else { throw unsupported }
                composerDomains = try BpxImagePolicy.domains(names)
            }
            composer = try BpxComposerPolicy.Spec(manifest["composer"],priority:composerMount.priority,
                                                 entry:composerMount.entry,version:level,form:settingsForm,
                                                 imageDomains:composerDomains)
        } else {
            guard manifest["composer"] == nil || manifest["composer"] is NSNull else { throw unsupported }
            composer = nil
        }
        let fallback = composerMount == nil ? nil : "onComposerAction"
        guard let entry = controller ?? track ?? companion?.handler ?? entries.first?.entry ?? fallback else { throw unsupported }
        var permissions = manifest["permissions"]
        if var grants = permissions as? [String:Any],let raw = grants.removeValue(forKey:"managedAi") {
            guard let tasks = raw as? [String],tasks.isEmpty ||
                    (level == 2 && companion != nil && tasks == [BpxSummaryWindow.task]) else {
                throw Failure("BPX 2 详情面板只支持经用户确认的字幕区间摘要。")
            }
            managedSummary = !tasks.isEmpty
            permissions = grants
        } else { managedSummary = false }
        if composerMount != nil,var grants = permissions as? [String:Any],let raw = grants.removeValue(forKey:"draftRead") {
            guard let flag = Self.flag(raw) else { throw unsupported }
            draftRead = flag
            permissions = grants
        } else { draftRead = false }
        var lifecycle = Set<String>()
        var onlyLifecycle = false
        if var grants = permissions as? [String:Any],let events = grants["events"] as? [String] {
            lifecycle = Set(events).intersection(Self.supportedEvents)
            guard lifecycle.isEmpty || level == 2 else { throw unsupported }
            let playback = events.filter { !lifecycle.contains($0) }
            onlyLifecycle = !lifecycle.isEmpty && playback.isEmpty
            grants["events"] = playback
            permissions = grants
        }
        lifecycleEvents = lifecycle
        var localStorage = false
        if var values = permissions as? [String:Any],let raw = values.removeValue(forKey:"storage") {
            guard let value = Self.flag(raw) else { throw unsupported }
            localStorage = value
            permissions = values
        }
        if localStorage,composerMount != nil,controller == nil,track == nil,companion == nil,
           entries.isEmpty,lifecycle.isEmpty {
            throw Failure("评论输入脚本不支持读写本机存储。")
        }
        storage = localStorage
        var domains = Set<String>()
        if composer?.canOfferImages == true,var grants = permissions as? [String:Any] {
            // These names are only a ceiling for explicit host image loads.
            // The comment script still has no HTTP or storage API.
            grants.removeValue(forKey:"networkDomains")
            domains = composerDomains
            permissions = grants
        }
        var copy = false,links = false,canReadComments = false,position = false
        if composerMount != nil,entries.isEmpty,companion == nil,var grants = permissions as? [String:Any],
           let fields = grants["videoContext"] as? [String] {
            canReadComments = fields.contains("comments")
            position = fields.contains("playbackPosition")
            grants["videoContext"] = fields.filter { $0 != "comments" && ($0 != "playbackPosition" || controller != nil) }
            permissions = grants
        }
        if !entries.isEmpty || companion != nil,var grants = permissions as? [String:Any] {
            if let raw = grants.removeValue(forKey:"networkDomains") {
                guard let names = raw as? [String] else { throw unsupported }
                domains = try BpxImagePolicy.domains(names)
            }
            if let raw = grants.removeValue(forKey:"clipboardWrite") {
                guard let flag = Self.flag(raw) else { throw unsupported }
                copy = flag
            }
            if let raw = grants.removeValue(forKey:"openExternalLink") {
                guard let flag = Self.flag(raw) else { throw unsupported }
                links = flag
            }
            if let fields = grants["videoContext"] as? [String] {
                canReadComments = fields.contains("comments") && (composerMount != nil || entries.contains { $0.target == .comment })
                position = fields.contains("playbackPosition") && (composerMount != nil || entries.contains { $0.target == .player })
                grants["videoContext"] = fields.filter {
                    if $0 == "comments" && canReadComments { return false }
                    if $0 == "playbackPosition" && position && controller == nil { return false }
                    return true
                }
            }
            permissions = grants
        }
        imageDomains = domains
        if reader.usesHTTP {
            guard level == 2,mounts.count == 1,companion != nil,!domains.isEmpty,
                  lifecycle.isEmpty,!localStorage,!managedSummary,
                  let grants = permissions as? [String:Any],
                  let fields = (grants["videoContext"] ?? [String]()) as? [String],
                  fields.isEmpty || fields == ["metadata"],
                  domains.allSatisfy({ BpxMenuPolicy.externalURL("https://" + $0) != nil }) else {
                throw Failure("HTTPS 查询只支持单独的 BPX 2 详情面板。请声明公开域名，仅申请视频元数据，不可订阅事件、读字幕或使用存储。")
            }
            httpDomains = domains
        } else { httpDomains = [] }
        clipboardWrite = copy
        openExternalLink = links
        comments = canReadComments
        playbackPosition = position
        if let companion {
            var subtitles = false
            if var values = permissions as? [String:Any],let fields = values["videoContext"] as? [String] {
                subtitles = fields.contains("subtitles")
                values["videoContext"] = fields.filter { $0 != "subtitles" }
                permissions = values
            }
            panel = Panel(name:companion.name,entry:companion.handler,priority:companion.priority,subtitles:subtitles)
        } else { panel = nil }
        if controller != nil {
            let grants = try Self.playerPermissions(permissions)
            metadata = grants.0
            var events = grants.1
            events.lifecycleOnly = onlyLifecycle
            subscription = events
        } else {
            metadata = try Self.permissions(permissions)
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
        form = settingsForm
        digest = SHA256.hash(data:Data(source.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    func context(_ input:[String:Any]) throws -> [String:Any] {
        // Legacy single-mount previews have no ambiguity. A dual-mount caller
        // must select an endpoint explicitly.
        guard actions.isEmpty,panel == nil,composer == nil,trackEntry == nil || subscription == nil else { throw Failure("请选择扩展挂载点。") }
        return try context(input,for:trackEntry != nil ? .track : .control)
    }
    func context(_ input:[String:Any],for mount:Mount) throws -> [String:Any] {
        guard mount != .lifecycle,handler(mount) != nil else { throw Failure("此扩展没有订阅该挂载点。") }
        if mount == .control {
            guard let subscription else { throw Failure("未声明播放事件。") }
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
        var output:[String:Any] = [:]
        if mount == .detail,panel?.subtitles == true {
            let rows = input["subtitles"] as? [Subtitle] ?? []
            output["subtitles"] = rows.prefix(320).compactMap { line -> [String:Any]? in
                guard line.start.isFinite,line.end.isFinite,line.start >= 0,line.end > line.start else { return nil }
                return ["fromSec":line.start,"toSec":line.end,"content":line.text]
            }
        }
        guard metadata else { return output }
        guard let bv = input["bvid"] as? String,bv.range(of:#"^BV[A-Za-z0-9]{10}\z"#,options:.regularExpression) != nil,
              let cid = Self.integer(input["cid"],default:0),cid > 0 else { throw Failure("当前视频信息不完整。") }
        output["bvid"] = bv
        output["aid"] = max(0,Self.integer(input["aid"],default:0) ?? 0)
        output["cid"] = cid
        output["title"] = input["title"] as? String ?? ""
        output["desc"] = input["desc"] as? String ?? ""
        output["durationSec"] = max(0,Self.integer(input["durationSec"],default:0) ?? 0)
        var url = "https://www.bilibili.com/video/" + bv
        if mount == .detail {
            let page = Self.integer(input["page"],default:1) ?? 1
            if page > 1 { url += "?p=\(page)" }
            output["ownerName"] = input["ownerName"] as? String ?? ""
            output["ownerMid"] = max(0,Self.integer(input["ownerMid"],default:0) ?? 0)
        }
        output["url"] = url
        return output
    }
}
