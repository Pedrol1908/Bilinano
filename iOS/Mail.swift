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
// One ContentMessageShareSheet visit owns the selection and receipts.
// A user-initiated retry may send a rejected note without resending the card.
struct VideoMessageShare:Equatable,Sendable {
    static let limit = 100
    struct Recipient:Identifiable,Hashable,Sendable {
        let id:Int
        let name,avatar:String
        init(id:Int,name:String,avatar:String) {
            self.id = id
            let clean = name.unicodeScalars.prefix(128).filter {
                !$0.properties.isBidiControl && $0.properties.generalCategory != .control &&
                    !CharacterSet.newlines.contains($0)
            }
            self.name = String(String.UnicodeScalarView(clean)).trimmed.or("用户\(id)")
            self.avatar = CreatorAppearance.image(avatar)?.absoluteString ?? ""
        }
    }
    struct Target:Hashable,Sendable {
        let scope:HistoryScope
        let aid,ownerID:Int
        let bv,key:String
        let url:URL
        let content:String
        init?(draft:VideoShareDraft,aid:Int,ownerID:Int,scope:HistoryScope,precise:Bool = false) {
            // Reuse the same validated public BV, CID, page and frozen progress.
            guard let source = VideoDynamicShare.Target(draft:draft,aid:aid,scope:scope,precise:precise),
                  ownerID >= 0 else { return nil }
            var thumb = ""
            if let image = draft.cover,var parts = URLComponents(url:image,resolvingAgainstBaseURL:false) {
                parts.query = nil
                parts.fragment = nil
                if let address = parts.string,let clean = CreatorAppearance.image(address) {
                    thumb = clean.absoluteString
                }
            }
            // ContentSharePayload.cardContent: type 7 UGC resource, source 5.
            // Never put an image share attachment, access token or playback URL here.
            let item:[String:Any] = [
                "id":String(aid),"title":draft.title,"headline":draft.title,"source":5,
                "thumb":thumb,"url":source.url.absoluteString,"author":draft.owner,"author_id":String(ownerID)
            ]
            guard let bytes = try? JSONSerialization.data(withJSONObject:item,options:[.sortedKeys]),
                  let json = String(data:bytes,encoding:.utf8) else { return nil }
            self.scope = scope
            self.aid = aid
            self.ownerID = ownerID
            bv = source.bv
            key = source.key
            url = source.url
            content = json
        }
    }
    struct Token:Equatable,Sendable {
        let id,attempt:UUID
        let target:Target
        let receiver:Int
        let note:String
        let noteOnly:Bool
        var scope:HistoryScope { target.scope }
        var aid:Int { target.aid }
        var bv:String { target.bv }
        var url:URL { target.url }
        var content:String { target.content }
        fileprivate init(id:UUID,target:Target,receiver:Int,note:String,noteOnly:Bool) {
            self.id = id
            self.attempt = UUID()
            self.target = target
            self.receiver = receiver
            self.note = note
            self.noteOnly = noteOnly
        }
    }
    enum Result:Equatable,Sendable { case sent(Int),rejected,uncertain,stale,loginRequired }
    private enum Step:Equatable,Sendable {
        case card,note,rejectedCard,rejectedNote,unknownCard,unknownNote,sent
        var rejected:Bool { self == .rejectedCard || self == .rejectedNote }
        var unknown:Bool { self == .unknownCard || self == .unknownNote }
    }
    private struct Delivery:Equatable,Sendable {
        let id:UUID
        var step:Step
    }
    private var account:HistoryScope?
    private var bound:Target?
    private var message = ""
    private var tickets:[Int:Delivery] = [:]
    private var queue:[Int] = []
    private var active:Token?
    private(set) var contacts:[Recipient] = []
    private(set) var selected = Set<Int>()
    private(set) var stopped = false
    private(set) var result:Result?
    var busy:Bool { active != nil || !queue.isEmpty }
    var locked:Bool { stopped || bound != nil }
    var canSend:Bool { !busy && !stopped && !selected.isEmpty && (bound == nil || failed > 0) }
    var completed:Int { tickets.values.filter { $0.step == .sent }.count }
    var uncertain:Int { tickets.values.filter { $0.step.unknown }.count }
    var failed:Int { tickets.values.filter { $0.step.rejected }.count }
    var done:Bool { !stopped && !busy && !tickets.isEmpty && tickets.count == completed }
    init() {}

    static func recent(_ data:Wire) -> [Recipient] {
        var seen = Set<Int>()
        return data["session_list"].list.prefix(30).compactMap { row -> Recipient? in
            guard row["session_type"].actionCount.intValue == 1,
                  let uid = row["talker_id"].actionCount.intValue,uid > 0,seen.insert(uid).inserted else { return nil }
            let info = row["account_info"]
            if let mid = info["mid"].actionCount.intValue,mid > 0,mid != uid {
                return Recipient(id:uid,name:"",avatar:"")
            }
            return Recipient(id:uid,name:info.first("name","uname"),avatar:info.first("pic_url","face","avatar_url"))
        }
    }
    static func following(_ data:Wire,page:Int) -> (items:[Recipient],more:Bool) {
        guard page > 0 else { return ([],false) }
        let list = data["list"].list
        var seen = Set<Int>()
        let items = list.prefix(50).compactMap { row -> Recipient? in
            guard let uid = row["mid"].actionCount.intValue,uid > 0,seen.insert(uid).inserted else { return nil }
            return Recipient(id:uid,name:row["uname"].text,avatar:row["face"].text)
        }
        let total = data["total"].actionCount.intValue ?? 0
        return (items,!list.isEmpty && total > 0 && page <= (total-1)/50)
    }
    static func manualUID(_ query:String,scope:HistoryScope) -> Int? {
        let raw = query.trimmed
        guard scope.primary > 0,(1...19).contains(raw.utf8.count),raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let uid = Int(raw),uid > 0,uid != scope.primary else { return nil }
        return uid
    }
    static func user(_ data:Wire,uid:Int) -> Recipient? {
        let card = data["card"]
        guard uid > 0,card["mid"].actionCount.intValue == uid,!card["name"].text.trimmed.isEmpty else { return nil }
        return Recipient(id:uid,name:card["name"].text,avatar:card["face"].text)
    }
    static func fit(_ text:String) -> String {
        var remaining = limit
        var end = text.startIndex
        while end < text.endIndex {
            let cost = text[end].utf16.count
            guard cost <= remaining else { break }
            remaining -= cost
            end = text.index(after:end)
        }
        return String(text[..<end])
    }
    func visible(_ query:String) -> [Recipient] {
        let word = query.trimmed
        if word.isEmpty { return contacts }
        return contacts.filter { $0.name.localizedCaseInsensitiveContains(word) || String($0.id).contains(word) }
    }
    private mutating func editable(_ scope:HistoryScope) -> Bool {
        guard !locked,scope.primary > 0,account == nil || account == scope else { return false }
        account = scope
        return true
    }
    mutating func merge(_ items:[Recipient],scope:HistoryScope) {
        guard editable(scope) else { return }
        var seen = Set(contacts.map(\.id))
        for person in items where person.id > 0 && person.id != scope.primary && seen.insert(person.id).inserted {
            contacts.append(person)
        }
    }
    @discardableResult mutating func add(_ person:Recipient,scope:HistoryScope) -> Bool {
        guard person.id > 0,person.id != scope.primary,editable(scope) else { return false }
        contacts.removeAll { $0.id == person.id }
        contacts.insert(person,at:0)
        selected.insert(person.id)
        return true
    }
    @discardableResult mutating func toggle(_ person:Recipient,scope:HistoryScope) -> Bool {
        guard editable(scope),person.id > 0,person.id != scope.primary,contacts.contains(person) else { return false }
        if selected.contains(person.id) { selected.remove(person.id) }
        else { selected.insert(person.id) }
        return true
    }
    func status(_ id:Int) -> String {
        guard let step = tickets[id]?.step else { return "" }
        switch step {
        case .card: return stopped ? "未发送" : active?.receiver == id ? "正在发卡片" : "等待发送"
        case .note: return stopped ? "卡片已发，附言未发" : active?.receiver == id ? "正在发附言" : "卡片已发，附言待发"
        case .rejectedCard: return "卡片发送失败"
        case .rejectedNote: return "卡片已发，仅需补发附言"
        case .unknownCard: return "卡片结果不明，请查看私信"
        case .unknownNote: return "卡片已发，附言结果不明"
        case .sent: return "已发送"
        }
    }
    // Re-enter only after an explicit tap. Selection and note are frozen
    // for this batch, including retries of an already confirmed card's note.
    mutating func begin(target:Target,note:String) -> Bool {
        guard canSend,account == target.scope else { return false }
        let ids = contacts.map(\.id).filter { selected.contains($0) }
        guard !ids.isEmpty,ids.count == selected.count else { return false }
        if let bound {
            guard target == bound,ids.allSatisfy({ tickets[$0]?.step.rejected == true }) else { return false }
            for uid in ids {
                if tickets[uid]?.step == .rejectedNote { tickets[uid]?.step = .note }
                else { tickets[uid] = Delivery(id:UUID(),step:.card) }
            }
        } else {
            guard note.utf16.count <= Self.limit,!note.utf8.contains(0) else { return false }
            bound = target
            message = note.trimmed
            for uid in ids { tickets[uid] = Delivery(id:UUID(),step:.card) }
        }
        queue = Array(ids.reversed())
        result = nil
        return true
    }
    mutating func next(scope:HistoryScope) -> Token? {
        guard !stopped,busy,let bound else { return nil }
        guard scope == account,scope == bound.scope else { cancel(); return nil }
        guard active == nil,let uid = queue.popLast() else { return nil }
        guard uid > 0,uid != scope.primary,let ticket = tickets[uid],
              ticket.step == .card || (ticket.step == .note && !message.isEmpty) else { cancel(); return nil }
        let token = Token(id:ticket.id,target:bound,receiver:uid,note:message,noteOnly:ticket.step == .note)
        active = token
        return token
    }
    @discardableResult mutating func finish(_ token:Token,_ response:Result,scope:HistoryScope? = nil) -> Bool {
        guard !stopped,token == active,var ticket = tickets[token.receiver],ticket.id == token.id else { return false }
        guard scope == nil || scope == account else { cancel(); return false }
        switch response {
        case .sent(let receipt) where receipt > 0:
            if !token.noteOnly && !message.isEmpty {
                ticket.step = .note
                queue.append(token.receiver)
            } else { ticket.step = .sent }
            result = response
        case .sent,.uncertain:
            ticket.step = token.noteOnly ? .unknownNote : .unknownCard
            result = .uncertain
        case .rejected:
            ticket.step = token.noteOnly ? .rejectedNote : .rejectedCard
            result = .rejected
        case .stale:
            cancel()
            return true
        case .loginRequired:
            active = nil
            stop(.loginRequired)
            return true
        }
        tickets[token.receiver] = ticket
        active = nil
        if queue.isEmpty {
            selected = Set(tickets.compactMap { uid,entry in entry.step.rejected ? uid : nil })
        }
        return true
    }
    mutating func cancel() {
        guard !stopped else { return }
        if let active {
            tickets[active.receiver]?.step = active.noteOnly ? .unknownNote : .unknownCard
        }
        stop(.stale)
    }
    private mutating func stop(_ reason:Result) {
        stopped = true
        result = reason
        queue.removeAll()
        selected.removeAll()
        active = nil
        message = ""
        bound = nil
        if reason == .stale { contacts.removeAll() }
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
}
struct Conversation: Identifiable, Hashable {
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
    let key:String
    let withdrawnKey:String?
    private(set) var withdrawn:Bool
    private(set) var text,image:String
    private(set) var url:URL?
    func mayWithdraw(user:Int) -> Bool {
        sender == user && user > 0 && !withdrawn && (Int64(key) ?? 0) > 0
    }
    mutating func markWithdrawn() {
        withdrawn = true; text = "已撤回一条消息"; image = ""; url = nil
    }
    static func applyWithdrawals(_ input:[Letter]) -> [Letter] {
        let keys = Set(input.compactMap(\.withdrawnKey))
        return input.compactMap { row in
            if let target = row.withdrawnKey, input.contains(where:{ $0.key == target && $0.withdrawnKey == nil }) { return nil }
            guard keys.contains(row.key) else { return row }
            var copy = row
            copy.markWithdrawn()
            return copy
        }
    }
    static func preview(_ message: Wire) -> String {
        if message["msg_status"].int == 1 || message["sys_cancel"].yes || message["msg_type"].int == 5 { return "已撤回一条消息" }
        let raw = message["content"], value = raw.decoded
        switch message["msg_type"].int {
        case 1: return value["content"].text.or(raw.text)
        case 2: return "[图片]"
        default: return value.first("title","text","content","desc").plain.or("[其他消息]")
        }
    }
    init?(_ row: Wire) {
        let raw = row["msg_key"].text
        let stable = (Int64(raw) ?? 0) > 0 ? raw : ""
        let number = row["msg_seqno"].int
        guard !stable.isEmpty || number > 0 else { return nil }
        key = stable
        id = stable.isEmpty ? "seq-\(number)" : stable
        withdrawn = row["msg_status"].int == 1 || row["sys_cancel"].yes || row["msg_type"].int == 5
        let target = row["content"].decoded.text
        withdrawnKey = row["msg_type"].int == 5 && (Int64(target) ?? 0) > 0 ? target : nil
        sender = row["sender_uid"].int
        time = row["timestamp"].int
        seq = row["msg_seqno"].int
        text = Self.preview(row)
        let parsed = row["content"].decoded
        let resource = parsed["url"].text
        let host = resource.secureURL?.host ?? ""
        image = !withdrawn && text == "[图片]" && host.hasSuffix(".hdslb.com") ? resource : ""
        url = withdrawn ? nil : parsed.first("jump_url","url").biliLink
    }
    static func payload(_ value: String) throws -> String {
        String(decoding: try JSONEncoder().encode(["content":value]), as: UTF8.self)
    }
}
extension Service {
    func notifications(_ box: Mailbox, cursor: [String:String],user:Int) async throws -> Batch<Notice> {
        var params = ["mobi_app":"web","build":"0"]
        if box == .system { params["page_size"] = "20" }
        else { params["platform"] = "web"; params["web_location"] = "333.40164" }
        let data = try await owned(box.api,params.merging(cursor) { _,new in new },user:user)
        return box.parse(data)
    }
    // MessageRepository.getSessions. The normal inbox requests fifty;
    // ContentMessageShareSheet requests the first thirty and keeps only DMs.
    private static func sessionFields(page:Int,size:Int,end:String) -> [String:String] {
        ["session_type":"4","group_fold":"1","unfollow_fold":"0","sort_rule":"2","size":String(size),
         "build":"0","mobi_app":"web","web_location":"333.999","pn":String(page),"end_ts":end]
    }

    // An empty recommendation service can fall back to conversations.
    // A cancellation, account error, challenge or rate limit must not start
    // another network request on a different endpoint.
    private func allowRecipientFallback(_ error:Error,scope:HistoryScope,version:Int) throws {
        try requireVideoRecipientSession(scope,version:version)
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
        if let failure = error as? Failure,
           [-101,-102,-111,-352,-403,-412,-509,401,403,412,429].contains(failure.code) { throw failure }
    }

    func videoShareRecipients(scope:HistoryScope) async throws -> [VideoMessageShare.Recipient] {
        let version = playbackRevision
        try requireVideoRecipientSession(scope,version:version)
        do {
            let proposed = try await videoShareTargets(scope,size:5)
            try requireVideoRecipientSession(scope,version:version)
            var seen = Set<Int>()
            let contacts = proposed.filter { $0.id > 0 && $0.id != scope.primary && seen.insert($0.id).inserted }
            if !contacts.isEmpty { return Array(contacts.prefix(5)) }
        } catch {
            try allowRecipientFallback(error,scope:scope,version:version)
        }

        let fields = Self.sessionFields(page:1,size:30,end:"0")
        let data = try await scopedRequest(.getSessions,fields,scope:scope)
        try requireVideoRecipientSession(scope,version:version)
        guard data.valueMap != nil,!data["session_list"].exists || data["session_list"].isList else {
            throw Failure("最近会话列表不可用")
        }
        var recent = VideoMessageShare.recent(data).filter { $0.id != scope.primary }
        // Resolve only missing names, once per distinct talker, in order.
        // Keep the UID fallback on ordinary failures and retain no global
        // recipient cache, message text, read state or selected recipients.
        for index in recent.indices {
            let person = recent[index]
            guard person.name == "用户\(person.id)" else { continue }
            try requireVideoRecipientSession(scope,version:version)
            do {
                let resolved = try await videoShareRecipient(uid:person.id,scope:scope)
                try requireVideoRecipientSession(scope,version:version)
                recent[index] = VideoMessageShare.Recipient(id:person.id,name:resolved.name,
                                                            avatar:person.avatar.or(resolved.avatar))
            } catch {
                try allowRecipientFallback(error,scope:scope,version:version)
                if error is URLError { break }
            }
        }
        try requireVideoRecipientSession(scope,version:version)
        return recent
    }

    func videoShareFollowing(page:Int,scope:HistoryScope) async throws
        -> (items:[VideoMessageShare.Recipient],more:Bool) {
        let version = playbackRevision
        try requireVideoRecipientSession(scope,version:version)
        guard page > 0,page <= Int(Int32.max) else { throw Failure("关注列表页码无效") }
        let fields = ["vmid":String(scope.primary),"pn":String(page),"ps":"50","order_type":""]
        let data = try await scopedRequest(.getFollowings,fields,scope:scope)
        try requireVideoRecipientSession(scope,version:version)
        guard data.valueMap != nil,!data["list"].exists || data["list"].isList else {
            throw Failure("关注列表不可用")
        }
        let result = VideoMessageShare.following(data,page:page)
        return (result.items.filter { $0.id != scope.primary },result.more)
    }

    // MessageUserInfoLoader.fetch. Do not use a name for another MID, or
    // turn a missing card into an implicitly selected recipient.
    func videoShareRecipient(uid:Int,scope:HistoryScope) async throws -> VideoMessageShare.Recipient {
        let version = playbackRevision
        try requireVideoRecipientSession(scope,version:version)
        guard uid > 0,uid != scope.primary else { throw Failure("请输入其他用户的有效 UID") }
        let card:Wire?
        do {
            card = try await scopedRequest(.getUserCard,["mid":String(uid),"photo":"true"],scope:scope)
        } catch {
            try allowRecipientFallback(error,scope:scope,version:version)
            if let reason = error as? Failure,reason.code == -404 || reason.code == -400 {
                throw Failure("未找到该用户",reason.code)
            }
            if let network = error as? URLError { throw network }
            card = nil
        }
        try requireVideoRecipientSession(scope,version:version)
        if let card {
            guard card["card"]["mid"].actionCount.intValue == uid else { throw Failure("无法核对收件人 UID") }
            if let person = VideoMessageShare.user(card,uid:uid) { return person }
        }
        let profile = try await scopedRequest(.getSpaceInfo,["mid":String(uid)],scope:scope,signed:true)
        try requireVideoRecipientSession(scope,version:version)
        guard profile["mid"].actionCount.intValue == uid,
              let name = profile.valueMap?["name"] as? String,!name.trimmed.isEmpty
        else { throw Failure("未找到该用户") }
        return VideoMessageShare.Recipient(id:uid,name:name,avatar:profile["face"].text)
    }

    func conversations(_ cursor: [String:String],user:Int) async throws -> Batch<Conversation> {
        let page = Int(cursor["pn"] ?? "1") ?? 1
        let params = Self.sessionFields(page:page,size:50,end:cursor["end_ts"] ?? "0")
        let data = try await owned(.getSessions,params,user:user)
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
        try await deliver(try Letter.payload(text),type:1,to:chat,from:sender)
    }
    func send(_ picture:DraftPhoto,to chat:Conversation,from sender:Int) async throws {
        guard sender > 0, chat.peer > 0,chat.type == 2 || chat.peer != sender else { throw Failure("请选择其他收件人") }
        let uploaded = try await upload([picture],for:.letter,user:sender)
        guard let item = uploaded.first else { throw Failure("未取得图片地址") }
        try Task.checkCancellation()
        try await deliver(try item.message(),type:2,to:chat,from:sender)
    }
    func withdraw(_ row:Letter,from chat:Conversation,user:Int) async throws {
        guard row.mayWithdraw(user:user) else { throw Failure("只能撤回本人发送且未撤回的消息") }
        try await deliver(row.key,type:5,to:chat,from:user)
    }
    private func deliver(_ body:String,type:Int,to chat:Conversation,from sender:Int) async throws {
        guard chat.type == 2 || chat.peer != sender else { throw Failure("不能给自己发消息") }
        let params = ["msg[sender_uid]":String(sender),"msg[receiver_id]":String(chat.peer),"msg[receiver_type]":String(chat.type),
                      "msg[msg_type]":String(type),"msg[content]":body,"msg[dev_id]":Self.deviceID,
                      "msg[new_face_version]":"1","msg[timestamp]":String(Int(Date.now.timeIntervalSince1970))]
        let data = try await owned(.sendMsg,params,user:sender)
        if !data["key_hit_infos"]["toast"].text.isEmpty { throw Failure(data["key_hit_infos"]["toast"].text) }
    }
}
