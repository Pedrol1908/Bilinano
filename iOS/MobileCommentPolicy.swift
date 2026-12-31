// GPL-3.0 · MobileCommentPagination, CommentReadAccessPolicy,
// CommentFirstPageRecovery and CommentReadRouteMemo.
import Foundation

enum MobileCommentPolicy {
    enum Route:String { case grpc,main,legacy }
    static func restRoute(_ data:Wire,requested:Route) -> Route {
        let page = data["page"],cursor = data["cursor"]
        if page["num"].int > 0 || page["size"].int > 0 { return .legacy }
        if page["count"].int > 0,cursor["all_count"].int == 0,cursor["next"].int == 0,
           !cursor["is_end"].yes,!cursor["pagination_reply"].exists { return .legacy }
        if cursor["pagination_reply"].exists || cursor["next"].int > 0 || cursor["all_count"].int > 0 { return .main }
        return requested
    }
    static func canFallback(_ error:Error) -> Bool {
        if error is CancellationError { return false }
        if let failure = error as? Failure { return [0,404,500,502,503,504].contains(failure.code) }
        guard let transport = error as? URLError else { return false }
        switch transport.code {
        case .timedOut,.cannotFindHost,.cannotConnectToHost,.networkConnectionLost,.badServerResponse,
             .cannotParseResponse,.cannotDecodeContentData,.dnsLookupFailed:return true
        default:return false
        }
    }
    static func unexpected(_ batch:VideoCommentBatch,expected:Int) -> Bool {
        guard batch.items.isEmpty,max(expected,batch.total ?? 0) > 0 else { return false }
        guard let header = batch.header else { return true }
        return !header.disabled && header.notice.isEmpty && header.empty.isEmpty && header.card == nil
    }
    struct Memo {
        private var failure:(version:Int,time:Double)?
        mutating func failed(_ version:Int,at time:Double) { failure = (version,time) }
        mutating func succeeded() { failure = nil }
        mutating func skip(_ version:Int,at time:Double) -> Bool {
            guard let failure,failure.version == version,time >= failure.time,time-failure.time < 300
            else { self.failure = nil; return false }
            return true
        }
    }

    struct Read:Sendable {
        let oid:Int
        let root:Int?
        let sort:Int
        let scope:HistoryScope
        let version:Int
        let privacy:Bool
        var mode:Int { sort == 0 ? 2 : 3 }
        var identity:[String:String] {
            ["oid":String(oid),"root":String(root ?? 0),"sort":String(sort),
             "session":scope.session.uuidString,"version":String(version),"privacy":privacy ? "1" : "0",
             "primary":String(scope.primary),"history":String(scope.history)]
        }
        init(subject:Subject,root:String?,sort:Int,scope:HistoryScope,version:Int,privacy:Bool) throws {
            guard subject.type == 1,let oid = Int(subject.id),oid > 0,
                  VideoCommentPolicy.supports(sort,thread:root != nil) else { throw Failure("评论主题或排序无效") }
            if let root {
                guard let id = Int(root),id > 0 else { throw Failure("当前楼层无效") }
                self.root = id
            } else { self.root = nil }
            self.oid = oid
            self.sort = sort
            self.scope = scope
            self.version = version
            self.privacy = privacy
        }
        func position(_ fields:[String:String]) throws -> Position? {
            guard !fields.isEmpty else { return nil }
            guard identity.allSatisfy({ fields[$0.key] == $0.value }),
                  let route = Route(rawValue:fields["route"] ?? ""),
                  let page = Int(fields["pn"] ?? ""),page > 1,page < Int.max,
                  root == nil || route == .grpc,sort != 2 || route == .legacy else {
                throw Failure("评论区或排序已变化，请刷新")
            }
            let token = try Position(route:route,page:page,offset:fields["offset"],next:fields["next"])
            guard token.fields(self) == fields else { throw Failure("分页信息无效，请刷新") }
            return token
        }
        func mainFields(_ previous:Position?) throws -> [String:String] {
            guard root == nil,sort != 2,previous == nil || previous?.route == .main else {
                throw Failure("评论分页接口发生变化，请刷新")
            }
            var fields = ["oid":String(oid),"type":"1","ps":"20","mode":String(mode),
                          "plat":"1","web_location":"1315875"]
            if let previous,previous.offset == nil {
                guard let next = previous.next else { throw Failure("评论缺少后续游标") }
                fields["next"] = next
            } else {
                let data = try JSONSerialization.data(withJSONObject:["offset":previous?.offset ?? ""],
                                                      options:[.withoutEscapingSlashes])
                fields["pagination_str"] = String(decoding:data,as:UTF8.self)
            }
            return fields
        }
        func legacyFields(_ previous:Position?) throws -> [String:String] {
            guard root == nil,previous == nil || previous?.route == .legacy else {
                throw Failure("评论分页接口发生变化，请刷新")
            }
            return ["oid":String(oid),"type":"1","ps":"20","pn":String(previous?.page ?? 1),"sort":String(sort)]
        }
    }
    // A routed first page is valid for exactly the subject, sort and
    // account that produced it. Continuations always use the server token.
    struct ThreadStart {
        let read:Read
        let batch:VideoCommentBatch
        func matches(subject:Subject,root:String?,scope:HistoryScope,sort:Int,privacy:Bool) -> Bool {
            guard let floor = read.root else { return false }
            return subject.type == 1 && subject.id == String(read.oid) && root == String(floor) &&
                read.scope == scope && read.sort == sort && read.privacy == privacy
        }
    }
    struct Position:Equatable {
        let route:Route
        let page:Int
        let offset,next:String?
        init(route:Route,page:Int,offset:String? = nil,next:String? = nil) throws {
            let failure = Failure("评论分页信息不完整，请重试或刷新")
            guard page > 1,page < Int.max else { throw failure }
            if let offset {
                guard !offset.trimmed.isEmpty,offset.utf8.count <= 8192 else { throw failure }
            }
            if let next {
                guard let value = Int(next),value > 0,String(value) == next else { throw failure }
            }
            switch route {
            case .grpc:guard offset != nil,next == nil else { throw failure }
            case .main:guard (offset != nil) != (next != nil) else { throw failure }
            case .legacy:guard offset == nil,next == nil else { throw failure }
            }
            self.route = route
            self.page = page
            self.offset = offset
            self.next = next
        }
        func fields(_ read:Read) -> [String:String] {
            var output = read.identity
            output["route"] = route.rawValue
            output["pn"] = String(page)
            output["offset"] = offset
            output["next"] = next
            return output
        }
    }
    struct Page {
        let rows:[Remark]
        let header:VideoCommentHeaderPolicy
        let count:Int?
        let rawCount:Int
        var visible:Bool {
            !rows.isEmpty || header.disabled || !header.notice.isEmpty || !header.empty.isEmpty || header.card != nil
        }
        init(_ data:Wire,read:Read,first:Bool) throws {
            guard data.valueMap != nil else { throw Failure("评论响应缺少数据") }
            header = VideoCommentHeaderPolicy(data)
            count = VideoCommentPolicy.total(data,thread:read.root != nil)
            let replies = data["replies"].list
            rawCount = replies.count
            var all:[Wire] = []
            if first,read.root == nil {
                let top = data["top"]
                all = [data["upper"]["top"],top["upper"],top["admin"],top["vote"]]
                all.append(contentsOf:data["top_replies"].list)
                if read.sort == 1 { all.append(contentsOf:data["hots"].list) }
            }
            all.append(contentsOf:replies)
            var seen = Set<String>()
            var items:[Remark] = []
            for raw in all {
                if raw["type"].exists,!["0","1"].contains(raw["type"].text) { continue }
                let topic = raw.first("oid_str","oid")
                guard topic.isEmpty || topic == "0" || Int(topic) == read.oid else { continue }
                guard let row = Remark(raw,showUpFlag:data["config"]["show_up_flag"].yes),row.canReply else { continue }
                guard let root = Int(row.threadRoot.or("0")),root >= 0 else { continue }
                if let floor = read.root {
                    guard root == 0 || root == floor,Int(row.id) != floor else { continue }
                } else if root != 0 && root != Int(row.id) { continue }
                if seen.insert(row.id).inserted { items.append(row) }
            }
            rows = items
        }
        func needsFallback(sort:Int) -> Bool { !visible && (sort == 1 || (count ?? 0) > 0) }
        func batch(_ data:Wire,read:Read,route:Route,previous:Position?) throws -> VideoCommentBatch {
            guard previous == nil || previous?.route == route else { throw Failure("评论分页接口发生变化，请刷新") }
            let page = previous?.page ?? 1
            let cursor = data["cursor"],serverPage = data["page"]
            let finished = cursor["is_end"].yes || (rows.isEmpty && header.disabled)
            let value = cursor["pagination_reply"]["next_offset"].text
            let offset = value.trimmed.isEmpty ? nil : value
            let next = cursor["next"].actionCount.intValue ?? 0
            let after:Position?
            switch route {
            case .grpc:
                // A disabled section, empty-state notice or vote can be the
                // entire response. Preserve those controls even without a cursor.
                let controlsOnly = read.root == nil && page == 1 && rows.isEmpty && visible && offset == nil
                after = finished || controlsOnly ? nil : try Position(route:route,page:page+1,offset:offset)
            case .main:
                let blank = page == 1 && rows.isEmpty && (visible || (count ?? 0) == 0) && offset == nil && next == 0
                if finished || blank { after = nil }
                else {
                    after = try Position(route:route,page:page+1,offset:offset,
                                         next:offset == nil && next > 0 ? String(next) : nil)
                }
            case .legacy:
                let size = max(1,serverPage["size"].actionCount.intValue.flatMap { $0 > 0 ? $0 : nil } ?? 20)
                let declared = serverPage["count"].actionCount.intValue ?? 0
                let reportedPage = serverPage["num"].int
                guard reportedPage <= 0 || reportedPage == page else { throw Failure("评论页码没有前进，请刷新") }
                let more = !finished && (declared > 0 ? page <= (declared-1)/size : rawCount > 0)
                after = more ? try Position(route:route,page:page+1) : nil
            }
            if let previous,let after,route != .legacy,after.offset == previous.offset,after.next == previous.next {
                throw Failure("评论分页游标未前进，请重试或刷新")
            }
            let firstRecent = page == 1 && read.root == nil && read.sort == 0
            let ids = firstRecent ? Set(data["replies"].list.map { $0.first("rpid_str","rpid") }) : nil
            return VideoCommentBatch(items:rows,next:after?.fields(read),total:count,
                                     header:page == 1 ? header : nil,replyIDs:ids)
        }
    }
}
