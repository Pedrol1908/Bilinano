// GPL-3.0 · CommentSearchLoader, CommentSearchWorkGate, CommentSearchSheet and ReplyComponents.
import Foundation

struct VideoCommentSearchPolicy {
    enum Scope:String,CaseIterable { case all = "全部评论", creator = "只看 UP 主", charged = "充电评论" }
    enum Sort:String,CaseIterable { case likes = "最热", recent = "最新" }
    struct Match:Identifiable {
        let root:Remark
        let row:Remark
        var id:String { row.id }
        var child:Remark? { root.id == row.id ? nil : row }
    }
    // CommentSearchSheet uses stable keys; SubReplyDetailComponents saves
    // the reader's location before opening the next level. The order can
    // change after a deletion, rule edit or a newly fetched search page.
    struct Query:Equatable {
        let subject:Subject
        let session:HistoryScope
        let text:String
        let range:Scope
        let order:Sort
    }
    struct Reading {
        let id = UUID()
        private struct Row:Hashable {
            let root,id:String
            init(_ hit:Match) { root = hit.root.id; id = hit.id }
        }
        private let query:Query
        private let order:[Row]
        private let index:Int
        init?(_ query:Query,hits:[Match],visible:Set<String>,selected:String?) {
            guard !query.text.trimmed.isEmpty,
                  let index = hits.firstIndex(where:{ visible.contains($0.id) }) ??
                    hits.firstIndex(where:{ $0.id == selected }) else { return nil }
            self.query = query
            order = hits.map(Row.init)
            self.index = index
        }
        func destination(_ current:Query,hits:[Match],visible:Set<String>) -> String? {
            guard current == query,!hits.isEmpty else { return nil }
            let live = Set(hits.map(Row.init))
            // Prefer the next surviving old neighbour, then the previous
            // one. New rows at the same numerical index are unrelated.
            for distance in 0..<order.count {
                for i in [index+distance,index-distance] where order.indices.contains(i) && live.contains(order[i]) {
                    let id = order[i].id
                    return visible.contains(id) ? nil : id
                }
            }
            return nil
        }
    }
    struct Request:Equatable {
        let root:String?
        let page:Int
        var cursor:[String:String] = [:]
        var loadingRoot:Bool { root == nil }
    }
    enum End:Equatable { case finished, budget, stalled, incomplete }
    private(set) var next:Request? = .init(root:nil,page:1)
    private(set) var end:End?
    private(set) var count = 0
    private(set) var total = 0
    private(set) var requests = 0
    private var incomplete = false
    private var order:[String] = []
    private var roots:[String:Remark] = [:]
    private var ids:[String:[String]] = [:]
    private var children:[String:Remark] = [:]
    private var parents:[String:String] = [:]
    private var floors:[String] = []
    private var index = 0
    private var lastIDs:[String] = []
    private var remoteRoots = Set<String>()
    private var trail = VideoCommentPolicy.PageTrail()
    private let limit:Int
    private let subject:Subject?
    init(seed:[Remark],limit:Int = 300,subject:Subject? = nil) {
        self.subject = subject
        self.limit = max(1,min(300,limit))
        for row in seed { add(row,root:nil) }
    }
    private func belongs(_ row:Remark,root:String?) -> Bool {
        guard row.canReply,!row.content.invisible else { return false }
        let raw = row.content
        if let subject {
            guard raw.replyType == 0 || raw.replyType == subject.type,
                  raw.objectID.isEmpty || raw.objectID == "0" || raw.objectID == subject.id else { return false }
        }
        // An inline preview sometimes omits root. Bind the inferred parent
        // once and never let a later page move this id into another floor.
        if let root {
            return row.id != root && roots[root] != nil && roots[row.id] == nil &&
                (parents[row.id] == nil || parents[row.id] == root) &&
                (row.threadRoot.isEmpty || row.threadRoot == "0" || row.threadRoot == root) &&
                (raw.rootID.isEmpty || raw.rootID == root)
        }
        return parents[row.id] == nil && (raw.rootID.isEmpty || raw.rootID == row.id) &&
            (row.threadRoot.isEmpty || row.threadRoot == "0" || row.threadRoot == row.id)
    }
    @discardableResult
    private mutating func add(_ row:Remark,root:String?) -> Bool {
        guard belongs(row,root:root) else { return false }
        if let root {
            if children[row.id] == nil {
                parents[row.id] = root
                ids[root,default:[]].append(row.id)
                count += 1
            }
            children[row.id] = row
        } else {
            if roots[row.id] == nil { order.append(row.id); count += 1 }
            roots[row.id] = row
            for child in row.searchChildren { add(child,root:row.id) }
        }
        return true
    }
    private mutating func stop(_ reason:End) {
        next = nil
        end = reason
    }
    private mutating func advance() {
        trail = .init()
        lastIDs = []
        if index < floors.count { next = Request(root:floors[index],page:1) }
        else { stop(incomplete || total > count ? .incomplete : .finished) }
    }
    @discardableResult
    mutating func skipRemovedFloors(_ confirmed:CommentWritePolicy,completed:Request? = nil) -> Bool {
        guard subject == nil || subject == confirmed.subject else { return false }
        // If a floor disappeared in flight, discard its rows and continuation
        // before PageTrail sees them. A completed fetch still used a request.
        if let completed {
            guard completed == next,let root = completed.root,confirmed.deleted(root) else { return false }
            requests += 1
        }
        var skipped = false
        while let root = next?.root,confirmed.deleted(root) {
            index += 1
            advance()
            skipped = true
        }
        if skipped,next != nil,requests >= limit { stop(.budget) }
        return skipped
    }
    mutating func accept(_ data:Wire,for request:Request) {
        guard request == next else { return }
        requests += 1
        let raw = data["replies"].list
        let pagination = data["page"]
        let size = max(1,pagination["size"].actionCount.intValue ?? 20)
        let declared = pagination["count"].actionCount.intValue
        let ended = data["cursor"]["is_end"].yes
        let pageIDs = raw.map { $0.first("rpid_str","rpid") }
        if !pageIDs.isEmpty && pageIDs == lastIDs { stop(.stalled); return }
        lastIDs = pageIDs
        if request.loadingRoot {
            total = max(total,VideoCommentPolicy.total(data,thread:false) ?? 0)
            if request.page == 1 {
                let top = data["top"]
                let pinned = [top["upper"],top["admin"],top["vote"],data["upper"]["top"]]
                for value in pinned + data["top_replies"].list + data["hots"].list {
                    if let row = Remark(value,showUpFlag:data["config"]["show_up_flag"].yes) { add(row,root:nil) }
                }
            }
        }
        for value in raw {
            guard let row = Remark(value,showUpFlag:data["config"]["show_up_flag"].yes) else { incomplete = true; continue }
            guard add(row,root:request.root) else { incomplete = true; continue }
            if request.loadingRoot { remoteRoots.insert(row.id) }
        }
        let more:Bool
        if let root = request.root {
            let loaded = ids[root]?.count ?? 0
            let known = max(roots[root]?.replies ?? 0,declared ?? 0)
            more = !ended && VideoCommentPolicy.moreChildren(page:request.page,size:size,received:raw.count,
                                                             loaded:loaded,total:known,ended:ended)
            if !more && loaded < known { incomplete = true }
        } else {
            let expected = declared ?? 0
            more = !ended && !raw.isEmpty && (expected > 0 ? request.page <= (expected-1)/size : raw.count >= size)
            if !more && remoteRoots.count < expected { incomplete = true }
        }
        if more { next = .init(root:request.root,page:request.page+1) }
        else if request.loadingRoot {
            floors = order.filter { (roots[$0]?.replies ?? 0) > 0 || !(ids[$0] ?? []).isEmpty }
            advance()
        } else {
            index += 1
            advance()
        }
        if next != nil,requests >= limit { stop(.budget) }
    }
    // Account-validated service pages already carry the source-specific
    // cursor. The number of returned rows must never synthesize another one.
    mutating func accept(_ data:VideoCommentBatch,for request:Request) {
        guard request == next else { return }
        requests += 1
        if request.loadingRoot { total = max(total,data.total ?? 0) }
        let before = count
        for row in data.items {
            guard add(row,root:request.root) else { incomplete = true; continue }
            if request.loadingRoot { remoteRoots.insert(row.id) }
        }
        let step = trail.advance(from:request.cursor,to:data.next,grew:count > before,requests:requests)
        if step == .stalled {
            stop(.stalled)
            return
        }
        if let fields = data.next {
            guard let number = Int(fields["pn"] ?? ""),number > request.page,
                  request.cursor.isEmpty || fields["route"] == request.cursor["route"] else {
                stop(.stalled)
                return
            }
            next = Request(root:request.root,page:number,cursor:fields)
        } else if request.loadingRoot {
            floors = order.filter { (roots[$0]?.replies ?? 0) > 0 || !(ids[$0] ?? []).isEmpty }
            advance()
        } else if let root = request.root {
            if (ids[root]?.count ?? 0) < max(roots[root]?.replies ?? 0,data.total ?? 0) { incomplete = true }
            index += 1
            advance()
        }
        if next != nil,requests >= limit { stop(.budget) }
    }
    // Score every accepted reply in its own thread before applying query,
    // scope or sort. A narrower search cannot remove identifying evidence.
    var detectionRows:[CommentContent] {
        detectionRows(confirmed:nil)
    }
    func detectionRows(confirmed:CommentWritePolicy?) -> [CommentContent] {
        var rows = [CommentContent]()
        rows.reserveCapacity(count)
        for id in order {
            guard let root = roots[id],confirmed?.deleted(id) != true else { continue }
            rows.append(root.content)
            for child in ids[id] ?? [] where confirmed?.deleted(child) != true {
                if let row = children[child] { rows.append(row.content.enclosing(id)) }
            }
        }
        return rows
    }
    // CommentSearchSheet builds its search pool *after* excluding folded
    // floors. A folded root removes all descendants, even a creator reply.
    private func searchable(_ row:Remark,under root:String?,filter:LocalCommentFilter,
                            confirmed:CommentWritePolicy?) -> Bool {
        let content = row.content.enclosing(root)
        return confirmed?.deleted(row.id) != true && filter.classified(content) &&
            !filter.blocks(content) && filter.projection?.decision(content).label == nil
    }
    func available(_ hit:Match,filter:LocalCommentFilter,confirmed:CommentWritePolicy?,
                   retainingFloor:Bool = false) -> Bool {
        if let subject,let confirmed,subject != confirmed.subject { return false }
        guard let root = roots[hit.root.id],root.content == hit.root.content,
              searchable(root,under:nil,filter:filter,confirmed:confirmed) else { return false }
        guard let child = hit.child else { return hit.row.content == root.content }
        guard parents[child.id] == root.id,children[child.id]?.content == child.content else { return false }
        // This exception belongs only to an already open detail. Deleted
        // children can never appear in results or start a new navigation.
        if retainingFloor,confirmed?.deleted(child.id) == true { return true }
        return searchable(child,under:root.id,filter:filter,confirmed:confirmed)
    }
    func results(_ query:String,scope:Scope,sort:Sort,mid:Int,filter:LocalCommentFilter,
                 confirmed:CommentWritePolicy? = nil) -> [Match] {
        let key = query.trimmed
        guard !key.isEmpty else { return [] }
        var found:[Match] = []
        func include(_ row:Remark,under root:Remark) {
            if scope == .creator && (mid <= 0 || row.mid != mid) { return }
            if scope == .charged && !row.charged { return }
            if row.name.range(of:key,options:.caseInsensitive) != nil ||
               row.text.range(of:key,options:.caseInsensitive) != nil {
                found.append(Match(root:root,row:row))
            }
        }
        for id in order {
            guard let original = roots[id],searchable(original,under:nil,filter:filter,confirmed:confirmed) else { continue }
            let root = confirmed?.reaction(original) ?? original
            include(root,under:root)
            for child in ids[id] ?? [] {
                if let row = children[child],searchable(row,under:id,filter:filter,confirmed:confirmed) {
                    include(confirmed?.reaction(row) ?? row,under:root)
                }
            }
        }
        return found.sorted {
            sort == .likes ? $0.row.likes > $1.row.likes : $0.row.createdAt > $1.row.createdAt
        }
    }
}

extension Service {
    func searchCommentPage(_ subject:Subject,scope:HistoryScope,
                           request:VideoCommentSearchPolicy.Request) async throws -> VideoCommentBatch {
        guard subject.type == 1,(Int(subject.id) ?? 0) > 0,!UserDefaults.standard.bool(forKey:"privateMode")
        else { throw CancellationError() }
        guard request.page > 0,request.page == 1 ? request.cursor.isEmpty :
                request.cursor["pn"] == String(request.page) else { throw Failure("搜索分页缺失，请重新打开搜索") }
        // Keep preview rows available for local classification and account
        // each fetched page against the search budget, even if it is empty.
        let output = try await commentPage(subject,root:request.root,sort:0,cursor:request.cursor,
                                           scope:scope,followGoods:false,locations:false)
        guard !Task.isCancelled,!UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        return output
    }
}
