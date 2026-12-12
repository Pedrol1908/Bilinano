// GPL-3.0 · MessageRepository, MessageResponse, MessageSendPayloadFactory.
import Foundation

struct Batch<Item> {
    var items: [Item]
    var next: [String:String]? = nil
}
extension Wire {
    var decoded: Wire { (try? Wire(data: Data(text.utf8))) ?? self }
    var dictionary: [String:Wire] { (valueMap ?? [:]).mapValues(Wire.init) }
}
extension String {
    var biliLink: URL? {
        guard let url = secureURL, let host = url.host?.lowercased(),
              host == "bilibili.com" || host.hasSuffix(".bilibili.com") || host == "b23.tv",
              url.port == nil || url.port == 443 else { return nil }
        return url
    }
}
enum Mailbox: String, CaseIterable {
    case reply = "回复我的", at = "@我的", like = "收到的赞", system = "系统通知"
    var icon: String {
        switch self {
        case .reply: return "arrowshape.turn.up.left"
        case .at: return "at"
        case .like: return "hand.thumbsup"
        case .system: return "megaphone"
        }
    }
    var api: Endpoint {
        switch self {
        case .reply: return .getReplyFeed
        case .at: return .getAtFeed
        case .like: return .getLikeFeed
        case .system: return .getSystemNotices
        }
    }
    var key: String {
        switch self {
        case .reply: return "reply"
        case .at: return "at"
        case .like: return "like"
        case .system: return "sys_msg"
        }
    }
    func parse(_ data: Wire) -> Batch<Notice> {
        if self == .system {
            let last = data.list.last?["cursor"].text ?? ""
            return Batch(items: data.list.compactMap { Notice($0, type: self) },
                         next: !last.isEmpty && data.list.count >= 20 ? ["cursor":last] : nil)
        }
        let bucket = self == .like ? data["total"] : data
        let cursor = bucket["cursor"]
        let rows = data["latest"]["items"].list + bucket["items"].list
        let more = cursor["id"].exists && !cursor["is_end"].yes && !rows.isEmpty
        return Batch(items: rows.compactMap { Notice($0, type: self) },
                     next: more ? ["id":cursor["id"].text,key+"_time":cursor["time"].text] : nil)
    }
}
struct Notice: Identifiable {
    let id: String
    let author, title, content, face, time: String
    let url: URL?
    init?(_ row: Wire, type: Mailbox) {
        id = row.first("id","cursor")
        guard !id.isEmpty else { return nil }
        let person = row["users"].list.first ?? row["user"]
        let item = row["item"]
        let count = row["counts"].int
        author = person.first("nickname","uname").plain + (count > 1 ? " 等 \(count) 人" : "")
        face = person["avatar"].text
        title = row["title"].text.or(item.first("title","business")).plain
        content = row["content"].text.or(item.first("source_content","target_reply_content","root_reply_content")).plain
        time = row["time_at"].text.or(Format.age(row[type.key+"_time"].int))
        url = item["uri"].text.biliLink
    }
}
struct Conversation: Identifiable {
    var id: String { "\(type):\(peer)" }
    let peer, type, unread, timestamp, seq: Int
    let name, face, summary: String
    let pinned: Bool
    init?(_ row: Wire) {
        let info = row["account_info"]
        peer = row["talker_id"].int
        type = row["session_type"].int
        guard peer > 0, type == 1 || type == 2 else { return nil }
        pinned = row["top_ts"].int > 0
        unread = row["unread_count"].int
        name = row["group_name"].text.or(info["name"].text).or("UID \(peer)")
        face = row["group_cover"].text.or(info.first("face","pic_url"))
        let message = row["last_msg"]
        timestamp = message["timestamp"].int
        seq = row["max_seqno"].int
        summary = Letter.preview(message)
    }
}
struct Letter: Identifiable {
    let id: String
    let sender, time, seq: Int
    let text, image: String
    let url: URL?
    static func preview(_ message: Wire) -> String {
        if message["sys_cancel"].yes || message["msg_type"].int == 5 { return "已撤回一条消息" }
        let raw = message["content"], value = raw.decoded
        switch message["msg_type"].int {
        case 1: return value["content"].text.or(raw.text)
        case 2: return "[图片]"
        default: return value.first("title","text","content","desc").plain.or("[其他消息]")
        }
    }
    init?(_ row: Wire) {
        id = row.first("msg_key","msg_seqno")
        guard !id.isEmpty else { return nil }
        sender = row["sender_uid"].int
        time = row["timestamp"].int
        seq = row["msg_seqno"].int
        text = Self.preview(row)
        let parsed = row["content"].decoded
        let resource = parsed["url"].text
        let host = resource.secureURL?.host ?? ""
        image = text == "[图片]" && host.hasSuffix(".hdslb.com") ? resource : ""
        url = row["sys_cancel"].yes ? nil : parsed.first("jump_url","url").biliLink
    }
    static func payload(_ value: String) throws -> String {
        String(decoding: try JSONEncoder().encode(["content":value]), as: UTF8.self)
    }
}
extension Service {
    func notifications(_ box: Mailbox, cursor: [String:String]) async throws -> Batch<Notice> {
        var params = ["mobi_app":"web","build":"0"]
        if box == .system { params["page_size"] = "20" }
        else { params["platform"] = "web"; params["web_location"] = "333.40164" }
        return try await box.parse(request(box.api, params.merging(cursor) { _,new in new }))
    }
    func conversations(_ cursor: [String:String]) async throws -> Batch<Conversation> {
        let page = Int(cursor["pn"] ?? "1") ?? 1
        let params = ["session_type":"4","group_fold":"1","unfollow_fold":"0","sort_rule":"2","size":"50",
                      "build":"0","mobi_app":"web","web_location":"333.999","pn":String(page),"end_ts":cursor["end_ts"] ?? "0"]
        let data = try await request(.getSessions, params)
        let rows = data["session_list"].list
        let time = rows.last?["session_ts"].text ?? ""
        return Batch(items: rows.compactMap(Conversation.init),
                     next: data["has_more"].yes && !time.isEmpty ? ["pn":String(page+1),"end_ts":time] : nil)
    }
    func messages(_ chat: Conversation, cursor: [String:String]) async throws -> Batch<Letter> {
        let data = try await request(.fetchSessionMsgs, ["talker_id":String(chat.peer),"session_type":String(chat.type),
            "size":"30","begin_seqno":"0","end_seqno":cursor["end_seqno"] ?? "0","mobi_app":"web"])
        let rows = data["messages"].list.compactMap(Letter.init)
        let cursor = data["min_seqno"].text
        return Batch(items: rows.sorted { $0.seq > $1.seq }, next: data["has_more"].yes && !cursor.isEmpty ? ["end_seqno":cursor] : nil)
    }
    func send(_ text: String, to chat: Conversation, from sender: Int) async throws {
        guard !text.trimmed.isEmpty, sender > 0, chat.peer > 0 else { throw Failure("消息内容无效") }
        let params = ["msg[sender_uid]":String(sender),"msg[receiver_id]":String(chat.peer),"msg[receiver_type]":String(chat.type),
                      "msg[msg_type]":"1","msg[content]":try Letter.payload(text),"msg[dev_id]":Self.deviceID,
                      "msg[new_face_version]":"1","msg[timestamp]":String(Int(Date.now.timeIntervalSince1970))]
        let data = try await request(.sendMsg, params)
        if !data["key_hit_infos"]["toast"].text.isEmpty { throw Failure(data["key_hit_infos"]["toast"].text) }
    }
}
