// GPL-3.0 · MessageFeedCommon, CommentThreadLocation, AicuNavigationPolicy
import Foundation

struct CommentAnchor:Hashable {
    let subject:Subject
    let root,target:Int
    var requested:Int { target > 0 ? target : root }

    init?(type:Int,oid:Int,root:Int,target:Int) {
        guard type > 0,oid > 0,root > 0 || target > 0 else { return nil }
        subject = Subject(id:String(oid),type:type)
        self.root = max(0,root)
        self.target = max(0,target)
    }
    init?(aicu:AicuEntry,category:AicuQuery.Category) {
        guard category == .replies,aicu.canOpen,let oid = aicu.source,[1,12,17].contains(aicu.type) else { return nil }
        self.init(type:aicu.type,oid:oid,root:Int(aicu.root) ?? 0,target:Int(aicu.id) ?? 0)
    }
    func fields(_ id:Int) -> [String:String] {
        var fields = subject.fields
        fields["root"] = String(id)
        return fields
    }
    // Both levels are resolved from the entry itself. A parent may be another child.
    func verify(_ data:Wire,id:Int) throws -> (entry:Remark,root:Int) {
        let reply = data["root"]
        let type = reply["type"].exists ? reply["type"].int : 1
        guard id > 0,let row = Remark(reply),row.id == String(id),
              reply.first("oid_str","oid") == subject.id,type == subject.type,!reply["invisible"].yes else {
            throw Failure("评论不可见或与当前内容不匹配")
        }
        let rootValue = reply.first("root_str","root")
        let parent = reply.first("parent_str","parent")
        guard let rootID = Int(rootValue.or("0")),rootID >= 0,
              rootID > 0 || Int(parent.or("0")) == 0,rootID != id else {
            throw Failure("回复缺少有效的根评论")
        }
        return (row,rootID == 0 ? id : rootID)
    }
}

struct LocatedReplies {
    let root:Remark?
    let highlighted:Remark?
    var first:MobileCommentPolicy.ThreadStart? = nil
}

extension Service {
    private func replyIdentity(_ anchor:CommentAnchor,read:MobileCommentPolicy.Read) async throws -> (entry:Remark,root:Int) {
        try requireCommentRead(read)
        do {
            let response = try await scopedRequest(.getReplyDetail,anchor.fields(anchor.requested),scope:read.scope)
            try requireCommentRead(read)
            return try anchor.verify(response,id:anchor.requested)
        } catch {
            try requireCommentRead(read)
            throw error
        }
    }
    // CommentThreadLocation.readLocatedSubReplyPage. Resolve a routed
    // reply once. Never pass its rpid to the ranked DetailList as a seek.
    func locateVideo(_ anchor:CommentAnchor,scope:HistoryScope,privacy:Bool,local:Remark?) async throws -> LocatedReplies {
        let subject = anchor.subject
        let requested = anchor.requested
        let sort = VideoCommentPolicy.defaultSort(thread:true)
        let start = try MobileCommentPolicy.Read(subject:subject,root:String(requested),sort:sort,scope:scope,
                                                  version:playbackRevision,privacy:privacy)
        try requireCommentRead(start)
        var resolved = requested
        var child:Remark?
        var first:Wire?
        if let local,anchor.target > 0,anchor.root > 0,anchor.root != requested,
           local.id == String(requested),local.threadRoot == String(anchor.root) {
            // A confirmed send may not yet be readable by getReplyDetail.
            resolved = anchor.root
            child = local
        } else if anchor.target > 0 {
            let reply = try await replyIdentity(anchor,read:start)
            resolved = reply.root
            if resolved != requested { child = reply.entry }
        } else {
            // Some message links supply a child as the sole root hint. A
            // normal root costs one DetailList call. An ambiguous result
            // needs the original identity, never the reply's parent id.
            var probe:Wire?
            var unavailable:Failure?
            do { probe = try await readCommentRPC(start,offset:nil,locating:true) }
            catch let failure as Failure where failure.code == 12006 { unavailable = failure }
            try requireCommentRead(start)
            if let probe,!probe["resolve_requested_reply"].yes {
                let reply = try anchor.verify(probe,id:requested)
                resolved = reply.root
                if resolved == requested { first = probe }
                else { child = reply.entry }
            } else {
                let reply = try await replyIdentity(anchor,read:start)
                resolved = reply.root
                if resolved == requested {
                    if let unavailable { throw unavailable }
                    throw Failure("回复与楼层不匹配")
                }
                child = reply.entry
            }
        }
        let read = try MobileCommentPolicy.Read(subject:subject,root:String(resolved),sort:sort,scope:scope,
                                                 version:start.version,privacy:privacy)
        try requireCommentRead(read)
        let data:Wire
        if let first { data = first }
        else {
            do { data = try await readCommentRPC(read,offset:nil) }
            catch let failure as Failure where local == nil && child != nil &&
                CommentReplyPolicy.shouldRecover(code:failure.code,offsetPresent:false,oid:read.oid,
                    type:subject.type,root:resolved,target:requested) {
                try requireCommentRead(read)
                return LocatedReplies(root:nil,highlighted:child)
            }
        }
        let floor = try anchor.verify(data,id:resolved)
        guard floor.root == resolved else { throw Failure("回复与楼层不匹配") }
        let parsed = try MobileCommentPolicy.Page(data,read:read,first:true)
        let batch = try await sortedCommentBatch(parsed,data:data,read:read,previous:nil,locations:true)
        try requireCommentRead(read)
        return LocatedReplies(root:floor.entry,highlighted:child,first:.init(read:read,batch:batch))
    }
    func locate(_ anchor:CommentAnchor,user:Int?) async throws -> LocatedReplies {
        func fetch(_ id:Int) async throws -> (entry:Remark,root:Int) {
            try Task.checkCancellation()
            let data:Wire
            if let user { data = try await owned(.getReplyDetail,anchor.fields(id),user:user) }
            else { data = try await guestComment(anchor.fields(id)) }
            return try anchor.verify(data,id:id)
        }
        let first = try await fetch(anchor.requested)
        if first.root == anchor.requested { return LocatedReplies(root:first.entry,highlighted:nil) }
        do {
            let floor = try await fetch(first.root)
            guard floor.root == first.root else { throw Failure("回复与楼层不匹配") }
            return LocatedReplies(root:floor.entry,highlighted:first.entry)
        } catch let error as Failure where CommentReplyPolicy.shouldRecover(code:error.code,offsetPresent:false,
            oid:Int(anchor.subject.id) ?? 0,type:anchor.subject.type,root:first.root,target:anchor.requested) {
            // Never permit a reply to a guessed root when only the child is accessible.
            return LocatedReplies(root:nil,highlighted:first.entry)
        }
    }
}

struct NoticeDestination:Hashable {
    let comment:CommentAnchor?
    let url:URL?
    let aid:Int?
    let bv:String?
    let second:Int?
    var canPlay:Bool { aid != nil || bv != nil }
    var videoFields:[String:String] {
        if let bv { return ["bvid":bv] }
        if let aid { return ["aid":String(aid)] }
        return [:]
    }
    init(_ item:Wire) {
        let native = item["native_uri"].text.trimmed
        let web = item["uri"].text.trimmed
        let business = item["business"].text
        let links = [native,web].compactMap { URLComponents(string:$0) }
        let allowed = links.filter { entry in
            entry.string?.biliLink != nil || entry.scheme == "bilibili" || entry.string?.hasPrefix("?") == true
        }
        func number(_ keys:[String]) -> Int {
            for source in allowed {
                for key in keys {
                    if let value = source.queryItems?.first(where:{ $0.name == key })?.value,let n = Int(value),n > 0 { return n }
                }
            }
            return 0
        }
        let marked = allowed.first { $0.queryItems?.contains(where: { value in
            value.name == "dm_progress" && (Int(value.value ?? "") ?? -1) >= 0
        }) == true }
        let stamp = marked?.queryItems?.first(where:{ $0.name == "dm_progress" })?.value.flatMap(Int.init)
        second = stamp.map { max(0,$0/1000) }
        url = marked?.string?.biliLink ?? web.biliLink ?? native.biliLink

        let video = allowed.compactMap { entry -> String? in
            let path = entry.path.split(separator:"/").map(String.init)
            if entry.scheme == "bilibili",entry.host == "video" { return path.first }
            return path.first == "video" && path.count > 1 ? path[1] : nil
        }.first
        let hint = item["business_id"].int
        var type = hint
        if type <= 0 {
            if video != nil || business.contains("视频") { type = 1 }
            else if business.contains("动态") || web.contains("t.bilibili.com") || web.contains("/opus/") || native.contains("/opus/") { type = 17 }
            else if business.contains("专栏") || web.contains("/read/") || native.contains("/read/") { type = 12 }
        }
        let oid = item["subject_id"].int
        let videoID = (video ?? "").lowercased()
        let numeric = Int(videoID.hasPrefix("av") ? String(videoID.dropFirst(2)) : videoID) ?? 0
        aid = numeric > 0 ? numeric : (type == 1 && oid > 0 ? oid : nil)
        bv = video?.range(of:"^BV[A-Za-z0-9]{10}$",options:.regularExpression) != nil ? video : nil
        guard marked == nil,!business.contains("弹幕") else { comment = nil; return }

        let path = allowed.first { $0.scheme == "bilibili" && $0.host == "comment" }?.path.split(separator:"/").map(String.init) ?? []
        let queryTarget = number(["comment_secondary_id","comment_id","reply_id","rpid","target_id","anchor","source_id"])
        if path.count == 4,path[0] == "detail",let kind = Int(path[1]),let subject = Int(path[2]),let floor = Int(path[3]) {
            comment = CommentAnchor(type:kind,oid:subject,root:floor,target:queryTarget)
            return
        }
        let root = item["root_id"].int > 0 ? item["root_id"].int : number(["comment_root_id","root_reply_id","root_id"])
        let target = [item["target_id"].int,queryTarget,item["source_id"].int].first { $0 > 0 && $0 != root } ?? 0
        comment = CommentAnchor(type:type,oid:oid,root:root,target:target)
    }
}
