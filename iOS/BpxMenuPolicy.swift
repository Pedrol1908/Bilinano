// GPL-3.0 · BiliPai action.menu. Data only, no pasteboard, URL opening or network access.
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum BpxMenuPolicy {
    enum Target:String,CaseIterable,Sendable {
        case detail = "video_detail"
        case card = "video_card"
        case related = "related_video"
        case comment = "comment"
        case player = "player_more"

        static func resolve(_ value:String?) -> Self? {
            guard let value,!value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return .detail }
            return Self(rawValue:value)
        }
        var title:String {
            switch self {
            case .detail:return "视频详情"
            case .card:return "视频卡片"
            case .related:return "相关推荐"
            case .comment:return "评论菜单"
            case .player:return "播放器更多"
            }
        }
    }
    static let defaultEntry = "onAction"
    // BpxActions.resolveBpxActions considers only active records and the
    // selected mount. An update, even to the same version, expires the UI.
    static func authorizes(_ script:BpxLocalTrack,menu:BpxMenuInvocation?,revision:String,
                           liveRevision:String,enabled:[BpxLocalTrack]) -> Bool {
        guard revision == liveRevision,
              let installed = enabled.first(where:{ $0.id == script.id }),
              installed.digest == script.digest else { return false }
        guard let menu else { return installed.panel != nil }
        return menu.input.target == menu.action.target && installed.actions.contains(menu.action)
    }
    static func handler(_ entry:String?) -> String {
        let name = entry?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        return name.isEmpty ? defaultEntry : name
    }

    // Build the allow-listed fields directly. Media also carries history,
    // avatar URLs, plugin data and local progress that must never leak here.
    static func context(_ media:Media,target:Target,metadata:Bool,playbackPosition:Bool,
                        positionMS:Int? = nil,page:Int = 1,durationSec:Int? = nil) -> [String:Any] {
        var fields:[String:Any] = ["target":target.rawValue]
        guard target != .comment,media.kind == .video,media.episode == 0,
              media.bv.range(of:#"^BV[0-9A-Za-z]{10}\z"#,options:.regularExpression) != nil else { return fields }
        if metadata {
            fields["bvid"] = media.bv
            fields["aid"] = media.aid
            fields["cid"] = media.cid
            fields["title"] = media.title
            fields["ownerName"] = media.name
            fields["ownerMid"] = media.mid
            let multipart = (target == .detail || target == .player) && page > 1
            fields["url"] = "https://www.bilibili.com/video/" + media.bv + (multipart ? "?p=\(page)" : "")
            switch target {
            case .detail:fields["desc"] = media.details
            case .player,.card,.related:
                let seconds = target == .player ? (durationSec ?? media.duration) : media.duration
                if seconds > 0 { fields["durationSec"] = seconds }
            case .comment:break
            }
        }
        if target == .player,playbackPosition,let positionMS {
            fields["positionMs"] = max(0,positionMS)
        }
        return fields
    }

    static func comment(id:String,author:String,content:String,allowed:Bool) -> [String:Any] {
        var fields:[String:Any] = ["target":Target.comment.rawValue]
        // Avoid routing Int64 reply identifiers through JavaScript Number.
        guard allowed,let number = Int64(id),number > 0,String(number) == id else { return fields }
        fields["comment"] = ["rpid":id,"memberName":author,"content":content]
        return fields
    }

    struct Output:Equatable,Sendable {
        let message:String?
        let sheet:BpxDocumentPolicy.Document?
        // The host must ask before applying either of these proposals.
        let copyText:String?
        let openUri:URL?
    }

    private static func publicIPv4(_ bytes:[UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        let a = bytes[0],b = bytes[1]
        return a != 0 && a != 10 && a != 127 && a < 224 &&
            !(a == 100 && (64...127).contains(b)) &&
            !(a == 169 && b == 254) && !(a == 172 && (16...31).contains(b)) &&
            !(a == 192 && b == 168)
    }
    private static func publicIPv6(_ host:String) -> Bool {
        #if canImport(Darwin) || canImport(Glibc)
        // Numeric parsing only. No DNS lookup or request is made here.
        var address = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6,$0,&address) }) == 1 else { return false }
        let bytes = withUnsafeBytes(of:&address) { Array($0) }
        if bytes.prefix(10).allSatisfy({ $0 == 0 }),bytes[10] == 255,bytes[11] == 255 {
            return publicIPv4(Array(bytes.suffix(4)))
        }
        guard !bytes.prefix(12).allSatisfy({ $0 == 0 }),bytes[0] != 255,
              bytes[0] & 0xfe != 0xfc,!(bytes[0] == 0xfe && bytes[1] >= 0x80) else { return false }
        return true
        #else
        return false
        #endif
    }
    private static func allowedHost(_ raw:String) -> Bool {
        var host = raw.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty,!host.contains("%") else { return false }
        if host.contains(":") {
            if host.hasPrefix("["),host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            return publicIPv6(host)
        }
        for suffix in ["localhost","local","internal","home.arpa","lan"] {
            if host == suffix || host.hasSuffix("." + suffix) { return false }
        }
        let labels = host.split(separator:".",omittingEmptySubsequences:false)
        guard labels.count >= 2,host.utf8.count <= 253,
              labels.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                  label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }) else { return false }
        // Reject alternate numeric host spellings that browsers may interpret
        // as an IP (short or packed forms, octal and hexadecimal).
        guard let last = labels.last else { return false }
        if last.hasPrefix("0x"),last.dropFirst(2).allSatisfy({ $0.isHexDigit }) { return false }
        if last.allSatisfy({ $0.isNumber }) {
            let bytes = labels.compactMap { UInt8($0) }
            guard labels.count == 4,bytes.map({ String($0) }).joined(separator:".") == host else { return false }
            return publicIPv4(bytes)
        }
        return true
    }
    static func mediaURL(_ raw:String) -> URL? {
        guard let url = PlaybackSourceEdit.media(raw),let host = url.host,allowedHost(host) else { return nil }
        return url
    }
    static func externalURL(_ raw:String) -> URL? {
        guard raw.rangeOfCharacter(from:.controlCharacters) == nil,!raw.contains("\\"),
              let url = URL(string:raw),url.scheme?.lowercased() == "https",
              url.user == nil,url.password == nil,let host = url.host,allowedHost(host),
              url.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return url
    }

    static func decode(_ raw:[String:Any],clipboardWrite:Bool,openExternalLink:Bool,
                       decodeSheet:([String:Any]) throws -> BpxDocumentPolicy.Document = {
                           try BpxDocumentPolicy.decode($0)
                       }) throws -> Output {
        let invalid = Failure("扩展菜单返回的内容格式不正确。")
        guard JSONSerialization.isValidJSONObject(raw) else { throw invalid }
        let bytes = try JSONSerialization.data(withJSONObject:raw,options:[.withoutEscapingSlashes])
        guard bytes.count <= 1_048_576 else { throw Failure("扩展菜单返回的内容超过 1 MiB。") }
        func string(_ key:String) throws -> String? {
            guard let value = raw[key],!(value is NSNull) else { return nil }
            guard let text = value as? String else { throw invalid }
            return text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? nil : text
        }
        let toast = try string("toast"),message = try string("message")
        let copy = try string("copyText")
        guard copy == nil || clipboardWrite else { throw Failure("扩展未获准写入剪贴板。") }
        var link:URL?
        if let address = try string("openUri") {
            guard openExternalLink,let url = externalURL(address) else {
                throw Failure("仅允许已授权的外部 HTTPS 链接。")
            }
            link = url
        }
        var document:BpxDocumentPolicy.Document?
        if let sheet = raw["sheet"],!(sheet is NSNull) {
            guard let object = sheet as? [String:Any] else { throw invalid }
            document = try decodeSheet(object)
        }
        return .init(message:toast ?? message,sheet:document,copyText:copy,openUri:link)
    }
}

// The host captures a value at the time of the tap. A later callback cannot
// silently pick a different comment, quality, playback position or video.
// VideoPlayerOverlay.bpxVideoAction reads the position at selection time.
// Keep milliseconds for the BPX handler. The bookmark cookbook floors to seconds.
struct BpxPlaybackPoint:Equatable,Sendable {
    let milliseconds:Int
    let page:Int
    let durationSec:Int?
    var seconds:Int { milliseconds / 1_000 }

    init?(cid:Int,parts:[Int],clock:Double,duration:Double) {
        guard cid > 0,clock.isFinite,
              let ms = Int(exactly:(max(0,clock) * 1_000).rounded(.down)),ms <= 9_007_199_254_740_991 else { return nil }
        if parts.isEmpty { page = 1 }
        else {
            guard let index = parts.firstIndex(of:cid),parts.lastIndex(of:cid) == index else { return nil }
            page = index + 1
        }
        milliseconds = ms
        durationSec = duration.isFinite && duration > 0 ? Int(exactly:duration.rounded(.down)) : nil
    }
}

struct BpxMenuInvocation:Sendable {
    typealias Target = BpxMenuPolicy.Target
    enum Input:Equatable,Sendable {
        case video(Media,target:Target)
        case comment(id:String,author:String,content:String)
        var target:Target {
            switch self {
            case .video(_,let target):return target
            case .comment:return .comment
            }
        }
    }
    let action:BpxLocalTrack.Action
    let input:Input
    var positionMS:Int?
    var page = 1
    var durationSec:Int?
    func context(_ script:BpxLocalTrack) throws -> [String:Any] {
        guard script.actions.contains(action),action.target == input.target else { throw Failure("菜单来源已变化") }
        switch input {
        case .video(let item,let target):
            guard target != .comment else { throw Failure("请选择一条评论") }
            return BpxMenuPolicy.context(item,target:target,metadata:script.metadata,
                playbackPosition:script.playbackPosition,positionMS:positionMS,page:page,durationSec:durationSec)
        case .comment(let id,let name,let text):
            return BpxMenuPolicy.comment(id:id,author:name,content:text,allowed:script.comments)
        }
    }
}

extension BpxMenuInvocation.Input {
    var belongsToRow:Bool {
        switch self {
        case .comment(let id,_,_):
            guard let number = Int64(id) else { return false }
            return number > 0 && String(number) == id
        case .video(let item,let target):
            return (target == .related || target == .card) && item.kind == .video && item.episode == 0 && !item.bv.isEmpty
        }
    }
    func matches(_ current:Self) -> Bool {
        guard belongsToRow,current.belongsToRow,target == current.target else { return false }
        switch (self,current) {
        case let (.video(a,_),.video(b,_)):
            return a.bv == b.bv && a.aid == b.aid && a.cid == b.cid && a.mid == b.mid &&
                   a.title == b.title && a.name == b.name
        case (.comment,.comment):return self == current
        default:return false
        }
    }
}

// plugins/bpx-cookbook/menu-notes.bpx.js, BpxActions and BpxActionMenus.
// Only the exact bundled script gets the dedicated preview. Loading a
// different local script with the same declared id grants no special UI.
enum BpxMenuNotes {
    static let id = "demo.bilipai.menu_notes"
    static let filename = "menu-notes.bpx.js"
    static let bundled:BpxLocalTrack? = {
        guard let text = Pai.samples[filename],let script = try? BpxLocalTrack(text),script.id == id else { return nil }
        return script
    }()
    enum Edition:Equatable {
        case bundled
        case available(String)
        case local
    }
    static func edition(_ installed:BpxLocalTrack) -> Edition? {
        guard installed.id == id,let bundled else { return nil }
        if installed.digest == bundled.digest { return .bundled }
        if BpxUpdatePolicy.isNewer(bundled.version,than:installed.version) { return .available(bundled.version) }
        return .local
    }
    enum Preview:Equatable {
        case card,related,quote
        case time(seconds:Int,page:Int)
    }
    // Require the fields the selected cookbook handler actually consumes.
    // Never send undefined metadata or a nonfinite position to the script.
    static func preview(_ call:BpxMenuInvocation,script:BpxLocalTrack) throws -> Preview? {
        guard edition(script) == .bundled else { return nil }
        let input = try call.context(script)
        if call.action.target == .comment {
            guard input["comment"] is [String:String] else { throw Failure("无法读取所选评论，请重新打开。") }
            return .quote
        }
        guard let title = input["title"] as? String,!title.trimmed.isEmpty,input["url"] is String else {
            throw Failure("视频标题或链接暂不可用，请重新打开视频后再摘录。")
        }
        switch call.action.target {
        case .card:return .card
        case .related:return .related
        case .player:
            guard let ms = input["positionMs"] as? Int,(0...9_007_199_254_740_991).contains(ms),call.page > 0 else {
                throw Failure("当前播放进度暂不可用，请重新读取时间点。")
            }
            return .time(seconds:ms / 1000,page:call.page)
        default:throw Failure("请选择视频、评论或播放时间点。")
        }
    }
    // An explicit tap may create a new immutable invocation. A callback
    // or a later render always receives the previous frozen invocation.
    static func recapture(_ previous:BpxMenuInvocation,script:BpxLocalTrack,current:Media,
                          clock:Double,parts:[Int],duration:Double) -> BpxMenuInvocation? {
        guard edition(script) == .bundled,script.actions.contains(previous.action),previous.action.target == .player,
              case .video(let selected,.player) = previous.input,current.kind == .video,current.episode == 0,
              selected.bv == current.bv,selected.aid == current.aid,current.cid > 0,selected.cid == current.cid,
              clock.isFinite,let ms = Int(exactly:(max(0,clock) * 1000).rounded(.down)),
              ms <= 9_007_199_254_740_991 else { return nil }
        let page = parts.firstIndex(of:current.cid).map { $0 + 1 } ?? previous.page
        return BpxMenuInvocation(action:previous.action,input:.video(current,target:.player),
            positionMS:ms,page:page,durationSec:Int(exactly:duration.rounded(.up)) ?? previous.durationSec)
    }
}
