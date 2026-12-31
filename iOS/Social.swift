// GPL-3.0 · CommentRepository, DynamicModels, DynamicCreateModels and TopicRepository.
import Foundation

struct Subject: Hashable {
    let id: String
    let type: Int
    var fields: [String:String] { ["oid": id, "type":String(type)] }
    init(id: String, type: Int) { self.id = id; self.type = type }
    init(dynamic: Wire) {
        let basic = dynamic["basic"]
        let post = dynamic["modules"]["module_dynamic"]["major"]
        let aid = post["archive"]["aid"].text
        type = basic["comment_type"].int > 0 ? basic["comment_type"].int : (aid.isEmpty ? 17 : 1)
        id = basic.first("comment_id_str","comment_id").or(aid).or(dynamic["id_str"].text)
    }
    func post(_ text: String, root: String?, parent: String?,pictures:String? = nil,sync:Bool = false) -> [String:String] {
        var params = fields
        params["message"] = text
        params["plat"] = "1"
        params["pictures"] = pictures
        if sync && root == nil && parent == nil { params["sync_to_dynamic"] = "1" }
        if let parent { params["root"] = root ?? parent; params["parent"] = parent }
        return params
    }
}
extension Subject {
    // VideoPlaybackPolicies.resolveCommentReplyTargets and resolveCommentReplyMessage.
    // Use the selected child as parent. A thread composer with no child replies to the root.
    func submission(_ draft:String,thread:Remark?,reply:Remark?,pictures:String?,sync:Bool) throws -> [String:String] {
        guard let thread else {
            guard reply == nil else { throw Failure("回复对象已变化，请重新选择") }
            return post(draft.trimmed,root:nil,parent:nil,pictures:pictures,sync:sync)
        }
        guard let rootID = Int(thread.id),rootID > 0,let parentID = Int((reply ?? thread).id),parentID > 0 else {
            throw Failure("回复目标无效，请重新打开评论")
        }
        let child = parentID != rootID
        let targets = CommentReplyPolicy.targets(replyID:parentID,replyRoot:child ? rootID : nil)
        let message = CommentReplyPolicy.message(draft,replyName:reply?.name,replyRoot:child ? rootID : nil)
        return post(message,root:String(targets.root),parent:String(targets.parent),pictures:pictures,sync:false)
    }
}

struct CommentPreview:Identifiable,Sendable {
    let id:String
    let content:CommentContent
    let reaction:CommentWritePolicy.Reaction
    init(confirmed row:Remark) {
        id = row.id
        content = row.content
        reaction = .init(liked:row.liked,disliked:row.disliked,likes:max(0,row.likes))
    }
    init?(_ raw:Wire,index:Int? = nil) {
        let value = raw.first("rpid_str","rpid")
        if !value.isEmpty,value != "0" { id = value }
        else if let index { id = "inline-\(index)" }
        else { return nil }
        content = CommentContent(raw)
        reaction = .init(liked:raw["action"].int == 1,disliked:raw["action"].int == 2,likes:content.likeCount)
    }
    static func target(limit:Int,total:Int,existing:Int) -> Int {
        min(max(1,min(10,limit)),max(total,existing))
    }
    static func merge(_ selected:[Self],with fetched:[Self],excluding root:String,limit:Int) -> [Self] {
        var seen = Set<String>()
        var rows = selected.filter { seen.insert($0.id).inserted }
        guard rows.count < limit else { return rows }
        for row in fetched where row.id != root && seen.insert(row.id).inserted {
            rows.append(row)
            if rows.count >= limit { break }
        }
        return rows
    }
}

// ReplyComponents.resolveReplyPrimaryTapTarget. Inline timestamps and
// thread previews have their own explicit destinations.
enum ReplyPrimaryTap:Equatable {
    case reply, thread, none
    static func resolve(canReply:Bool,hasThread:Bool) -> Self {
        canReply ? .reply : (hasThread ? .thread : .none)
    }
}

struct Remark: Identifiable {
    let id, name, face, text, date: String
    let locationBadge,sexBadge:String?
    // ReplyComponents.resolveReplySpecialLabelText. The service's first
    // label takes precedence over a creator reaction synthesized locally.
    static let creatorLike = "UP主觉得很赞"
    let specialLabel:String?
    var creatorLiked:Bool { specialLabel == Self.creatorLike }
    var footerLabel:String? { creatorLiked ? nil : specialLabel }
    var threadParent,threadRoot,threadDialog:String
    let shareExtras:ReplySharePolicy.Extras
    let translationAvailable:Bool
    let createdAt:Int
    let charged:Bool
    var searchChildren:[Remark]
    let mid:Int
    var replies:Int
    let pictures: [String]
    var liked, disliked: Bool
    var likes: Int
    let singleAspect: Double
    let content: CommentContent
    var previews:[CommentPreview]
    var snippets:[CommentContent] { previews.map(\.content) }
    var canReply:Bool { (Int(id) ?? 0) > 0 }
    mutating func includeReply(_ preview:CommentPreview) {
        guard preview.id != id,!previews.contains(where:{ $0.id == preview.id }) else { return }
        replies = min(Int.max - 1,max(replies,previews.count)) + 1
        previews = Array(([preview] + previews).prefix(10))
    }
    init?(_ raw: Wire) { self.init(raw,inline:true,showUpFlag:false) }
    init?(_ raw:Wire,showUpFlag:Bool) { self.init(raw,inline:true,showUpFlag:showUpFlag) }
    private init?(_ raw:Wire,inline:Bool,showUpFlag:Bool) {
        id = raw.first("rpid_str","rpid")
        threadParent = raw.first("parent_str","parent").trimmed
        threadRoot = raw.first("root_str","root").trimmed
        threadDialog = raw.first("dialog_str","dialog").trimmed
        shareExtras = ReplySharePolicy.Extras(raw)
        guard !id.isEmpty, id != "0" else { return nil }
        let user = raw["member"]
        name = user["uname"].text.or("用户")
        face = user["avatar"].text
        mid = user["mid"].int > 0 ? user["mid"].int : raw["mid"].int
        text = raw["content"]["message"].text
        translationAvailable = CommentTranslationPolicy.offer(hint:raw["reply_control"]["translation_switch"].int,
                                                               message:text)
        date = [Format.age(raw["ctime"].int),raw["reply_control"]["location"].text].filter { !$0.isEmpty }.joined(separator: " · ")
        locationBadge = CommentLocationPolicy.badge(raw["reply_control"]["location"].text)
        sexBadge = CommentLocationPolicy.sex(user["sex"].text)
        let label = raw["card_label"].list.lazy.map { $0["text_content"].text.trimmed }.first { !$0.isEmpty }
        specialLabel = label ?? (showUpFlag && raw["up_action"]["like"].yes ? Self.creatorLike : nil)
        replies = max(raw["rcount"].int,raw["count"].int)
        let photos = raw["content"]["pictures"].list.compactMap { picture -> (String,Double)? in
            guard let url = ReplyMedia.original(picture["img_src"].text) else { return nil }
            return (url,ReplyMedia.aspect(picture))
        }
        pictures = photos.prefix(9).map { $0.0 }
        singleAspect = photos.first?.1 ?? (4.0/3)
        likes = raw["like"].int
        createdAt = raw["ctime"].int
        charged = !raw["reply_control"]["charged_desc"].text.trimmed.isEmpty ||
            raw["card_label"].list.contains { $0["text_content"].text.contains("充电") }
        // Keep only one level. Child previews cannot recursively expand the response.
        searchChildren = inline ? raw["replies"].list.prefix(10).compactMap {
            Remark($0,inline:false,showUpFlag:showUpFlag)
        } : []
        liked = raw["action"].int == 1
        disliked = raw["action"].int == 2
        content = CommentContent(raw)
        let selected = raw["replies"].list.enumerated().compactMap { CommentPreview($0.element,index:$0.offset) }
        previews = CommentPreview.merge(selected,with:[],excluding:id,limit:10)
    }
}
// SentCommentReplyStore and VideoCommentReactions. These are confirmed
// writes for one live video page and its sheets, never a second remote
// cursor. A late page can add metadata but cannot reverse those writes.
struct CommentWritePolicy {
    let subject:Subject
    let scope:HistoryScope
    private struct Thread {
        var sent:[Remark] = []
        var count = 0
        var balance = 0
        var revision:UInt = 0
    }
    struct Reaction:Equatable,Sendable {
        let liked,disliked:Bool
        let likes:Int
        func toggling(positive:Bool) -> Self {
            let next = positive && !liked
            let count = max(0,likes)
            let after = next == liked ? count : (next ? min(Int.max-1,count)+1 : max(0,count-1))
            return Self(liked:next,disliked:!positive && !disliked,likes:after)
        }
    }
    enum Change {
        case sent(Remark,known:Bool)
        case removed(String)
        case reaction(Remark)
    }
    private var roots:[Remark] = []
    private var threads:[String:Thread] = [:]
    private var removed = Set<String>()
    private var actions:[String:Reaction] = [:]
    private var actionOrder:[String] = []
    private(set) var revision:UInt = 0
    var hasWrites:Bool { revision != 0 || !actions.isEmpty }
    init(subject:Subject,scope:HistoryScope) {
        self.subject = subject
        self.scope = scope
    }
    func matches(_ subject:Subject,_ scope:HistoryScope) -> Bool {
        self.subject == subject && self.scope == scope
    }
    func deleted(_ id:String) -> Bool { removed.contains(id) }
    func replyBalance(_ root:String) -> Int { threads[root]?.balance ?? 0 }
    func sentTarget(_ id:String,root:String) -> Remark? {
        guard !deleted(id),!deleted(root),
              let row = threads[root]?.sent.first(where:{ $0.id == id && $0.threadRoot == root }) else { return nil }
        return reaction(row)
    }
    // nil means a duplicate deletion or a result for an already deleted
    // target. An acknowledged row may still need storing for another sort.
    mutating func record(_ change:Change,under parent:Remark?) -> Int? {
        if let parent,deleted(parent.id) { return nil }
        let delta:Int
        switch change {
        case .reaction(let row):
            let value = Reaction(liked:row.liked,disliked:row.disliked,likes:max(0,row.likes))
            return store(value,id:row.id,root:parent?.id) ? 0 : nil
        case .sent(let row,let known):
            guard !deleted(row.id),row.id != parent?.id else { return nil }
            if let parent {
                var entry = threads[parent.id] ?? Thread()
                guard !entry.sent.contains(where:{ $0.id == row.id }) else { return 0 }
                entry.sent.append(row)
                threads[parent.id] = entry
                delta = known || parent.previews.contains(where:{ $0.id == row.id }) ? 0 : 1
            } else {
                guard !roots.contains(where:{ $0.id == row.id }) else { return 0 }
                roots.append(row)
                delta = known ? 0 : 1
            }
        case .removed(let id):
            guard id != parent?.id,removed.insert(id).inserted else { return nil }
            actions[id] = nil
            actionOrder.removeAll { $0 == id }
            if let parent { threads[parent.id]?.sent.removeAll { $0.id == id } }
            else {
                threads[id] = nil
                roots.removeAll { $0.id == id }
            }
            delta = -1
        }
        revision &+= 1
        if let parent {
            var entry = threads[parent.id] ?? Thread()
            let before = max(entry.count,parent.replies,parent.previews.count)
            entry.count = delta > 0 ? min(Int.max-1,before)+1 : max(0,before+delta)
            entry.balance += delta
            entry.revision = revision
            threads[parent.id] = entry
        }
        return delta
    }
    // Preview and full rows share one confirmed result. A reaction never
    // changes a thread count or invalidates pending comment pagination.
    mutating func store(_ result:Reaction,id:String,root:String?) -> Bool {
        guard id != root,!deleted(id),root.map({ !deleted($0) }) ?? true else { return false }
        actions[id] = result
        actionOrder.removeAll { $0 == id }
        actionOrder.append(id)
        if actionOrder.count > 512 { actions[actionOrder.removeFirst()] = nil }
        return true
    }
    func reaction(_ sample:CommentPreview) -> Reaction {
        actions[sample.id] ?? sample.reaction
    }
    func reaction(_ original:Remark) -> Remark {
        guard let action = actions[original.id] else { return original }
        var item = original
        item.liked = action.liked
        item.disliked = action.disliked
        item.likes = action.likes
        return item
    }
    func supplements(_ rows:[CommentPreview],for root:String) -> [CommentPreview] {
        guard !deleted(root) else { return [] }
        return rows.filter { $0.id != root && !deleted($0.id) }
    }
    func replies(_ remote:[Remark],root:String,includeSends:Bool) -> [Remark] {
        guard !deleted(root) else { return [] }
        // Dialog pages are a strict subset of a floor. Do not inject the
        // rest of that floor into an anchor-specific conversation.
        let local = includeSends ? threads[root]?.sent ?? [] : []
        var seen = Set<String>()
        return (remote + local).compactMap { row in
            guard !deleted(row.id),seen.insert(row.id).inserted else { return nil }
            return reaction(row)
        }
    }
    func main(_ remote:[Remark],includeSends:Bool,started:UInt) -> [Remark] {
        guard hasWrites else { return remote }
        let ids = Set(remote.map(\.id))
        let pending = includeSends ? roots.reversed().filter { !ids.contains($0.id) } : []
        return (pending + remote).compactMap { row in
            guard !deleted(row.id) else { return nil }
            var item = reaction(row)
            item.searchChildren = item.searchChildren.filter { !deleted($0.id) }.map { reaction($0) }
            guard let thread = threads[item.id] else { return item }
            // Newest local sends lead the compact preview. Detail pages
            // independently append their local copies in send order.
            let sent = thread.sent.reversed().prefix(10).map { CommentPreview(confirmed:$0) }
            let current = supplements(row.previews,for:row.id)
            let removals = row.previews.count - current.count
            item.previews = CommentPreview.merge(sent,with:current,excluding:item.id,limit:10)
            let reported = max(0,row.replies)-removals
            let count = thread.revision > started ? thread.count : max(reported,thread.count)
            item.replies = max(count,item.previews.count)
            return item
        }
    }
}
extension Media {
    static func author(_ id: Int, _ name: String, _ face: String = "") -> Media? {
        Media(Wire(["mid":id,"uname":name,"face":face]), kind: .user)
    }
}
struct TopicInfo: Equatable, Sendable {
    let id:Int
    let name,description,sharePic,shareURL:String
    let view,discuss,dynamics:Int
    let creatorName,creatorFace:String
    let creatorMID:Int
    static func read(_ data:Wire) -> TopicInfo? {
        let root = data["topic_info"].exists ? data["topic_info"] : data
        let item = root["topic_item"].exists ? root["topic_item"] : root
        let creator = root["topic_creator"]
        let name = item["name"].text
        guard !name.isEmpty || item["id"].int > 0 else { return nil }
        return TopicInfo(id:item["id"].int,name:name,description:item["description"].text,
                         sharePic:item["share_pic"].text,shareURL:item["share_url"].text,
                         view:item["view"].int,discuss:item["discuss"].int,dynamics:item["dynamics"].int,
                         creatorName:creator["name"].text,creatorFace:creator["face"].text,
                         creatorMID:creator["uid"].int)
    }
}

struct TopicSortOption: Identifiable, Equatable, Sendable {
    let sortBy: Int
    let sortName: String
    var id: Int { sortBy }
    static func list(_ data: Wire) -> [Self] {
        var rows:[Self] = []
        for row in data["topic_card_list"]["topic_sort_by_conf"]["all_sort_by"].list {
            let value = row["sort_by"].int
            guard value >= 0,!rows.contains(where:{ $0.sortBy == value }) else { continue }
            rows.append(TopicSortOption(sortBy:value,sortName:row["sort_name"].text))
        }
        return rows
    }
}

enum TimelineKind: Hashable {
    case subscriptions, user(Int), topic(Int)
}
enum PostBody {
    static func build(_ text:String,user:Int,repost:String?,closed:Bool = false,title:String = "",pictures:[UploadedPicture] = []) throws -> Data {
        guard user > 0, pictures.count <= PictureUse.dynamic.limit, title.trimmed.count <= 20,
              repost == nil || (pictures.isEmpty && title.trimmed.isEmpty) else { throw Failure("请检查动态标题或图片数量") }
        var parts:[[String:Any]] = text.trimmed.isEmpty ? [] : [["type":1,"raw_text":text,"biz_id":""]]
        if parts.isEmpty && !pictures.isEmpty { parts = [["type":1,"raw_text":" ","biz_id":""]] }
        var body:[String:Any] = ["contents":parts]
        if !title.trimmed.isEmpty { body["title"] = title.trimmed }
        let scene = repost != nil ? 4 : pictures.isEmpty ? 1 : 2
        var content:[String:Any] = ["content":body,"scene":scene]
        if repost == nil {
            guard !parts.isEmpty else { throw Failure("内容不能为空") }
            if !pictures.isEmpty { content["pics"] = pictures.map(\.fields) }
            content["meta"] = ["app_meta":["from":"create.dynamic.web","mobi_app":"web"]]
            content["upload_id"] = "\(user)_\(Int(Date.now.timeIntervalSince1970))_\(Int.random(in: 1000...9999))"
            if closed { content["option"] = ["close_comment":1] }
        } else { content["attach_card"] = NSNull() }
        var fields: [String:Any] = ["dyn_req":content]
        if let repost { fields["web_repost_src"] = ["dyn_id_str":repost] }
        return try JSONSerialization.data(withJSONObject: fields)
    }
}
extension Service {
    // The selected samples from the first page come first. A visible row can
    // fetch at most one small page, never an entire thread.
    func previewReplies(_ subject:Subject,root:String,count:Int) async throws -> [CommentPreview] {
        guard let oid = Int(subject.id),oid > 0,subject.type > 0,(Int(root) ?? 0) > 0,(1...10).contains(count) else { return [] }
        var params = subject.fields
        params["root"] = root
        params["pn"] = "1"
        params["ps"] = String(count)
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--comments-check") {
            guard root == "71",count == 3,subject.id == "777" else { throw Failure("预览请求不符合样本") }
            return ["71","72","73","74"].compactMap { key in
                CommentPreview(Wire(["rpid_str":key,"member":["uname":"样本"],"content":["message":"补充回复 " + key]]))
            }
        }
        #endif
        let response = try await request(.getReplyReply,params)
        try Task.checkCancellation()
        return response["replies"].list.prefix(count).compactMap { CommentPreview($0) }
    }
    // Mainland video replies use independent main/thread sort modes and
    // continuation tokens. Keep the legacy reader for other subject types.
    private func readVideoREST(_ read:MobileCommentPolicy.Read,route:MobileCommentPolicy.Route,
                               previous:MobileCommentPolicy.Position?) async throws -> VideoCommentBatch {
        guard read.root == nil,route != .grpc else { throw Failure("当前楼层不支持此种分页") }
        try requireCommentRead(read)
        let legacy = route == .legacy
        let fields = legacy ? try read.legacyFields(previous) : try read.mainFields(previous)
        let data:Wire
        do {
            data = try await request(legacy ? .getReplyListLegacy : .getReplyListMain,fields)
        } catch {
            try requireCommentRead(read)
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw error
        }
        try requireCommentRead(read)
        let resolved = MobileCommentPolicy.restRoute(data,requested:route)
        let page = try MobileCommentPolicy.Page(data,read:read,first:previous == nil)
        if previous == nil,resolved == .main,page.needsFallback(sort:read.sort) {
            throw Failure("主评论首屏未返回内容")
        }
        return try page.batch(data,read:read,route:resolved,previous:previous)
    }
    private func commentMetadata(_ read:MobileCommentPolicy.Read,page:Int) async throws -> Wire {
        try requireCommentRead(read)
        if let root = read.root {
            return try await request(.getReplyReply,["type":"1","oid":String(read.oid),
                "root":String(root),"pn":String(page),"ps":"20"])
        }
        return try await request(.getReplyListMain,read.mainFields(nil))
    }
    private func supplementComments(_ data:Wire,read:MobileCommentPolicy.Read) async throws -> Wire {
        var plan = CommentLocationPolicy(data,oid:read.oid,root:read.root)
        // Share one absolute deadline across REST requests. Slow transfers
        // must not restart the budget when another chunk or page arrives.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by:.seconds(CommentLocationPolicy.timeout))
        while let page = plan.page,clock.now < deadline {
            try requireCommentRead(read)
            do {
                let result = try await withThrowingTaskGroup(of:Wire?.self) { group -> Wire? in
                    group.addTask { try await self.commentMetadata(read,page:page) }
                    group.addTask {
                        try await clock.sleep(until:deadline)
                        return nil
                    }
                    defer { group.cancelAll() }
                    return try await group.next() ?? nil
                }
                try requireCommentRead(read)
                guard let result,clock.now <= deadline else { break }
                plan.accept(result)
            } catch {
                try requireCommentRead(read)
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                break
            }
        }
        try requireCommentRead(read)
        return plan.data
    }
    func sortedCommentBatch(_ page:MobileCommentPolicy.Page,data:Wire,read:MobileCommentPolicy.Read,previous:MobileCommentPolicy.Position?,
                            locations:Bool) async throws -> VideoCommentBatch {
        try requireCommentRead(read)
        let original = try page.batch(data,read:read,route:.grpc,previous:previous)
        guard locations,!original.items.isEmpty else { return original }
        let enriched = try await supplementComments(data,read:read)
        let updated = try MobileCommentPolicy.Page(enriched,read:read,first:previous == nil)
        return try updated.batch(enriched,read:read,route:.grpc,previous:previous)
    }
    private func readVideoPage(_ read:MobileCommentPolicy.Read,previous:MobileCommentPolicy.Position?,
                               locations:Bool) async throws -> VideoCommentBatch {
        try requireCommentRead(read)
        if let previous,previous.route != .grpc {
            return try await readVideoREST(read,route:previous.route,previous:previous)
        }
        if read.sort == 2 {
            return try await readVideoREST(read,route:.legacy,previous:previous)
        }
        // After the first successful page, a cursor never changes transport.
        // A sorted DetailList cannot be reconstructed from REST page numbers.
        let fallback = previous == nil && read.root == nil
        if !fallback || preferCommentRPC(read) {
            do {
                let data = try await readCommentRPC(read,offset:previous?.offset)
                let page = try MobileCommentPolicy.Page(data,read:read,first:previous == nil)
                if !fallback || !page.needsFallback(sort:read.sort) {
                    return try await sortedCommentBatch(page,data:data,read:read,previous:previous,locations:locations)
                }
            } catch {
                guard fallback,MobileCommentPolicy.canFallback(error) else { throw error }
            }
        }
        do { return try await readVideoREST(read,route:.main,previous:nil) }
        catch {
            guard fallback,MobileCommentPolicy.canFallback(error) else { throw error }
            return try await readVideoREST(read,route:.legacy,previous:nil)
        }
    }
    private func mobileComments(_ read:MobileCommentPolicy.Read,cursor:[String:String],expected:Int,
                                followGoods:Bool,locations:Bool) async throws -> VideoCommentBatch {
        let previous = try read.position(cursor)
        var batch = try await readVideoPage(read,previous:previous,locations:locations)
        if previous == nil,read.root == nil,MobileCommentPolicy.unexpected(batch,expected:expected) {
            // A genuine empty list, section message or disabled input is
            // already a result. Only retry an unexplained positive count.
            try await Task.sleep(for:.milliseconds(350))
            try requireCommentRead(read)
            let count = max(expected,batch.total ?? 0)
            batch = try await readVideoPage(read,previous:nil,locations:locations)
            if MobileCommentPolicy.unexpected(batch,expected:count) {
                throw Failure("评论暂时无法加载，请重试或切换排序")
            }
        }
        if followGoods,read.root == nil {
            let raw = UserDefaults.standard.data(forKey:LocalCommentRules.storage) ?? Data()
            if LocalCommentRules.read(raw).blockGoods {
                // Empty and fully filtered pages are legal. Keep a manual
                // continuation after a bounded number of automatic reads.
                var trail = VideoCommentPolicy.PageTrail()
                var last = cursor
                var requests = 1
                while !batch.items.isEmpty,batch.items.allSatisfy({ $0.content.goods }),let next = batch.next {
                    switch trail.advance(from:last,to:next,grew:false,requests:requests) {
                    case .stalled:throw Failure("评论分页游标重复，请刷新")
                    case .end,.more:try requireCommentRead(read); return batch
                    case .probe:break
                    }
                    let newer = try await readVideoPage(read,previous:read.position(next),locations:locations)
                    last = next
                    requests += 1
                    var seen = Set(batch.items.map(\.id))
                    batch.items.append(contentsOf:newer.items.filter { seen.insert($0.id).inserted })
                    batch.fetchedPages += newer.fetchedPages
                    batch.next = newer.next
                    if let total = newer.total { batch.total = max(batch.total ?? 0,total) }
                }
            }
        }
        try requireCommentRead(read)
        return batch
    }
    func comments(_ subject: Subject, root: String?, sort: Int, cursor: [String:String]) async throws -> Batch<Remark> {
        try await commentPage(subject,root:root,sort:sort,cursor:cursor).batch
    }
    func commentPage(_ subject:Subject,root:String?,sort:Int,cursor:[String:String],
                     knownChildren:Int = 0,loaded:Int = 0,expectedCount:Int = 0,
                     scope:HistoryScope? = nil,followGoods:Bool = true,locations:Bool = true) async throws -> VideoCommentBatch {
        var params = subject.fields
        let page = Int(cursor["pn"] ?? "1") ?? 1
        params["pn"] = String(page); params["ps"] = "20"; params["sort"] = String(sort)
        params["root"] = root
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--comments-check") {
            guard subject.id == "777",subject.type == 1 else { throw Failure("评论主题不符") }
            func sample(_ id:String,_ body:String) -> [String:Any] {
                ["rpid_str":id,"member":["uname":"本地样本"],"content":["message":body]]
            }
            if let root {
                guard root == "71" else { throw Failure("楼层不符") }
                return VideoCommentBatch(items:[Remark(Wire(sample("72","楼中楼正文")))!],next:nil)
            }
            if sort != 1 { return VideoCommentBatch(items:[Remark(Wire(sample("90","最新一条")))!],next:nil) }
            var row = sample("71","精选评论")
            row["rcount"] = 5
            row["replies"] = [sample("72","服务端精选回复")]
            return VideoCommentBatch(items:[Remark(Wire(row))!],next:nil)
        }
        #endif
        if subject.type == 1,let scope {
            let read = try MobileCommentPolicy.Read(subject:subject,root:root,sort:sort,scope:scope,
                version:playbackRevision,privacy:UserDefaults.standard.bool(forKey:"privateMode"))
            return try await mobileComments(read,cursor:cursor,expected:expectedCount,followGoods:followGoods,locations:locations)
        }
        guard cursor["route"] == nil else { throw Failure("评论入口已变化，请重新加载") }
        let data = try await request(root == nil ? .getReplyListLegacy : .getReplyReply, params)
        let raw = data["replies"].list
        let pinned:[Wire]
        if page == 1,root == nil {
            let top = data["top"]
            pinned = [data["upper"]["top"],top["upper"]] +
                (subject.type == 1 ? [top["admin"],top["vote"]] + data["top_replies"].list : [])
        } else { pinned = [] }
        let rows = (pinned + raw).compactMap(Remark.init)
        let total = VideoCommentPolicy.total(data,thread:root != nil)
        let declared = data["page"]["count"].actionCount.intValue ?? 0
        let more:Bool
        if root != nil,subject.type == 1 {
            let size = data["page"]["size"].actionCount.intValue ?? 20
            let count = max(knownChildren,total ?? 0)
            more = VideoCommentPolicy.moreChildren(page:page,size:size > 0 ? size : 20,
                received:raw.count,loaded:loaded+rows.count,total:count,ended:data["cursor"]["is_end"].yes)
        } else {
            more = !raw.isEmpty && (declared > 0 ? page <= (declared-1)/20 : raw.count >= 20)
        }
        let next = more && page > 0 && page < Int.max ? ["pn":String(page+1)] : nil
        return VideoCommentBatch(items:rows,next:next,total:total,
            header:subject.type == 1 && page == 1 ? VideoCommentHeaderPolicy(data) : nil)
    }
    func timeline(_ source: TimelineKind, cursor: [String:String], videos: Bool, sortBy: Int = 0) async throws -> Batch<Update> {
        var params = ["offset":cursor["offset"] ?? "","features":Pai.features,"timezone_offset":"-480","platform":"web"]
        let data: Wire
        switch source {
        case .subscriptions:
            params["type"] = videos ? "video" : "all"
            params["web_location"] = "333.1365"
            data = try await request(.getDynamicFeed, params)
        case .user(let id):
            params["host_mid"] = String(id)
            params["web_location"] = "333.999"
            data = try await request(.getUserDynamicFeed, params)
        case .topic(let id):
            params["topic_id"] = String(id)
            params["source"] = "Web"; params["sort_by"] = String(sortBy); params["page_size"] = "20"
            data = try await request(.getTopicFeed, params)["topic_card_list"]
        }
        let entries = data["items"].list.compactMap { item in
            Update(item["dynamic_card_item"].exists ? item["dynamic_card_item"] : item)
        }.filter { !videos || $0.video != nil }
        let offset = data["offset"].text
        let more = !offset.isEmpty && (!data["has_more"].exists || data["has_more"].yes)
        return Batch(items: entries, next: more ? ["offset":offset] : nil)
    }
    func topicInfo(topicID:Int) async throws -> TopicInfo? {
        let data = try await request(.getTopicDetail, ["topic_id":String(topicID),"source":"Web","web_location":"333.1036"])
        return TopicInfo.read(data)
    }
    func topicSorts(topicID:Int) async throws -> [TopicSortOption] {
        let data = try await request(.getTopicFeed, ["topic_id":String(topicID),"source":"Web",
                                                     "sort_by":"0","page_size":"1"])
        return TopicSortOption.list(data)
    }
    func dynamic(_ id: String) async throws -> Update {
        let params = ["id":id,"features":Pai.detailFeatures,"timezone_offset":"-480","gaia_source":"Athena","web_location":"333.1330"]
        if let item = try? await Update(request(.getDynamicDetail, params)["item"]) { return item }
        try Task.checkCancellation()
        let data = try await request(.getDynamicDetailFallback, params)
        guard let item = Update(data["item"]) else { throw Failure("动态内容不可用") }
        return item
    }
    func publish(_ content:String,user:Int,repost:String?,closed:Bool,title:String = "",photos:[DraftPhoto] = []) async throws {
        guard title.trimmed.count <= 20,repost == nil || photos.isEmpty else { throw Failure("请检查动态内容") }
        let pictures = try await upload(photos,for:.dynamic,user:user)
        try Task.checkCancellation()
        let json = try PostBody.build(content,user:user,repost:repost,closed:closed,title:title,pictures:pictures)
        let params = ["platform":"web","x-bili-device-req-json":#"{"platform":"web","device":"pc"}"#,
                      "x-bili-web-req-json": repost == nil ? #"{"spm_id":"333.999"}"# : #"{"spm_id":"333.1330"}"#]
        _ = try await sendJSON(repost == nil ? .createFeedDynamic : .repostDynamic, params: params, json: json, user: user)
    }
    func togglePost(_ id: String, liked: Bool, user: Int) async throws {
        let body: [String:Any] = ["dyn_id_str":id,"up": liked ? 2 : 1,"spmid":"333.1369.0.0","from_spmid":"333.999.0.0"]
        _ = try await sendJSON(.likeDynamic, params: [:], json: JSONSerialization.data(withJSONObject: body), user: user)
    }
}
