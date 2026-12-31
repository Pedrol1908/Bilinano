// GPL-3.0 · VideoCommentBackToTopPolicy, VideoCommentCountPolicy,
// CommentPaginationPolicy and SubReplySortPolicy (BiliPai 701).
import Foundation

enum VideoCommentPolicy {
    // BiliPai 704 · ParticleDissolveEffect, ThanosParticlePolicy. A missing
    // row or an interrupted animation releases the original writer, never
    // another callback from the row that happened to appear afterwards.
    struct Dissolve {
        static let duration = (1.5 + 0.9) / 1.15
        static let collapse = 0.18
        static let textureLimit = 4096.0
        static func eligible(video:Bool,active:Bool,reduced:Bool,privateMode:Bool) -> Bool {
            video && active && !reduced && !privateMode
        }
        static func cell(width:Double,height:Double,scale:Double) -> Double? {
            guard width.isFinite,height.isFinite,scale.isFinite,width > 0,height > 0,scale >= 1,
                  max(width,height) * scale <= textureLimit else { return nil }
            // The shader samples square cells in points. Cap the number of
            // independently moving cells even on an expanded tablet reply.
            return max(0.4,1 / scale,sqrt(width * height / 80_000))
        }
        enum Stage { case waiting,attached,particles,collapse,skipped }
        private(set) var stage = Stage.waiting
        private(set) var dispatched = false
        mutating func attach(visible:Bool) {
            guard stage == .waiting,!dispatched else { return }
            stage = visible ? .attached : .skipped
        }
        mutating func start() {
            if stage == .attached && !dispatched { stage = .particles }
        }
        mutating func collapseRow() {
            if stage == .particles && !dispatched { stage = .collapse }
        }
        mutating func skip() {
            if !dispatched { stage = .skipped }
        }
        mutating func dispatch() -> Bool {
            guard !dispatched,stage == .collapse || stage == .skipped else { return false }
            dispatched = true
            return true
        }
    }
    // VideoContentSection.isVideoContentTabDoubleTap uses elapsed milliseconds.
    // Bind both taps to the actual pane and comment cursor. A tablet resize,
    // new sort, account change or replacement part must start another pair.
    struct TabTaps {
        struct Target:Equatable {
            let key:String
            let session:UUID
            let mode:LargeScreenDetailPolicy.Mode
            let tab:Int
            let cursor:ObjectIdentifier?
        }
        struct Request:Equatable {
            let id = UUID()
            let target:Target
        }
        private var previous:Target?
        private var at:UInt64 = 0
        private(set) var request:Request?
        mutating func retain(_ target:Target?) {
            guard let target,previous == target || request?.target == target else { self = Self(); return }
        }
        mutating func tap(_ target:Target?,selected:Int,now:UInt64) {
            guard let target,!target.key.isEmpty,now > 0,
                  (target.tab == 0 && target.mode.hasIntroTab && target.cursor == nil) ||
                  (target.tab == 1 && target.cursor != nil) else { self = Self(); return }
            let repeated = selected == target.tab && previous == target &&
                at > 0 && now >= at && now-at <= 350
            if repeated {
                request = Request(target:target)
                previous = nil
                at = 0
            } else {
                request = nil
                previous = target
                at = now
            }
        }
    }

    // Values exposed to Service.commentPage. The mobile API maps 1/0 to
    // modes 3/2, while the legacy main list also offers a reply-count sort.
    // SettingsManager.getCommentDefaultSortMode / CommentSortMode.fromApiMode.
    // The preference stores the upstream mode, never a Service cursor value.
    enum MainOrder:Int,CaseIterable {
        case hot = 3,newest = 2
        static let preference = "commentDefaultSortMode"
        init(preferred:Int) { self = Self(rawValue:preferred) ?? .hot }
        var sort:Int { self == .hot ? 1 : 0 }
        var label:String { self == .hot ? "最热" : "最新" }
        static func initial(preferred:Int,thread:Bool) -> Int {
            thread ? VideoCommentPolicy.defaultSort(thread:true) : Self(preferred:preferred).sort
        }
        static func slotWidth(glass:Bool) -> Double { glass ? 56 : 66 }
    }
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
        // Retain the continuation chain for this list, including loops longer
        // than the old 16-page window. Only the opaque cursor and route matter.
        private var visited = Set<[String:String]>()
        // An echoed pin, locally removed row or newly injected local send is
        // not a fresh result from this page. Keep service counts independent
        // of filtering, and keep the raw page for changes to local settings.
        static func grew(remote:[Remark],merged:[Remark],received:Set<String>,
                         displayed:Set<String>,blockGoods:Bool) -> Bool {
            guard !remote.isEmpty,!merged.isEmpty else { return false }
            let ids = Set(remote.map(\.id))
            return merged.contains { row in
                ids.contains(row.id) && !received.contains(row.id) && !displayed.contains(row.id) &&
                    !row.content.invisible && !(blockGoods && row.content.goods)
            }
        }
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
            visited.insert(identity(cursor))
            guard !visited.contains(identity(next)) else { return .stalled }
            return grew || requests >= Self.pageBudget ? .more : .probe
        }
    }
    // SubReplyPagingSource keeps a chain for the whole floor. The page
    // number is local metadata and cannot make a used offset fresh again.
    struct ThreadOffsets {
        private var consumed = Set<String>()
        func validate(from current:[String:String],to next:[String:String]?) throws {
            guard let next else { return }
            guard next["route"] == "grpc",let offset = next["offset"],!offset.trimmed.isEmpty,
                  offset != current["offset"],current.isEmpty || !consumed.contains(offset) else {
                throw Failure("楼层分页游标无效或重复，请重试当前页")
            }
        }
        // Only commit after the rows and cursor have been accepted together.
        // A failed refresh leaves the old list and its history intact.
        mutating func commit(_ current:[String:String]) {
            if current.isEmpty { consumed.removeAll() }
            else if let offset = current["offset"] { consumed.insert(offset) }
        }
        static func probe(grew:Bool,hasNext:Bool,directed:Bool,pages:Int) -> Bool {
            !grew && hasNext && !directed && pages < PageTrail.pageBudget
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
    // SubReplyDetailComponents.shouldLoadMoreSubReplyList. A detail list
    // and an open conversation keep separate tails and continuation tokens.
    struct ThreadPaging {
        struct Owner:Equatable {
            let floor:Floor
            let cursor:ObjectIdentifier
            let sort:Int
            let dialog:UUID?
            let refresh:Int
        }
        struct Viewport:Equatable,Sendable {
            var visible = Set<String>()
            var atEnd:Bool?
            static func end(content:Double,viewport:Double,bottom:Double) -> Bool? {
                guard content.isFinite,viewport.isFinite,bottom.isFinite,
                      content > 0,viewport > 0,bottom > 0 else { return nil }
                return bottom >= content - 0.5
            }
        }
        struct Window:Equatable {
            let owner:Owner
            let next:[String:String]
            let count:Int
            let tail:[String]
            let collapsed:Set<String>

            func nearEnd(_ viewport:Viewport) -> Bool {
                guard let end = viewport.atEnd,!next.isEmpty else { return false }
                // A short list should fill its viewport. A collapsed branch
                // may keep the same last visible child for many pages.
                if end { return true }
                return collapsed.isEmpty && !viewport.visible.isDisjoint(with:tail.suffix(2))
            }
        }
        private var last:Window?
        mutating func claim(_ window:Window) -> Bool {
            guard !window.next.isEmpty else { return false }
            if let last,last.owner == window.owner {
                guard last.next != window.next else { return false }
                // Match collapsedPagingTail. Extend the same guard to an
                // unchanged tail after filtering an entire server page.
                if last.collapsed == window.collapsed,last.count == window.count,
                   last.tail.last == window.tail.last { return false }
            }
            last = window
            return true
        }
        static func total(declared:Int,remote:Int?,loaded:Int) -> Int {
            max(0,declared,remote ?? 0,loaded)
        }
    }
    // ReplyComponents.resolveSubReplyOpenTargetId and the collapsed preview.
    // Missing ids may still provide display text, but never a navigation key.
    struct Preview {
        let total,limit:Int
        let available:Int
        init(reported:Int,available:Int,limit:Int) {
            self.available = max(0,available)
            total = max(0,reported,available)
            self.limit = min(10,max(1,limit))
        }
        var more:Bool { total > available }
        var canExpand:Bool { !more && available > limit }
        func shown(expanded:Bool) -> Int { canExpand && expanded ? available : min(limit,available) }
        static func main(_ row:CommentContent,subject:Subject) -> Bool {
            !row.invisible && (Int(row.replyID) ?? 0) > 0 &&
                (row.rootID.isEmpty || row.rootID == row.replyID) &&
                (row.replyType == 0 || row.replyType == subject.type) &&
                (row.objectID.isEmpty || row.objectID == "0" || row.objectID == subject.id)
        }
        static func belongs(_ row:CommentContent,to subject:Subject,root:String) -> Bool {
            !row.invisible && row.replyID != root &&
                (row.rootID.isEmpty || row.rootID == root) &&
                (row.replyType == 0 || row.replyType == subject.type) &&
                (row.objectID.isEmpty || row.objectID == "0" || row.objectID == subject.id)
        }
        static func route(_ item:CommentPreview,in root:Remark,subject:Subject) -> CommentAnchor? {
            let owner = root.content
            guard subject.type == 1,let oid = Int(subject.id),oid > 0,
                  let parent = Int(root.id),parent > 0,let reply = Int(item.id),reply > 0,parent != reply,
                  String(parent) == root.id,String(reply) == item.content.replyID,
                  main(owner,subject:subject),
                  belongs(item.content,to:subject,root:root.id) else { return nil }
            return CommentAnchor(type:subject.type,oid:oid,root:parent,target:reply)
        }
        // Message routes may recover a stale root hint. A tapped preview or
        // search result, however, explicitly belongs to a known video floor.
        static func matches(_ anchor:CommentAnchor,root:Remark?,target:Remark?) -> Bool {
            guard anchor.root > 0,anchor.target > 0,anchor.root != anchor.target,let target,
                  target.id == String(anchor.target),target.threadRoot == String(anchor.root),
                  belongs(target.content,to:anchor.subject,root:String(anchor.root)) else { return false }
            guard let root else { return true } // verified target-only conversation
            return route(CommentPreview(confirmed:target),in:root,subject:anchor.subject) == anchor
        }
        // A search result or inline preview already supplied a trusted root.
        // If its child is removed during DetailList, only the highlight is lost.
        // A generic message route has no such evidence and cannot synthesize it.
        static func survivingRoot(_ known:Remark?,anchor:CommentAnchor,scope:HistoryScope,
                                  writes:CommentWritePolicy) -> Remark? {
            guard let known,anchor.subject.type == 1,anchor.root > 0,anchor.target > 0,
                  anchor.target != anchor.root,known.id == String(anchor.root),known.canReply,
                  writes.matches(anchor.subject,scope),main(known.content,subject:anchor.subject),
                  !writes.deleted(known.id),writes.deleted(String(anchor.target)) else { return nil }
            return writes.main([known],includeSends:false,started:0).first
        }
    }
    // ReplyPreviewState.ReplyPreviewCache. Share raw supplements across this
    // video's mounted panes only. No static cache and no display decisions.
    struct Samples {
        struct Owner:Equatable {
            let subject:Subject
            let scope:HistoryScope
            let sort,revision:Int
            let rules:Data
        }
        struct Source:Equatable {
            let root:String
            let total:Int
            let selected:[CommentContent]
            let reactions:[CommentWritePolicy.Reaction]
            init(_ row:Remark) {
                root = row.id
                total = row.replies
                selected = row.snippets
                reactions = row.previews.map(\.reaction)
            }
        }
        private struct Value {
            let source:Source
            let rows:[CommentPreview]
            let expires:ContinuousClock.Instant
        }
        private var owner:Owner?
        private var values:[String:Value] = [:]
        var count:Int { values.count }
        private mutating func use(_ request:Owner?,now:ContinuousClock.Instant) -> Bool {
            if owner != request { values.removeAll(); owner = request }
            guard request != nil else { return false }
            values = values.filter { $0.value.expires > now }
            return true
        }
        mutating func get(_ source:Source,owner request:Owner?,now:ContinuousClock.Instant = .now) -> [CommentPreview]? {
            guard use(request,now:now),let entry = values[source.root] else { return nil }
            guard entry.source == source else { values[source.root] = nil; return nil }
            return entry.rows
        }
        mutating func put(_ rows:[CommentPreview],for source:Source,owner request:Owner?,
                          now:ContinuousClock.Instant = .now) {
            guard use(request,now:now),let request,rows.count > source.selected.count,rows.count <= 10,
                  rows.allSatisfy({ Preview.belongs($0.content,to:request.subject,root:source.root) }) else { return }
            values[source.root] = .init(source:source,rows:rows,expires:now.advanced(by:.seconds(60)))
            if values.count > 128,let oldest = values.min(by:{ $0.value.expires < $1.value.expires }) {
                values.removeValue(forKey:oldest.key)
            }
        }
    }
    // ReplyPreviewReactionViewModel: one in-flight action per reply, shared
    // by the visible preview, floor, and conversation of this video session.
    struct Reactions {
        struct Ticket:Equatable {
            let id = UUID()
            let subject:Subject
            let scope:HistoryScope
            let reply:String
            let root:String?
            let positive:Bool
            let result:CommentWritePolicy.Reaction
            var enable:Bool { positive ? result.liked : result.disliked }
            func apply(to writes:inout CommentWritePolicy) -> Bool {
                guard writes.matches(subject,scope) else { return false }
                return writes.store(result,id:reply,root:root)
            }
        }
        private var pending:[String:Ticket] = [:]
        func value(_ reply:String) -> CommentWritePolicy.Reaction? { pending[reply]?.result }
        mutating func begin(_ row:CommentPreview,root:String?,positive:Bool,
                            writes:CommentWritePolicy) -> Ticket? {
            let subject = writes.subject
            guard subject.type == 1,(Int(subject.id) ?? 0) > 0,writes.scope.primary > 0,
                  let id = Int(row.id),id > 0,String(id) == row.id,row.id == row.content.replyID,
                  !writes.deleted(row.id),pending[row.id] == nil else { return nil }
            if let root {
                guard (Int(root) ?? 0) > 0,!writes.deleted(root),
                      Preview.belongs(row.content,to:subject,root:root) else { return nil }
            } else if !Preview.main(row.content,subject:subject) { return nil }
            let ticket = Ticket(subject:subject,scope:writes.scope,reply:row.id,root:root,positive:positive,
                                result:writes.reaction(row).toggling(positive:positive))
            pending[row.id] = ticket
            return ticket
        }
        mutating func end(_ ticket:Ticket) {
            if pending[ticket.reply] == ticket { pending[ticket.reply] = nil }
        }
        mutating func confirm(_ ticket:Ticket,writes:inout CommentWritePolicy) -> Bool {
            guard pending[ticket.reply] == ticket,ticket.apply(to:&writes) else { return false }
            end(ticket)
            return true
        }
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
        // An explicit tap may return to a previously consumed target. A
        // sort change alone must never revive the initial scroll request.
        enum Return:Equatable {
            case stop,show,follow,restore(Int)
            var title:String {
                switch self {
                case .stop:return "停止定位"
                case .show:return "返回目标回复"
                case .follow:return "继续定位"
                case .restore(let order):return order == 0 ? "按时间定位" : "按热度定位"
                }
            }
        }
        func action(for requested:Key,sort:Int,loaded:Bool,cursor:[String:String]?,
                    start:MobileCommentPolicy.ThreadStart?) -> Return? {
            guard requested == key else { return nil }
            if let run { return run.sort == sort ? .stop : nil }
            if loaded { return .show }
            guard let start,start.matches(subject:requested.subject,root:requested.root,scope:requested.scope,
                                          sort:start.read.sort,privacy:false) else { return nil }
            if sort != start.read.sort { return .restore(start.read.sort) }
            guard let cursor,let position = try? start.read.position(cursor),position.route == .grpc else { return nil }
            return .follow
        }
        mutating func reenter(_ action:Return,key:Key,sort:Int,motion:UInt,loaded:Bool,
                              cursor:[String:String]?,start:MobileCommentPolicy.ThreadStart?) -> Bool {
            guard action == self.action(for:key,sort:sort,loaded:loaded,cursor:cursor,start:start) else { return false }
            switch action {
            case .stop:interrupt()
            case .restore(let original):
                // The replacement list owns page one. Do not reuse the
                // previous sort's cursor or begin paging before it arrives.
                self = Self()
                enter(key,sort:original,motion:motion)
            case .show,.follow:
                self.sort = sort
                seen.removeAll()
                remaining = PageTrail.pageBudget
                state = action == .show ? .ready : .searching
                run = Run(key,sort:sort,motion:motion,resumed:action == .follow)
            }
            return true
        }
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
        // SubReplyDetailComponents follows a verified target until it is
        // found or DetailList reports the end. Yield between small batches
        // without consuming the next cursor or replacing the user's run.
        enum Step:Equatable { case load,pause,stop }
        mutating func follow(_ candidate:Run,motion:UInt,found:Bool,cursor:[String:String]?,
                             start:MobileCommentPolicy.ThreadStart?) -> Step {
            guard accepts(candidate,motion:motion),state == .searching else { return .stop }
            let key = candidate.key
            if !found,let cursor {
                guard let start,start.matches(subject:key.subject,root:key.root,scope:key.scope,
                                               sort:candidate.sort,privacy:false),
                      let position = try? start.read.position(cursor),position.route == .grpc,
                      !seen.contains(cursor) else { interrupt(); return .stop }
                if remaining == 0 {
                    // DiscussionPaging retains the full successful offset
                    // history, so this worker only needs the current batch.
                    remaining = PageTrail.pageBudget
                    seen.removeAll(keepingCapacity:true)
                    return .pause
                }
            }
            return more(key,sort:candidate.sort,found:found,cursor:cursor) ? .load : .stop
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
    // The companion compares chronological replies without pinned material.
    // Regular discussion rows still include all top entries.
    var replyIDs:Set<String>? = nil
    var batch:Batch<Remark> { Batch(items:items,next:next) }
}
