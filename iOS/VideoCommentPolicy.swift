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
    // VideoCommentViewModel.pendingDeletes and applyDeletedSubComment.
    // A delete belongs to the video session even when the originating
    // dialog or sort has disappeared by the time the server answers.
    struct Removals {
        struct Ticket:Equatable {
            let stamp = UUID()
            let subject:Subject
            let scope:HistoryScope
            let id:String
            let root:String?
            // Apply a confirmed result to another live presentation of the
            // same comment subject. The recipient supplies its own latest
            // parent, so an old reply count cannot overwrite a newer send.
            func apply(under parent:Remark?,writes:inout CommentWritePolicy) -> Int? {
                guard subject.type == 1,writes.matches(subject,scope),parent?.id == root else { return nil }
                if let parent {
                    guard ["","0",subject.id].contains(parent.content.objectID),
                          parent.content.replyType == 0 || parent.content.replyType == subject.type else { return nil }
                }
                return writes.record(.removed(id),under:parent)
            }
        }
        private var pending = [String:Ticket]()
        func contains(_ id:String) -> Bool { pending[id] != nil }
        mutating func begin(_ row:Remark,under parent:Remark?,writes:CommentWritePolicy) -> Ticket? {
            let subject = writes.subject
            guard subject.type == 1,row.canReply,!writes.deleted(row.id),!contains(row.id),
                  row.content.replyType == 0 || row.content.replyType == subject.type,
                  ["","0",subject.id].contains(row.content.objectID) else { return nil }
            if let parent {
                guard parent.canReply,!writes.deleted(parent.id),parent.id != row.id,
                      ["","0",subject.id].contains(parent.content.objectID),
                      ["","0",parent.id].contains(row.threadRoot) else { return nil }
            } else if !["","0",row.id].contains(row.threadRoot) { return nil }
            let ticket = Ticket(subject:subject,scope:writes.scope,id:row.id,root:parent?.id)
            pending[row.id] = ticket
            return ticket
        }
        mutating func end(_ ticket:Ticket) {
            if pending[ticket.id] == ticket { pending[ticket.id] = nil }
        }
        mutating func confirm(_ ticket:Ticket,under parent:Remark?,writes:inout CommentWritePolicy) -> Int? {
            guard pending[ticket.id] == ticket,writes.matches(ticket.subject,ticket.scope),
                  parent?.id == ticket.root else { return nil }
            end(ticket)
            return ticket.apply(under:parent,writes:&writes)
        }
    }
    // SubReplyDetailComponents: an entry request is consumed once. Unlike
    // a reading position it must not replay on refresh, resort or return.
    struct Entry {
        struct Key:Hashable {
            let subject:Subject
            let scope:HistoryScope
            let root,id:String
            init?(subject:Subject,scope:HistoryScope,root:Remark,target:Remark) {
                guard subject.type == 1,(Int(subject.id) ?? 0) > 0,root.canReply,target.canReply,
                      root.id != target.id,!target.content.invisible,!root.content.invisible,
                      root.threadRoot.isEmpty || root.threadRoot == "0" || root.threadRoot == root.id,
                      root.content.replyType == 0 || root.content.replyType == subject.type,
                      target.content.replyType == 0 || target.content.replyType == subject.type,
                      root.content.objectID.isEmpty || root.content.objectID == "0" || root.content.objectID == subject.id,
                      target.threadRoot.isEmpty || target.threadRoot == "0" || target.threadRoot == root.id,
                      target.content.objectID.isEmpty || target.content.objectID == "0" ||
                        target.content.objectID == subject.id else { return nil }
                self.subject = subject
                self.scope = scope
                self.root = root.id
                id = target.id
            }
        }
        enum State:Equatable { case idle,searching,ready,paused,missing,retained,consumed }
        // One navigation intent may span several server pages. A drag or a
        // new explicit intent must invalidate both in-flight pages and the
        // pending post-layout jump, even within the very same floor.
        struct Run:Equatable {
            let key:Key
            let sort:Int
            let motion:UInt
            let resumed:Bool
            private let token = UUID()
            init(_ key:Key,sort:Int,motion:UInt,resumed:Bool) {
                self.key = key
                self.sort = sort
                self.motion = motion
                self.resumed = resumed
            }
        }
        private(set) var key:Key?
        private(set) var state = State.idle
        private(set) var run:Run?
        var continuation:Run? { run?.resumed == true ? run : nil }
        var canResume:Bool { state == .paused || state == .retained }
        func accepts(_ candidate:Run,motion:UInt) -> Bool {
            run == candidate && candidate.motion == motion && (state == .searching || state == .ready)
        }
        private var sort = 0
        private var seen = Set<[String:String]>()
        private var remaining = 0
        mutating func enter(_ requested:Key?,sort:Int,motion:UInt = 0) {
            guard requested != key else {
                if self.sort != sort { cancel() }
                return
            }
            self = Self()
            guard let requested else { return }
            key = requested
            self.sort = sort
            run = Run(requested,sort:sort,motion:motion,resumed:false)
            state = .searching
            remaining = PageTrail.pageBudget - 1
        }
        func matches(_ requested:Key,sort:Int) -> Bool {
            key == requested && self.sort == sort && state != .consumed
        }
        // Bound automatic pagination per user action. A long floor can
        // continue from the last accepted server cursor without restarting.
        mutating func more(_ requested:Key,sort:Int,found:Bool,cursor:[String:String]?) -> Bool {
            guard matches(requested,sort:sort),state == .searching else { return false }
            if found { state = .ready; return false }
            guard let cursor,!cursor.isEmpty,!seen.contains(cursor) else { run = nil; state = .missing; return false }
            guard remaining > 0 else { run = nil; state = .paused; return false }
            seen.insert(cursor)
            remaining -= 1
            return true
        }
        mutating func resume(_ requested:Key,sort:Int,motion:UInt = 0) -> Bool {
            guard matches(requested,sort:sort),canResume else { return false }
            run = Run(requested,sort:sort,motion:motion,resumed:true)
            remaining = PageTrail.pageBudget
            state = .searching
            return true
        }
        mutating func consume(_ requested:Key,sort:Int,visible:Bool) -> Bool {
            guard matches(requested,sort:sort),state == .ready else { return false }
            cancel()
            return visible
        }
        mutating func cancel() {
            guard key != nil else { return }
            run = nil
            seen.removeAll()
            state = .consumed
        }
        mutating func interrupt() {
            // Keep the verified excerpt under the user's finger. A tap or
            // drag stops navigation without removing that view mid-action.
            if state == .searching || state == .paused || state == .ready {
                run = nil
                seen.removeAll()
                state = .retained
            }
        }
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
