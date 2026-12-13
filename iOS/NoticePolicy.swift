// GPL-3.0 · MessageRepository, MessageManagementRepository, SystemNoticeContentPolicy
import Foundation

extension Mailbox {
    var feedType:Int? {
        switch self {
        case .like: return 0
        case .reply: return 1
        case .at: return 2
        case .system: return nil
        }
    }
    func parse(_ data:Wire) -> Batch<Notice> {
        if self == .system {
            let end = data.list.last?["cursor"].int ?? 0
            return Batch(items:data.list.compactMap { Notice($0,box:self) },
                         next:end > 0 ? ["cursor":String(end)] : nil)
        }
        let bucket = self == .like ? data["total"] : data
        let cursor = bucket["cursor"]
        let latest = self == .like ? data["latest"]["items"].list : []
        let rows = bucket["items"].list
        let items = latest.compactMap { Notice($0,box:self,latest:true) } + rows.compactMap { Notice($0,box:self) }
        let more = cursor["id"].int > 0 && !cursor["is_end"].yes && !rows.isEmpty
        return Batch(items:items,next:more ? ["id":cursor["id"].text,key+"_time":String(cursor["time"].int)] : nil)
    }
}

struct Notice:Identifiable,Hashable {
    let box:Mailbox
    let latest:Bool
    let serverID,cursor:Int
    let author,title,content,face,time:String
    let destination:NoticeDestination
    let quote:String
    var url:URL? { destination.url }
    let profile:Media?
    var muted:Bool
    var id:String {
        let key = serverID > 0 ? String(serverID) : "cursor-\(cursor)"
        return latest ? "latest-\(key)" : key
    }
    init?(_ row:Wire,box:Mailbox,latest:Bool = false) {
        self.box = box
        self.latest = latest
        serverID = Int(row["id"].text) ?? 0
        cursor = Int(row["cursor"].text) ?? 0
        guard serverID > 0 || (box == .system && cursor > 0) else { return nil }
        let person = row["users"].list.first ?? row["user"]
        let item = row["item"]
        let count = row["counts"].int
        let name = person.first("nickname","uname").plain
        author = name + (count > 1 ? " 等 \(count) 人" : "")
        face = person["avatar"].text.trimmed
        profile = Media(Wire(["mid":person["mid"].int,"name":name,"face":face]),kind:.user)
        title = row["title"].text.or(item.first("title","business")).plain
        let body = row["content"]
        if box == .system {
            content = body.decoded["web"].text.or(body.text).plain
        } else {
            content = body.text.or(item.first("source_content","target_reply_content","root_reply_content")).plain
        }
        time = row["time_at"].text.or(Format.age(row[box.key+"_time"].int))
        destination = NoticeDestination(item)
        let reference = item.first("target_reply_content","root_reply_content").plain
        quote = box == .reply && reference != content ? reference : ""
        muted = row["notice_state"].int == 1
    }
    static func readFields(_ cursor:Int,token:String) throws -> [String:String] {
        guard cursor > 0,!token.isEmpty else { throw Failure("没有可标记的通知") }
        return ["cursor":String(cursor),"csrf":token,"has_up":"0","build":"0","mobi_app":"web"]
    }
    func systemDeletion(token:String) throws -> Data {
        guard box == .system,serverID > 0,!token.isEmpty else { throw Failure("通知编号无效") }
        return try JSONSerialization.data(withJSONObject:["csrf":token,"ids":[serverID],
            "station_ids":[Int](),"type":4,"mobi_app":"android"] as [String:Any])
    }
    func deletion() throws -> [String:String] {
        guard let type = box.feedType,serverID > 0 else { throw Failure("通知编号无效") }
        return ["tp":String(type),"id":String(serverID),"build":"0","mobi_app":"web"]
    }
    func preference(mute:Bool) throws -> [String:String] {
        guard box == .like else { throw Failure("仅支持设置点赞提醒") }
        var fields = try deletion()
        fields["platform"] = "web"
        fields["notice_state"] = mute ? "1":"0"
        return fields
    }
}

enum NoticeText {
    // Match BiliPai's labeled links first so a URL in the target is not displayed twice.
    static func parse(_ source:String) -> AttributedString {
        let pattern = #"#\{([^{}]*)\}\{([^{}]*)\}|https?://[^\s]+|www\.[^\s]+|BV[A-Za-z0-9]{10}|av[0-9]+"#
        guard let regex = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive) else { return AttributedString(source) }
        var output = AttributedString()
        var offset = source.startIndex
        for match in regex.matches(in:source,range:NSRange(source.startIndex...,in:source)) {
            guard let whole = Range(match.range,in:source) else { continue }
            output.append(AttributedString(String(source[offset..<whole.lowerBound])))
            let label = Range(match.range(at:1),in:source).map { String(source[$0]).trimmed }
            let target = Range(match.range(at:2),in:source).map { String(source[$0]) } ?? String(source[whole])
            var text = AttributedString(label ?? target)
            if let link = resolve(target) {
                text.link = link
                if label != nil, link.absoluteString.biliLink == nil, let host = link.host {
                    text.append(AttributedString("（\(host)）"))
                }
            }
            output.append(text)
            offset = whole.upperBound
        }
        output.append(AttributedString(String(source[offset...])))
        return output
    }
    static func resolve(_ source:String) -> URL? {
        var raw = source.trimmed.trimmingCharacters(in:CharacterSet(charactersIn:"\""))
            .replacingOccurrences(of:"\\/",with:"/").replacingOccurrences(of:"\\u0026",with:"&")
        if raw.lowercased().hasPrefix("www.") { raw = "https://" + raw }
        if raw.range(of:"^(BV[A-Za-z0-9]{10}|av[0-9]+)$",options:[.regularExpression,.caseInsensitive]) != nil {
            raw = "https://www.bilibili.com/video/" + raw
        }
        guard let url = raw.secureURL,let host = url.host,!host.isEmpty,url.port == nil || url.port == 443 else { return nil }
        return url
    }
}

struct LikeRecord:Identifiable {
    let profile:Media
    let time:String
    var id:Int { profile.mid }
    init?(_ row:Wire) {
        let user = row["user"]
        guard let person = Media(Wire(["mid":user["mid"].int,"name":user["nickname"].text.or("用户"),
                                       "face":user["avatar"].text]),kind:.user) else { return nil }
        profile = person
        time = Format.age(row["like_time"].int)
    }
    static func parse(_ data:Wire,page:Int,last:Int) -> Batch<LikeRecord> {
        let list = data["items"].list.compactMap(LikeRecord.init)
        let end = data["page"]["is_end"]
        guard end.exists,!end.yes,let mid = list.last?.id,mid != last else { return Batch(items:list) }
        return Batch(items:list,next:["pn":String(page+1),"last_mid":String(mid)])
    }
}

extension Service {
    func likes(_ id:Int,cursor:[String:String],user:Int) async throws -> Batch<LikeRecord> {
        guard id > 0 else { throw Failure("点赞编号无效") }
        let page = Int(cursor["pn"] ?? "") ?? 1
        let last = Int(cursor["last_mid"] ?? "") ?? 0
        let data = try await owned(.getLikeDetail,["card_id":String(id),"pn":String(page),"last_mid":String(last),
                                                 "platform":"web","mobi_app":"web","build":"0"],user:user)
        return LikeRecord.parse(data,page:page,last:last)
    }
    func contacts(_ type:PeopleKind,query:String,cursor:[String:String],user:Int) async throws -> Batch<Media> {
        let page = Int(cursor["pn"] ?? "") ?? 1
        let endpoint:Endpoint
        var fields = ["vmid":String(user),"ps":"50","pn":String(page)]
        if type == .blocked { endpoint = .getRelationBlacks; fields["vmid"] = nil }
        else if !query.trimmed.isEmpty { endpoint = .searchMessageContacts; fields["name"] = query.trimmed }
        else if type == .fans { endpoint = .getFollowers; fields["order_type"] = "attention"; fields["order"] = "desc" }
        else { endpoint = .getFollowings; fields["order_type"] = "" }
        let data = try await owned(endpoint,fields,user:user)
        let rows = data["list"].list
        return Batch(items:rows.compactMap { Media($0,kind:.user) }.filter { $0.mid != user },
                     next:rows.count >= 50 ? ["pn":String(page+1)] : nil)
    }
}
extension Conversation {
    init?(contact:Media) {
        guard contact.kind == .user else { return nil }
        self.init(Wire(["talker_id":contact.mid,"session_type":1,
                        "account_info":["name":contact.name,"face":contact.avatar]]))
    }
    var sessionFields:[String:String] { ["talker_id":String(peer),"session_type":String(type)] }
}
