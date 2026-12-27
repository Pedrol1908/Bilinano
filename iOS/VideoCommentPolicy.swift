// GPL-3.0 · VideoCommentBackToTopPolicy, VideoCommentCountPolicy,
// CommentPaginationPolicy and SubReplySortPolicy (BiliPai 701).
import Foundation

enum VideoCommentPolicy {
    // Values exposed to Service.commentPage. The mobile API maps 1/0 to
    // modes 3/2, while the legacy main list also offers a reply-count sort.
    static func defaultSort(thread:Bool) -> Int { thread ? 0 : 1 }
    static func supports(_ sort:Int,thread:Bool) -> Bool {
        sort == 0 || sort == 1 || (!thread && sort == 2)
    }
    static func readBlock(_ code:Int) -> String? {
        switch code {
        case 12002:return "评论区已关闭"
        case 12061:return "评论区暂不可用"
        default:return nil
        }
    }
    struct PageTrail {
        enum Step:Equatable { case end,more,probe,stalled }
        // Keep pagination bounded even when moderation hides an entire page
        // or the server repeats pinned rows with a new continuation.
        static let pageBudget = 3
        private var visited:[[String:String]] = []
        private func identity(_ input:[String:String]) -> [String:String] {
            for key in ["offset","next","pn"] {
                if let token = input[key],!token.isEmpty {
                    return ["route":input["route"] ?? "",key:token]
                }
            }
            return input
        }
        mutating func advance(from cursor:[String:String],to next:[String:String]?,
                              grew:Bool,requests:Int) -> Step {
            guard let next,!next.isEmpty else { return .end }
            visited.append(identity(cursor))
            if visited.count > 16 { visited.removeFirst() }
            guard !visited.contains(identity(next)) else { return .stalled }
            return grew || requests >= Self.pageBudget ? .more : .probe
        }
    }
    static func backToTop(index:Int,offset:Double,scale:Double) -> Bool {
        guard offset.isFinite,offset >= 0 else { return false }
        return index >= 1 || offset >= 600/(scale.isFinite && scale > 0 ? scale : 1)
    }
    static func count(authoritative:Int?,detail:Int?,sameSubject:Bool) -> Int? {
        let source = sameSubject ? (authoritative ?? detail) : detail
        return source.map { max(0,$0) }
    }
    static func total(_ data:Wire,thread:Bool) -> Int? {
        let page = data["page"],cursor = data["cursor"],root = data["root"]
        let all = cursor["all_count"].actionCount.intValue
        let aggregate = page["acount"].actionCount.intValue
        let count = page["count"].actionCount.intValue
        if thread {
            let declared:[Int?] = [count,all,aggregate,root["count"].actionCount.intValue,root["rcount"].actionCount.intValue]
            return declared.compactMap { $0 }.max()
        }
        if let all,all > 0 { return all }
        if let aggregate,aggregate > 0 { return aggregate }
        return count ?? aggregate ?? all
    }
    // For REST, page.count may only be the window size. Sparse middle
    // pages must not cut a populated floor short. Bound empty probes by
    // the reported last page without multiplying untrusted server integers.
    static func moreChildren(page:Int,size:Int,received:Int,loaded:Int,total:Int,ended:Bool) -> Bool {
        let size = max(1,size)
        if total > 0 {
            if loaded >= total { return false }
            let last = 1+(total-1)/size
            if page < last { return true }
            return received > 0 && loaded < total
        }
        return !ended && received >= size
    }
    struct Floor:Equatable {
        let subject:Subject
        let root:String
        let scope:HistoryScope
    }
    // A sort change discards the remote cursor, not accepted replies for
    // this floor. Keep local rows separate until the server emits their ids.
    struct Sent {
        private var floor:Floor?
        private var rows:[Remark] = []
        mutating func retain(_ current:Floor?) {
            if floor != current { rows.removeAll(); floor = current }
        }
        mutating func include(_ row:Remark,for current:Floor) {
            retain(current)
            if let index = rows.firstIndex(where:{ $0.id == row.id }) { rows[index] = row }
            else { rows.append(row) }
        }
        func rows(for current:Floor?,after remote:[Remark]) -> [Remark] {
            guard current != nil,current == floor,!rows.isEmpty else { return remote }
            var seen = Set<String>()
            return (remote + rows).filter { seen.insert($0.id).inserted }
        }
        mutating func acknowledge(_ ids:Set<String>,for current:Floor?) {
            guard current == floor,!rows.isEmpty else { return }
            rows.removeAll { ids.contains($0.id) }
        }
        func pending(_ current:Floor?) -> Bool { current == floor && !rows.isEmpty }
    }
}

struct VideoCommentBatch {
    var items:[Remark]
    var next:[String:String]?
    var total:Int? = nil
    var header:VideoCommentHeaderPolicy? = nil
    // Includes only the first server page. Automatic probes for filtered
    // pages must never become a cached first-page preview.
    var fetchedPages = 1
    var batch:Batch<Remark> { Batch(items:items,next:next) }
}
