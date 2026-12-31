// GPL-3.0 · CommentBlockRules, ContentFilterRules, CommentMediaPolicy and GoodsReplyFilter
import Foundation

// CommentMediaPolicy.resolveCommentEmoteSegments and rememberReplyEmoteUrls.
// Keep the original string for filters, copying and VoiceOver. Only resolve
// tokens found in the message, with inline metadata ahead of built-ins.
enum CommentEmotePolicy {
    struct Segment:Equatable,Sendable {
        let text:String
        let url:URL?
    }
    private static let fallback = [
        "[doge]":"https://i0.hdslb.com/bfs/emote/6f8743c3c13009f4705307b2750e32f5068225e3.png",
        "[笑哭]":"https://i0.hdslb.com/bfs/emote/500b63b2f293309a909403a746566fdd6104d498.png",
        "[妙啊]":"https://i0.hdslb.com/bfs/emote/03c39c8eb009f63568971032b49c716259c72441.png"
    ]
    private static let token = try! NSRegularExpression(pattern:#"\[(.*?)\]"#)
    static func images(_ text:String,metadata:Wire) -> [String:URL] {
        guard text.contains("[") else { return [:] }
        var output:[String:URL] = [:]
        let head = String(text.prefix(1024))
        for match in token.matches(in:head,range:NSRange(head.startIndex...,in:head)) {
            guard output.count < 24 else { break }
            guard let range = Range(match.range,in:head) else { continue }
            let key = String(head[range])
            guard key.utf8.count <= 192,output[key] == nil else { continue }
            let raw = metadata[key]["url"].text.trimmed.or(fallback[key] ?? "")
            guard let url = CreatorAppearance.image(raw),url.query == nil,url.path.hasPrefix("/bfs/") else { continue }
            output[key] = url
        }
        return output
    }
    static func segments(_ text:String,images:[String:URL]) -> [Segment] {
        guard !text.isEmpty else { return [] }
        guard !images.isEmpty else { return [Segment(text:text,url:nil)] }
        var parts:[Segment] = []
        var start = text.startIndex
        let end = text.prefix(1024).endIndex
        for match in token.matches(in:text,range:NSRange(start..<end,in:text)) {
            guard parts.count < 128 else { break }
            guard let range = Range(match.range,in:text),let url = images[String(text[range])] else { continue }
            if start < range.lowerBound { parts.append(.init(text:String(text[start..<range.lowerBound]),url:nil)) }
            parts.append(.init(text:String(text[range]),url:url))
            start = range.upperBound
        }
        if start < text.endIndex { parts.append(.init(text:String(text[start...]),url:nil)) }
        return parts
    }
}

struct CommentContent: Equatable, Sendable {
    let mid: Int
    let name, body: String
    let hasMedia, goods: Bool
    let emotes: Set<String>
    let emoteImages:[String:URL]
    let replyID, parentID, objectID:String
    private(set) var rootID:String
    let replyType, created, author, level:Int
    let likeCount:Int
    let senior:Bool
    let invisible, verified, vip:Bool
    let signature:String
    let mentioned:[String:Int]

    func enclosing(_ root:String?) -> Self {
        guard rootID.isEmpty,let root,!root.isEmpty,root != replyID else { return self }
        var result = self
        result.rootID = root
        return result
    }
    init(_ row:Wire) {
        let author = row["member"]
        let data = row["content"]
        mid = author["mid"].int > 0 ? author["mid"].int : row["mid"].int
        self.author = row["mid"].int > 0 ? row["mid"].int : mid
        replyID = row.first("rpid_str","rpid").trimmed
        parentID = row.first("parent_str","parent").trimmed
        let root = row.first("root_str","root").trimmed
        rootID = (Int(root) ?? 0) > 0 ? root : ""
        objectID = row.first("oid_str","oid").trimmed
        replyType = row["type"].int
        created = row["ctime"].int
        invisible = row["invisible"].yes
        level = author["level_info"]["current_level"].int
        likeCount = max(0,row["like"].int)
        senior = author["is_senior_member"].int != 0
        let identity = author["official_verify"]["type"]
        verified = Int(identity.text).map { $0 == 0 || $0 == 1 } ?? false
        vip = author["vip"]["vipStatus"].int > 0 || author["vip"]["vip_status"].int > 0
        signature = author["sign"].text
        mentioned = (data["at_name_to_mid"].valueMap ?? [:]).mapValues { Wire($0).int }
        name = author["uname"].text
        body = data["message"].text
        hasMedia = !data["pictures"].list.isEmpty || data["vote"].exists
        emotes = Set((data["emote"].valueMap ?? [:]).keys)
        emoteImages = CommentEmotePolicy.images(body,metadata:data["emote"])
        goods = body.contains("https://gaoneng.bilibili.com/tetris") || (data["urls"].valueMap ?? [:]).values.contains { raw in
            let url = Wire(raw)
            let extra = url["extra"]
            return url["is_goods"].yes || url["isGoods"].yes || extra["goods_cm_control"].text == "1" ||
                extra["goods_item_id"].exists || extra["goods_prefetched_cache"].exists
        }
    }
}

enum CommentMentionMode: Int, Codable, CaseIterable, Sendable {
    case off, pure, multiple, any
    var title:String { ["关闭","仅含 @ 用户","仅含 @ 或提及两人及以上","含任意 @ 用户"][rawValue] }
}

enum CommentMatch: String, Codable, CaseIterable, Sendable {
    case author, nickname, exactNickname, keyword
    var title:String {
        switch self {
        case .author: return "用户 UID"
        case .nickname: return "昵称包含"
        case .exactNickname: return "昵称完全匹配"
        case .keyword: return "正文包含"
        }
    }
    var alternate: Self? {
        switch self {
        case .nickname: return .exactNickname
        case .exactNickname: return .nickname
        default: return nil
        }
    }
    func key(_ text:String) -> String? {
        let value = text.trimmed
        guard !value.isEmpty else { return nil }
        switch self {
        case .author:
            guard let n = Int(value.prefix(while:{ !$0.isWhitespace })),n > 0 else { return nil }
            return String(n)
        case .keyword: return value.lowercased()
        case .nickname,.exactNickname:
            let name = Self.normalized(value)
            guard !name.isEmpty else { return nil }
            if name.first == "@" || name.first == "＠" {
                let stripped = String(name.dropFirst()).trimmed
                if !stripped.isEmpty { return stripped }
            }
            return name
        }
    }
    static func normalized(_ text:String) -> String {
        let ignored: Set<UInt32> = [0x200B,0x200E,0x200F,0x2060,0xFEFF]
        let scalars = text.unicodeScalars.filter { !ignored.contains($0.value) }
        return String(scalars).trimmed.precomposedStringWithCanonicalMapping.lowercased()
    }
}

struct CommentRule: Identifiable, Equatable, Codable, Sendable {
    let id:UUID
    let kind:CommentMatch
    let value:String
    var key:String? { kind.key(value) }
}

struct LocalCommentRules: Equatable, Codable, Sendable {
    static let storage = "localCommentBlockRules"
    struct Edit: Identifiable {
        let added:CommentRule
        let displaced:[CommentRule]
        var id:UUID { added.id }
    }
    var enabled = true
    var mentions = CommentMentionMode.off
    var pureEmotes = false
    var blockGoods = false
    var entries = [CommentRule]()
    // Older data has no projection. Keep all existing local rules on decode.
    private var storedDetection:CommentProjectionPolicy.Options?
    var detection:CommentProjectionPolicy.Options {
        get { storedDetection ?? .init() }
        set { storedDetection = newValue }
    }

    static func read(_ data:Data) -> Self {
        (try? JSONDecoder().decode(Self.self,from:data)) ?? Self()
    }
    mutating func add(_ kind:CommentMatch,_ value:String) -> Edit? {
        guard let key = kind.key(value),
              !entries.contains(where:{ $0.kind == kind && $0.key == key }) else { return nil }
        let displaced = entries.filter { $0.kind == kind.alternate && $0.key == key }
        entries.removeAll { $0.kind == kind.alternate && $0.key == key }
        let row = CommentRule(id:UUID(),kind:kind,value:value.trimmed)
        entries.insert(row,at:0)
        return Edit(added:row,displaced:displaced)
    }
    mutating func undo(_ edit:Edit) -> Bool {
        guard entries.contains(edit.added) else { return false }
        entries.removeAll { $0.id == edit.id }
        entries += edit.displaced
        return true
    }
}

struct LocalCommentFilter {
    private let unified = ContentFilterPolicy.current
    private static let reply = try! NSRegularExpression(pattern:#"^\s*回复\s*[@＠][^@＠:：\r\n]+[:：]"#)
    private static let mention = try! NSRegularExpression(pattern:#"[@＠][^@＠\s\[\],，。．、:：!?！？;；]+"#)
    private static let email = try! NSRegularExpression(pattern:#"@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+"#)
    private static let token = try! NSRegularExpression(pattern:#"\[(.*?)\]"#)
    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"[],，。．、"))
    private static let builtins: Set<String> = ["[doge]","[笑哭]","[妙啊]"]
    let rules:LocalCommentRules
    var projection:CommentProjectionPolicy.Result?
    var pending:CommentProjectionPolicy.Coverage?
    func classified(_ row:CommentContent,under parent:String? = nil) -> Bool {
        pending?.includes(row.enclosing(parent)) ?? true
    }
    private var authors = Set<Int>()
    private var exact = Set<String>()
    private var names = Set<String>()
    private var words = Set<String>()
    init(_ rules:LocalCommentRules) {
        self.rules = rules
        guard rules.enabled else { return }
        for row in rules.entries {
            guard let key = row.key else { continue }
            switch row.kind {
            case .author: if let uid = Int(key) { authors.insert(uid) }
            case .keyword: words.insert(key)
            case .nickname,.exactNickname:
                let name = CommentMatch.normalized(row.value)
                let variants = name == key ? [name] : [name,key,"@"+key,"＠"+key]
                if row.kind == .nickname { names.formUnion(variants) }
                else { exact.formUnion(variants) }
            }
        }
    }
    static func withoutPrefix(_ text:String) -> String {
        guard let match = reply.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
              let range = Range(match.range,in:text) else { return text }
        return String(text[range.upperBound...])
    }
    static func blocksMentions(_ text:String,mode:CommentMentionMode) -> Bool {
        guard mode != .off else { return false }
        var count = 0
        var pure = true
        var cursor = text.startIndex
        for m in mention.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
            guard let r = Range(m.range,in:text) else { continue }
            if r.lowerBound > text.startIndex {
                let prev = text[text.index(before:r.lowerBound)]
                if prev.isLetter || prev.isNumber {
                    let suffix = NSRange(r.lowerBound...,in:text)
                    if email.firstMatch(in:text,options:.anchored,range:suffix) != nil { continue }
                }
            }
            count += 1
            if mode == .any || (mode == .multiple && count >= 2) { return true }
            if !text[cursor..<r.lowerBound].trimmingCharacters(in:separators).isEmpty { pure = false }
            cursor = r.upperBound
        }
        return count > 0 && pure && text[cursor...].trimmingCharacters(in:separators).isEmpty
    }
    static func pureEmotes(_ text:String,keys:Set<String>) -> Bool {
        var cursor = text.startIndex
        for m in token.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
            guard let r = Range(m.range,in:text),
                  text[cursor..<r.lowerBound].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  builtins.contains(String(text[r])) || keys.contains(String(text[r])) else { return false }
            cursor = r.upperBound
        }
        return cursor > text.startIndex && text[cursor...].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    func blocks(_ row:CommentContent,root:Bool = false) -> Bool {
        if rules.blockGoods && !root && row.goods { return true }
        if projection?.decision(row,root:root) == .hidden { return true }
        return blocksLocally(row)
    }
    // ReplyContentFilter records a local rule before a goods or detector hit.
    // Keep one matcher for both the displayed row and the history reason.
    func blocksLocally(_ row:CommentContent) -> Bool {
        if unified.hidesComment(text:row.body,mid:row.mid) { return true }
        guard rules.enabled else { return false }
        if authors.contains(row.mid) { return true }
        if !exact.isEmpty || !names.isEmpty {
            let name = CommentMatch.normalized(row.name)
            if !name.isEmpty && (exact.contains(name) || names.contains(where:{ name.contains($0) })) { return true }
        }
        if !words.isEmpty {
            let text = row.body.lowercased()
            if words.contains(where:{ text.contains($0) }) { return true }
        }
        guard rules.mentions != .off || rules.pureEmotes else { return false }
        let body = Self.withoutPrefix(row.body)
        return Self.blocksMentions(body,mode:rules.mentions) ||
            (rules.pureEmotes && !row.hasMedia && Self.pureEmotes(body,keys:row.emotes))
    }
}

enum ReplyMedia {
    struct Moment {
        let range:Range<String.Index>
        let seconds:Int
    }
    private static let clock = try! NSRegularExpression(pattern:#"(?<!\d)(\d{1,2})\s*[:：]\s*(\d{2})(?:\s*[:：]\s*(\d{2}))?(?!\d)"#)
    private static let protected = try! NSRegularExpression(pattern:#"(?i)\[.*?\]|(?:https?|bilibili|bili|ftp|file)://[^\s]+"#)
    static func moments(_ body:String,limit:Int) -> [Moment] {
        guard limit > 0,body.contains(":") || body.contains("：") else { return [] }
        let full = NSRange(body.startIndex...,in:body)
        let occupied = protected.matches(in:body,range:full).map(\.range)
        var cursor = 0
        var result = [Moment]()
        for match in clock.matches(in:body,range:full) {
            while cursor < occupied.count && NSMaxRange(occupied[cursor]) <= match.range.location { cursor += 1 }
            if cursor < occupied.count && NSIntersectionRange(occupied[cursor],match.range).length > 0 { continue }
            func number(_ group:Int) -> Int? {
                guard let range = Range(match.range(at:group),in:body) else { return nil }
                return Int(body[range])
            }
            guard let first = number(1),let second = number(2),let range = Range(match.range,in:body) else { continue }
            let total = number(3).map { first * 3600 + second * 60 + $0 } ?? (first * 60 + second)
            if total <= limit { result.append(Moment(range:range,seconds:total)) }
        }
        return result
    }
    static func original(_ text:String) -> String? {
        guard let url = text.trimmed.secureURL,let host = url.host?.lowercased() else { return nil }
        let raw = url.absoluteString
        guard url.query == nil,url.fragment == nil,
              ["hdslb.com","biliimg.com"].contains(where:{ host == $0 || host.hasSuffix("."+$0) }),
              let at = raw.lastIndex(of:"@") else { return raw }
        let name = String(raw[..<at])
        let suffix = String(raw[raw.index(after:at)...])
        guard name.range(of:#"(?i)\.(jpg|jpeg|png|webp|gif|bmp|avif|heic|heif)$"#,options:.regularExpression) != nil,
              suffix.range(of:#"(?i)^(?:\d+[a-z]+_)*(?:\d+[a-z]+|![a-z0-9_-]+)(?:\.[a-z0-9]+)?$"#,options:.regularExpression) != nil
        else { return raw }
        return name
    }
    static func aspect(_ picture: Wire) -> Double {
        let w = picture["img_width"].real,h = picture["img_height"].real
        guard w.isFinite,h.isFinite,w > 0,h > 0 else { return 4.0 / 3 }
        return min(2,max(0.5,w/h))
    }
    static func columns(_ count:Int) -> Int { count <= 1 ? 1 : count <= 4 ? 2 : 3 }
}
