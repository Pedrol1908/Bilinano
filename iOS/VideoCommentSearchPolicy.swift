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
    struct Request:Equatable {
        let root:String?
        let page:Int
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
        lastIDs = []
        if index < floors.count { next = Request(root:floors[index],page:1) }
        else { stop(incomplete || total > count ? .incomplete : .finished) }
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
    func results(_ query:String,scope:Scope,sort:Sort,mid:Int,filter:LocalCommentFilter) -> [Match] {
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
            guard let root = roots[id],!filter.blocks(root.content) else { continue }
            include(root,under:root)
            for child in ids[id] ?? [] {
                if let row = children[child],!filter.blocks(row.content) { include(row,under:root) }
            }
        }
        return found.sorted {
            sort == .likes ? $0.row.likes > $1.row.likes : $0.row.createdAt > $1.row.createdAt
        }
    }
}

extension Service {
    func searchCommentPage(_ subject:Subject,scope:HistoryScope,request:VideoCommentSearchPolicy.Request) async throws -> Wire {
        guard subject.type == 1,(Int(subject.id) ?? 0) > 0,!UserDefaults.standard.bool(forKey:"privateMode")
        else { throw CancellationError() }
        var fields = subject.fields
        fields["root"] = request.root
        fields["pn"] = String(request.page)
        fields["ps"] = "20"
        fields["sort"] = "0"
        return try await scopedRequest(request.loadingRoot ? .getReplyListLegacy : .getReplyReply,fields,scope:scope)
    }
}
