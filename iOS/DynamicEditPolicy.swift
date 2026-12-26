// GPL-3.0 · DynamicCreateRepository (edit path), DynamicCreateModels
import Foundation

// DynamicCreatePic: the edit path must carry the existing pictures or they are lost.
struct DynamicPicture: Equatable, Sendable {
    let url: String
    let width: Int
    let height: Int
    let size: Double
    var fields: [String: Any] {
        ["img_src": url, "img_width": width, "img_height": height, "img_size": size]
    }
}

struct DynamicEditTopic: Equatable, Sendable {
    let id: Int
    let name: String
    var fields: [String: Any] {
        ["id": id, "name": name, "from_source": "dyn.web.list", "from_topic_id": 0]
    }
}

struct DynamicEditOption: Equatable, Sendable {
    var privatePub: Int?
    var timerPubTime: Int?
    var closeComment: Int?
    var upChooseComment: Int?
    var fields: [String: Any] {
        var out: [String: Any] = [:]
        if let value = privatePub { out["private_pub"] = value }
        if let value = timerPubTime { out["timer_pub_time"] = value }
        if let value = closeComment { out["close_comment"] = value }
        if let value = upChooseComment { out["up_choose_comment"] = value }
        return out
    }
}

// VideoShareToDynamicDialog -> ContentDynamicShareSheet ->
// VideoDynamicShareRepository.shareResource. Scene 5 takes the archive aid;
// neither a dynamic ID (scene 4) nor a video URL is a substitute.
struct VideoDynamicShare:Equatable,Sendable {
    static let limit = 2000
    static let query = ["platform":"web",
                        "x-bili-device-req-json":#"{"platform":"web","device":"pc"}"#,
                        "x-bili-web-req-json":#"{"spm_id":"333.999"}"#]
    struct Target:Hashable,Sendable {
        let scope:HistoryScope
        let aid:Int
        let bv,key:String
        let url:URL
        init?(draft:VideoShareDraft,aid:Int,scope:HistoryScope,precise:Bool = false) {
            let prefix = draft.bv + "#"
            guard scope.primary > 0,aid > 0,CacheJob.validBV(draft.bv),draft.page > 0,
                  draft.key.hasPrefix(prefix),let cid = Int(draft.key.dropFirst(prefix.count)),
                  cid > 0,draft.key == prefix + String(cid) else { return nil }
            let address = draft.url(precise:precise)
            guard let parts = URLComponents(url:address,resolvingAgainstBaseURL:false),
                  parts.scheme == "https",parts.host == "www.bilibili.com",parts.port == nil,
                  parts.user == nil,parts.password == nil,parts.fragment == nil,
                  parts.path == "/video/" + draft.bv else { return nil }
            let items = parts.queryItems ?? []
            var expected:[URLQueryItem] = []
            if draft.page > 1 { expected.append(URLQueryItem(name:"p",value:String(draft.page))) }
            if precise && draft.canTime {
                guard let item = items.last,item.name == "t",let value = item.value,
                      let seconds = Double(value),seconds > 0,seconds <= 31_536_000,
                      PlayerClipRange.milliseconds(seconds) == draft.milliseconds else { return nil }
                expected.append(item)
            }
            guard items == expected else { return nil }
            self.scope = scope
            self.aid = aid
            bv = draft.bv
            key = draft.key
            url = address
        }
    }
    struct Token:Equatable,Sendable {
        let id,attempt:UUID
        let target:Target
        let commentOnly:Bool
        let dynamic:Data
        let comment:[String:String]?
        fileprivate init(id:UUID,target:Target,commentOnly:Bool,dynamic:Data,comment:[String:String]?) {
            self.id = id
            attempt = UUID()
            self.target = target
            self.commentOnly = commentOnly
            self.dynamic = dynamic
            self.comment = comment
        }
    }
    enum Result:Equatable,Sendable { case done,retryComment,failed,uncertain,commentUncertain,stale }
    private var pending:Token?
    private var bound:Target?
    private(set) var busy = false
    private(set) var published = false
    private(set) var result:Result?
    var canRetryComment:Bool { !busy && result == .retryComment && pending?.comment != nil }
    var locked:Bool { busy || published || result == .uncertain || result == .stale }
    var done:Bool { result == .done }
    init() {}

    // Kotlin String.length is in UTF-16 units. Keep extended graphemes intact.
    static func fit(_ text:String) -> String {
        var remaining = limit
        var end = text.startIndex
        while end < text.endIndex {
            let count = text[end].utf16.count
            guard count <= remaining else { break }
            remaining -= count
            end = text.index(after:end)
        }
        return String(text[..<end])
    }
    // Match only identities selected by the editor. Longer names win, and
    // editing @小明 into @小明同学 must not keep the original mention.
    private static func rich(_ text:String,_ mentions:[String:Int]) -> [[String:Any]] {
        if text.trimmed.isEmpty { return [["raw_text":"分享内容","type":1,"biz_id":""]] }
        let users = mentions.filter { key,mid in
            mid > 0 && !key.trimmed.isEmpty && key.utf16.count < limit
        }.sorted { $0.key.utf16.count > $1.key.utf16.count }
        var fields:[[String:Any]] = []
        var cursor = text.startIndex
        var plain = cursor
        while !users.isEmpty,let at = text[cursor...].firstIndex(of:"@") {
            let start = text.index(after:at)
            cursor = start
            for (name,mid) in users where text[start...].hasPrefix(name) {
                guard let end = text.index(start,offsetBy:name.count,limitedBy:text.endIndex),
                      end == text.endIndex || text[end].isWhitespace else { continue }
                if at > plain { fields.append(["raw_text":String(text[plain..<at]),"type":1,"biz_id":""]) }
                fields.append(["raw_text":String(text[at..<end]),"type":2,"biz_id":String(mid)])
                plain = end
                cursor = end
                break
            }
        }
        if plain < text.endIndex { fields.append(["raw_text":String(text[plain...]),"type":1,"biz_id":""]) }
        return fields
    }
    private static func body(_ target:Target,text:String,mentions:[String:Int],topic:DynamicEditTopic?) -> Data? {
        guard text.utf16.count <= limit,!text.utf8.contains(0) else { return nil }
        let upload = DynamicEdit.uploadID(mid:0,seconds:Int(Date.now.timeIntervalSince1970),random:Int.random(in:1000...9999))
        let content = ["contents":rich(text,mentions)]
        let metadata = ["app_meta":["from":"create.dynamic.web","mobi_app":"web"]]
        var request:[String:Any] = ["content":content,"scene":5,"upload_id":upload,"meta":metadata]
        if let topic,topic.id > 0,!topic.name.trimmed.isEmpty,text.contains("#" + topic.name + "#") {
            request["topic"] = topic.fields
        }
        let source = ["revs_id":["rid":target.aid,"dyn_type":8]]
        let body:[String:Any] = ["dyn_req":request,"web_repost_src":source]
        return try? JSONSerialization.data(withJSONObject:body)
    }

    mutating func begin(target:Target,text:String,alsoComment:Bool,mentions:[String:Int] = [:],
                        topic:DynamicEditTopic? = nil) -> Token? {
        guard !busy,bound == nil || bound == target else { return nil }
        let token:Token
        if canRetryComment,let old = pending,let comment = old.comment {
            token = Token(id:old.id,target:target,commentOnly:true,dynamic:old.dynamic,comment:comment)
        } else {
            guard !locked,let data = Self.body(target,text:text,mentions:mentions,topic:topic) else { return nil }
            let comment = alsoComment && !text.trimmed.isEmpty
                ? Subject(id:String(target.aid),type:1).post(text,root:nil,parent:nil) : nil
            token = Token(id:UUID(),target:target,commentOnly:false,dynamic:data,comment:comment)
        }
        pending = token
        bound = target
        busy = true
        result = nil
        return token
    }
    @discardableResult mutating func finish(_ token:Token,_ response:Result) -> Bool {
        guard busy,pending == token else { return false }
        var outcome = response
        if token.commentOnly {
            // Even an imprecise failure response cannot re-enable publication.
            if response == .failed { outcome = .retryComment }
            if response == .uncertain { outcome = .commentUncertain }
        }
        if outcome == .retryComment,token.comment == nil { outcome = .commentUncertain }
        if outcome == .done || outcome == .retryComment || outcome == .commentUncertain { published = true }
        if outcome != .retryComment { pending = nil }
        result = outcome
        busy = false
        return true
    }
}

enum DynamicEdit {
    // upload_id is "{mid}_{epochSeconds}_{1000...9999}".
    static func uploadID(mid: Int, seconds: Int, random: Int) -> String {
        String(mid) + "_" + String(seconds) + "_" + String(min(9999, max(1000, random)))
    }

    // editFeedDynamic signs these five query fields with WBI before the call.
    static func query(csrf: String, uploadID: String) -> [String: String] {
        ["platform": "web", "csrf": csrf,
         "x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\",\"spmid\":\"333.1368\"}",
         "w_dyn_req.upload_id": uploadID,
         "w_dyn_req.meta": "{\"app_meta\":{\"from\":\"create.dynamic.web\",\"mobi_app\":\"web\"}}"]
    }

    // The create path uses scene 1 for text and 2 when pictures are attached.
    static func body(dynamicID: String, text: String, title: String, uploadID: String,
                     pictures: [DynamicPicture] = [], scene: Int? = nil,
                     topic: DynamicEditTopic? = nil, option: DynamicEditOption? = nil,
                     voteID: Int = 0, voteTitle: String = "") throws -> [String: Any] {
        guard !dynamicID.trimmed.isEmpty else { throw Failure("无法识别该动态") }
        let raw = text.trimmed
        guard !raw.isEmpty else { throw Failure("内容不能为空") }
        var items: [[String: Any]] = [["type": 1, "raw_text": raw, "biz_id": ""]]
        if voteID > 0 {
            items.append(["type": 4, "raw_text": voteTitle.trimmed.isEmpty ? "投票" : voteTitle.trimmed,
                          "biz_id": String(voteID)])
            items.append(["type": 1, "raw_text": " ", "biz_id": ""])
        }
        var content: [String: Any] = ["contents": items]
        let name = title.trimmed
        if !name.isEmpty { content["title"] = name }
        var request: [String: Any] = ["content": content, "scene": scene ?? (pictures.isEmpty ? 1 : 2),
                                      "upload_id": uploadID]
        if !pictures.isEmpty { request["pics"] = pictures.map(\.fields) }
        if let topic = topic, topic.id > 0 { request["topic"] = topic.fields }
        if let option = option { request["option"] = option.fields }
        return ["dyn_req": request, "dyn_id_str": dynamicID]
    }
}
