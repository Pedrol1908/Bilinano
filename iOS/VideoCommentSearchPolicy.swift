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
    private var floors:[String] = []
    private var index = 0
    private var lastIDs:[String] = []
    private var remoteRoots = Set<String>()
    private var trail = VideoCommentPolicy.PageTrail()
    private let limit:Int
    init(seed:[Remark],limit:Int = 300) {
        self.limit = max(1,min(300,limit))
        for row in seed { add(row,root:nil) }
    }
    private mutating func add(_ row:Remark,root:String?) {
        guard row.canReply else { return }
        if let root {
            guard row.id != root,roots[root] != nil,roots[row.id] == nil,
                  row.threadRoot.isEmpty || row.threadRoot == "0" || row.threadRoot == root else { return }
            if children[row.id] == nil { ids[root,default:[]].append(row.id); count += 1 }
            children[row.id] = row
        } else {
            guard row.threadRoot.isEmpty || row.threadRoot == "0" || row.threadRoot == row.id else { return }
            if roots[row.id] == nil { order.append(row.id); count += 1 }
            roots[row.id] = row
            for child in row.searchChildren { add(child,root:row.id) }
        }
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
    mutating func skipRemovedFloors(_ confirmed:CommentWritePolicy) -> Bool {
        var skipped = false
        while let root = next?.root,confirmed.deleted(root) {
            index += 1
            advance()
            skipped = true
        }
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
                    if let row = Remark(value) { add(row,root:nil) }
                }
            }
        }
        for value in raw {
            guard let row = Remark(value) else { incomplete = true; continue }
            add(row,root:request.root)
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
            add(row,root:request.root)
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
            guard let original = roots[id],confirmed?.deleted(id) != true,!filter.blocks(original.content) else { continue }
            let root = confirmed?.reaction(original) ?? original
            include(root,under:root)
            for child in ids[id] ?? [] {
                if let row = children[child],confirmed?.deleted(child) != true,!filter.blocks(row.content) {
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
