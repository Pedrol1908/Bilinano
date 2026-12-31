// GPL-3.0 · SubReplyThreadRows.kt, SubReplyDetailComponents.kt and AppMotionEasing.kt.
import Foundation

enum ReplyThreadPolicy {
    // VideoComposerDraftState / CommentComposerDraftState. A root reply
    // opened from the list and the same floor's inline composer share a key.
    struct DraftKey:Hashable {
        let subject:Subject
        let scope:HistoryScope
        let root,target:String
        init?(subject:Subject,scope:HistoryScope,root:String,target:String,viewer:Int?,privateMode:Bool) {
            guard !privateMode,subject.type == 1,(Int(subject.id) ?? 0) > 0,
                  let viewer,viewer > 0,viewer == scope.primary,
                  let owner = Int(root),owner > 0,String(owner) == root,
                  let child = Int(target),child > 0,String(child) == target else { return nil }
            self.subject = subject
            self.scope = scope
            self.root = root
            self.target = target
        }
        func removed(_ deleted:(String) -> Bool) -> Bool { deleted(root) || deleted(target) }
    }
    struct DraftVersion:Equatable {
        let session,revision:UUID
        let photos:[UUID]
        // VideoComposerDraftState.update keeps raw whitespace and a selected
        // sync option even if the user has removed every attachment. Neither
        // makes an otherwise empty comment publishable.
        static func retained(text:String,pictures:Int,sync:Bool) -> Bool {
            !text.isEmpty || pictures > 0 || sync
        }
        // VideoCommentViewModel keys drafts by comment subject, not CID or
        // sort. A replacement main list can keep them on a multipart video.
        static func sharesMainPage(_ subject:Subject,scope:HistoryScope,privateMode:Bool,
                                   with next:Subject,session:HistoryScope,privacy:Bool) -> Bool {
            !privateMode && !privacy && subject.type == 1 && (Int(subject.id) ?? 0) > 0 &&
                subject == next && scope == session
        }
        static func acceptsText(_ text:String) -> Bool {
            text.utf16.count <= BpxCommentFormatterPolicy.maxLength
        }
        func completed(by current:Self,loading:Bool) -> Bool { !loading && current == self }
        func acceptsReceipt(current:Self,loading:Bool,visible:Bool,expected:UUID,pending:UUID?) -> Bool {
            visible && expected == pending && completed(by:current,loading:loading)
        }
    }
    // CommentInputDialog.imagePickerDraftKey. Picking belongs to the
    // attachment tray, not the current text selection or cursor position.
    struct PictureSelection:Equatable {
        let id = UUID()
        let scope:HistoryScope
        let subject:Subject
        let root,target:String?
        let session:UUID
        let existing:[UUID]
        let privacy:Bool
        init?(scope:HistoryScope,viewer:Int?,subject:Subject,root:String?,recipient:String?,
              draft:DraftVersion,privacy:Bool) {
            func valid(_ value:String) -> Bool {
                guard let number = Int(value),number > 0 else { return false }
                return String(number) == value
            }
            guard scope.primary > 0,viewer == scope.primary,subject.type == 1,valid(subject.id),
                  root.map(valid) != false,recipient.map(valid) != false,
                  draft.photos.count < 9 else { return nil }
            self.scope = scope
            self.subject = subject
            self.root = root ?? recipient
            target = recipient ?? root
            session = draft.session
            existing = draft.photos
            self.privacy = privacy
        }
        func accepts(scope current:HistoryScope,viewer:Int?,subject:Subject,root:String?,recipient:String?,
                     draft:DraftVersion,privacy:Bool,appended:[UUID] = []) -> Bool {
            scope.accepts(current,loggedIn:viewer) && self.subject == subject && self.privacy == privacy &&
                self.root == (root ?? recipient) && target == (recipient ?? root) &&
                session == draft.session && existing + appended == draft.photos
        }
        // Stable asset identifiers are optional on iOS. Anonymous items
        // still pass through the exact JPEG comparison when inserted.
        static func distinct(_ identifiers:[String?],excluding:Set<String> = []) -> [Int] {
            var seen = excluding
            var indices = [Int]()
            for (index,key) in identifiers.enumerated() {
                if let key,!key.isEmpty,!seen.insert(key).inserted { continue }
                indices.append(index)
                if indices.count == 9 { break }
            }
            return indices
        }
        // Commit one successful import at a time. A failed read or a
        // duplicate JPEG does not consume a slot in the nine-image tray.
        struct Batch {
            let ticket:PictureSelection
            let indices:[Int]
            private(set) var step = UUID()
            private(set) var processed = 0
            private(set) var appended:[UUID] = []
            init(ticket:PictureSelection,assets:[UUID:String],selection:[String?]) {
                self.ticket = ticket
                let retained = Set(ticket.existing.compactMap { assets[$0] })
                indices = PictureSelection.distinct(selection,excluding:retained)
            }
            var expected:[UUID] { ticket.existing + appended }
            var index:Int? {
                guard expected.count < 9,processed < indices.count else { return nil }
                return indices[processed]
            }
            mutating func advance(_ step:UUID,accepted:UUID?) -> Bool {
                guard self.step == step,index != nil else { return false }
                if let accepted {
                    guard !expected.contains(accepted) else { return false }
                    appended.append(accepted)
                }
                processed += 1
                self.step = UUID()
                return true
            }
        }
    }
    // VideoCommentViewModel.sendComment. A portrait sheet and a newly
    // presented detail may have different draft objects for the same target.
    // Carry just the request state across them, never text or attachments.
    struct Posts {
        struct Key:Hashable,Sendable {
            let subject:Subject
            let scope:HistoryScope
            let root,target:String?
            init?(subject:Subject,scope:HistoryScope,root:String?,recipient:String?,viewer:Int?,privateMode:Bool) {
                guard !privateMode,scope.primary > 0,scope.primary == viewer,subject.type == 1,
                      let aid = Int(subject.id),aid > 0,String(aid) == subject.id else { return nil }
                if let floor = root ?? recipient {
                    guard DraftKey(subject:subject,scope:scope,root:floor,target:recipient ?? floor,
                                   viewer:viewer,privateMode:false) != nil else { return nil }
                }
                self.subject = subject
                self.scope = scope
                self.root = root ?? recipient
                target = recipient ?? root
            }
        }
        enum Phase:Equatable {
            case preparing,posting,unknown,confirmed(String)
            case uploading(completed:Int,total:Int)
            static func start(pictures:Int) -> Self? {
                guard (0...9).contains(pictures) else { return nil }
                return pictures == 0 ? .preparing : .uploading(completed:0,total:pictures)
            }
            var canDispatch:Bool {
                switch self {
                case .preparing:return true
                case .uploading(let count,let total):return count == total && (1...9).contains(total)
                default:return false
                }
            }
            var canCancel:Bool {
                switch self {
                case .preparing,.uploading:return true
                default:return false
                }
            }
            var finished:Bool {
                switch self {
                case .preparing,.uploading,.posting:return false
                case .unknown,.confirmed:return true
                }
            }
        }
        struct Entry:Equatable {
            let token:UUID
            let sync:Bool
            let pictures:Int
            private(set) var stopping = false
            var phase:Phase
            init(token:UUID,sync:Bool,phase:Phase) {
                self.token = token
                self.sync = sync
                self.phase = phase
                if case let .uploading(_,total) = phase,(1...9).contains(total) { pictures = total }
                else { pictures = 0 }
            }
            mutating func stop(_ token:UUID) -> Bool {
                guard self.token == token,!stopping,phase.canCancel else { return false }
                stopping = true
                return true
            }
            mutating func uploaded(_ completed:Int,token:UUID) -> Bool {
                guard token == self.token,!stopping,case let .uploading(before,total) = phase,
                      completed == before+1,completed <= total else { return false }
                phase = .uploading(completed:completed,total:total)
                return true
            }
            mutating func dispatch(_ token:UUID) -> Bool {
                guard self.token == token,!stopping,phase.canDispatch else { return false }
                phase = .posting
                return true
            }
        }
        // VideoComposerDraftState.open() invalidates old callbacks while
        // retaining the body. A cancelled send similarly invalidates a tap
        // that was queued before a retry, even when nothing was edited.
        struct SendButton:Equatable {
            let visit,attempt:UUID
            let draft:DraftVersion
            func accepts(_ current:Self,pending:UUID?) -> Bool { self == current && pending == nil }
        }
        // No uploaded URLs, text, mentions or image data leave the draft.
        // A new session of the same unedited draft can still show the reason
        // why preparation stopped. An actual POST must await its receipt.
        struct Interruption:Equatable {
            let token:UUID
            let completed,total:Int
            private let revision:UUID
            private let photos:[UUID]
            init?(_ entry:Entry,draft:DraftVersion) {
                guard entry.phase.canCancel,draft.photos.count == entry.pictures else { return nil }
                token = entry.token
                revision = draft.revision
                photos = draft.photos
                total = entry.pictures
                if case let .uploading(done,_) = entry.phase { completed = done } else { completed = 0 }
            }
            func matches(_ draft:DraftVersion) -> Bool {
                draft.revision == revision && draft.photos == photos
            }
        }
        // Resolve the original target, never the text currently in the editor.
        // An unknown write has no trustworthy rpid. List only the author's
        // replies to that exact parent, without inferring success from a match.
        struct Lookup:Equatable,Sendable {
            let subject:Subject
            let scope:HistoryScope
            let root,parent,reply:String?
            let token:UUID
            let privacy,sync:Bool
            let pictures:Int
            init?(subject:Subject,scope:HistoryScope,root:String?,recipient:String?,
                  viewer:Int?,privacy:Bool,entry:Entry) {
                func valid(_ id:String) -> Bool {
                    guard let value = Int(id),value > 0 else { return false }
                    return String(value) == id
                }
                guard subject.type == 1,valid(subject.id),scope.primary > 0,scope.primary == viewer,
                      root.map(valid) != false,recipient.map(valid) != false else { return nil }
                switch entry.phase {
                case .unknown:reply = nil
                case .confirmed(let id):
                    guard valid(id),id != root,id != recipient else { return nil }
                    reply = id
                default:return nil
                }
                self.subject = subject
                self.scope = scope
                self.root = root ?? recipient
                parent = recipient ?? root
                token = entry.token
                self.privacy = privacy
                sync = entry.sync && root == nil && recipient == nil
                pictures = entry.pictures
            }
            // VideoCommentViewModel.sendComment / syncToDynamic. An rpid
            // confirms a comment only. A separate user-requested timeline
            // read must never complete the post or unlock the retained draft.
            func dynamicFields(offset:String,scope current:HistoryScope,viewer:Int?,hidden:Bool) -> [String:String]? {
                guard sync,root == nil,parent == nil,privacy == hidden,
                      scope.accepts(current,loggedIn:viewer),offset.utf8.count <= 4096,
                      offset.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
                return ["host_mid":String(scope.primary),"offset":offset,"features":Pai.features,
                        "timezone_offset":"-480","platform":"web","web_location":"333.999"]
            }
            struct Dynamic:Identifiable {
                let id,text:String
                let date:Int
                let images:[String]
                let sameVideo:Bool
            }
            func dynamics(_ page:Wire) -> [Dynamic] {
                guard sync,root == nil,parent == nil else { return [] }
                var seen = Set<String>()
                return page["items"].list.prefix(100).compactMap { value in
                    let raw = value["dynamic_card_item"].exists ? value["dynamic_card_item"] : value
                    guard let item = Update(raw),item.mid == scope.primary,item.id.utf8.count <= 32,
                          item.id.utf8.first != 48,item.id.utf8.allSatisfy({ (48...57).contains($0) }),
                          seen.insert(item.id).inserted else { return nil }
                    func archive(_ entry:Wire) -> Wire { entry["modules"]["module_dynamic"]["major"]["archive"] }
                    let direct = archive(raw),original = archive(raw["orig"])
                    let title = direct["title"].text.or(original["title"].text)
                    let message = String(item.text.or(title).prefix(4096))
                    let images = item.images.prefix(9).compactMap { CreatorAppearance.image($0)?.absoluteString }
                    return Dynamic(id:item.id,text:message,date:item.date,images:images,
                        sameVideo:direct["aid"].text == subject.id || original["aid"].text == subject.id)
                }
            }
            var anchor:CommentAnchor? {
                guard let reply,let target = Int(reply),let oid = Int(subject.id) else { return nil }
                return CommentAnchor(type:subject.type,oid:oid,root:Int(root ?? reply) ?? 0,target:target)
            }
            func accepts(_ row:Remark) -> Bool {
                guard let id = Int(row.id),id > 0,String(id) == row.id,reply == nil || reply == row.id,
                      !row.content.invisible,row.mid == scope.primary,row.content.author == scope.primary,
                      row.content.objectID == subject.id,row.content.replyType == 0 || row.content.replyType == subject.type
                else { return false }
                if let root {
                    guard row.id != root,row.id != parent,row.threadRoot == root else { return false }
                    return row.threadParent == parent || (parent == root && row.threadParent.or("0") == "0")
                }
                return row.threadRoot.or("0") == "0" && row.threadParent.or("0") == "0"
            }
        }
        private var requests:[Key:Entry] = [:]
        func entry(_ key:Key?) -> Entry? { key.flatMap { requests[$0] } }
        mutating func begin(_ key:Key,token:UUID,sync:Bool,pictures:Int = 0) -> Bool {
            guard requests[key] == nil,let phase = Phase.start(pictures:pictures) else { return false }
            requests[key] = Entry(token:token,sync:sync && key.root == nil,phase:phase)
            return true
        }
        @discardableResult mutating func uploaded(_ key:Key,token:UUID,completed:Int) -> Bool {
            requests[key]?.uploaded(completed,token:token) == true
        }
        @discardableResult mutating func stop(_ key:Key,token:UUID) -> Bool {
            requests[key]?.stop(token) == true
        }
        mutating func dispatch(_ key:Key,token:UUID) -> Bool {
            requests[key]?.dispatch(token) == true
        }
        // A known failure or cancellation before dispatch releases this
        // target. Only the user's explicit acknowledgement clears uncertainty.
        mutating func finish(_ key:Key,token:UUID,result:Phase? = nil) {
            guard let value = requests[key],value.token == token,!value.phase.finished else { return }
            if let result {
                guard value.phase == .posting,result.finished else { return }
                requests[key]?.phase = result
            } else { requests[key] = nil }
        }
        mutating func acknowledge(_ key:Key,entry:Entry) {
            if entry.phase.finished,requests[key] == entry { requests[key] = nil }
        }
    }
    // A single open floor may move between a sheet and the tablet column.
    // The text and photos stay in the UI. Only read state is carried here.
    struct Visit {
        let owner:VideoCommentPolicy.Floor
        private(set) var order:Int?
        private var routed:VideoCommentPolicy.Entry.Key?
        init(owner:VideoCommentPolicy.Floor) { self.owner = owner }
        func owns(_ floor:VideoCommentPolicy.Floor?,privateMode:Bool) -> Bool {
            !privateMode && owner == floor
        }
        mutating func select(_ sort:Int,for floor:VideoCommentPolicy.Floor?) {
            if floor == owner,VideoCommentPolicy.supports(sort,thread:true) { order = sort }
        }
        mutating func firstVisit(_ key:VideoCommentPolicy.Entry.Key) -> Bool {
            guard key.subject == owner.subject,key.root == owner.root,key.scope == owner.scope,
                  routed != key else { return false }
            routed = key
            return true
        }
    }
    static func inline(wide:Bool,section:Int,hasPane:Bool,hasList:Bool) -> Bool {
        wide && section == 1 && hasPane && hasList
    }
    // A root shown above DetailList is still a main reply. Never submit
    // its id as both the removed item and its parent.
    static func parent(of item:Remark,in floor:Remark?) -> Remark? {
        guard let floor,item.id != floor.id else { return nil }
        return floor
    }
    // The root and DetailList count can arrive at different times. Apply
    // only receipts newer than each sample; a like or repeated delete must
    // not change the visible total, including after conversation return.
    struct Count {
        private struct Sample {
            let value,balance:Int
            func adjusted(_ current:Int) -> Int {
                let (change,overflow) = current.subtractingReportingOverflow(balance)
                if overflow { return current > balance ? Int.max : 0 }
                let base = max(0,value)
                return change > 0 ? min(Int.max-change,base)+change : max(0,base+change)
            }
        }
        private var floor:VideoCommentPolicy.Floor?
        private var root:Sample?
        private var remote:Sample?
        mutating func enter(_ floor:VideoCommentPolicy.Floor,declared:Int,balance:Int) {
            guard self.floor != floor else { return }
            self.floor = floor
            root = Sample(value:declared,balance:balance)
            remote = nil
        }
        mutating func report(_ value:Int?,in floor:VideoCommentPolicy.Floor,reset:Bool,started:Int) {
            guard self.floor == floor else { return }
            if reset { remote = nil }
            if let value {
                remote = Sample(value:max(value,remote?.adjusted(started) ?? 0),balance:started)
            }
        }
        func current(_ floor:VideoCommentPolicy.Floor,balance:Int,loaded:Int) -> Int? {
            guard self.floor == floor,let root else { return nil }
            return VideoCommentPolicy.ThreadPaging.total(declared:root.adjusted(balance),
                remote:remote?.adjusted(balance),loaded:loaded)
        }
    }
    struct Link:Equatable,Sendable {
        let id:String
        let parent:String
    }
    struct Row:Identifiable,Equatable,Sendable {
        let id:String
        let source:Int
        let depth:Int
        let rails:UInt32
        let next:Bool
        let detached:Bool
        let parent:Int?
        var descendants = 0

        // The main comment sits outside the reply forest. A depth-zero
        // branch starts a line only below its own avatar.
        func elbow(_ limit:Int) -> Bool { depth > 0 && depth <= limit }
        func fullRail(_ level:Int,limit:Int) -> Bool {
            guard level >= 0,level < limit else { return false }
            return continues(level) || (next && elbow(limit) && level == depth-1)
        }
        func leadsToChild(_ limit:Int,collapsed:Bool) -> Bool {
            (descendants > 0 && !collapsed) || deepContinuation(limit)
        }
        func parentText(_ name:String?,message:String,limit:Int) -> String? {
            if detached { return "上一级回复暂不可见" }
            guard depth > limit,let name,!name.trimmed.isEmpty,
                  !ReplyThreadPolicy.alreadyMentions(message,name:name) else { return nil }
            return "回复 @" + name
        }
        func continues(_ level:Int) -> Bool {
            guard (0..<30).contains(level) else { return false }
            return (rails & (UInt32(1) << level)) != 0
        }
        func deepContinuation(_ limit:Int) -> Bool {
            guard depth > limit else { return false }
            if next { return true }
            let first = max(0,limit),end = min(30,depth-1)
            return first < end && (first..<end).contains { continues($0) }
        }
    }
    static func depthLimit(_ width:Double) -> Int {
        if width >= 840 { return 5 }
        if width >= 680 { return 4 }
        if width >= 520 { return 3 }
        return 2
    }
    // ReplyComponents' metadata and footer wrap at control boundaries.
    // Only the classic conversation footer may reclaim the avatar gutter,
    // and only when the full set of controls then fits on a single line.
    struct Flow {
        let size:CGSize
        let frames:[CGRect]
        init(_ sizes:[CGSize],width:CGFloat?,footer:Bool,borrow:Bool) {
            let gap:CGFloat = footer ? 4 : 6
            let natural = sizes.reduce(CGFloat(0)) { $0 + $1.width } + CGFloat(max(0,sizes.count-1))*gap
            let space = max(0,width.flatMap { $0.isFinite ? $0 : nil } ?? natural)
            let extra = natural-space
            let shift:CGFloat = footer && borrow && extra > 0 && extra <= 46 ? extra : 0
            var result = [CGRect]()
            var x = -shift,y:CGFloat = 0,height:CGFloat = 0,start = 0
            func align() {
                for i in start..<result.count { result[i].origin.y = y + (height-result[i].height)/2 }
            }
            for (i,value) in sizes.enumerated() {
                if i > start,x+value.width > space+0.01 {
                    align()
                    start = i
                    x = 0
                    y += height + (footer ? 0 : 4)
                    height = 0
                }
                if footer,i == sizes.count-1 { x = max(x,space-value.width) }
                result.append(.init(origin:.init(x:x,y:y),size:value))
                height = max(height,value.height)
                x += value.width+gap
            }
            align()
            frames = result
            size = .init(width:space,height:y+height)
        }
    }
    static func alreadyMentions(_ message:String,name:String) -> Bool {
        let raw = message.trimmed
        guard !name.isEmpty,raw.hasPrefix("回复") || raw.hasPrefix("回覆") else { return false }
        let remaining = String(raw.dropFirst(2)).trimmed
        guard remaining.hasPrefix("@"+name) else { return false }
        let colon = String(remaining.dropFirst(name.count+1)).trimmed.first
        return colon == ":" || colon == "："
    }
    private enum TraversalStep {
        case enter(Int,parent:Int?,depth:Int,rails:UInt32,next:Bool)
        case finish(Int)
    }
    // Group only the already visible rows. A filtered parent must not leak
    // its author, text or id into a child. Preserve sibling order from the API.
    static func build(_ links:[Link],root:String,threaded:Bool,collapsed:Set<String>) -> [Row] {
        var unique = Set<String>()
        let indices = links.indices.filter { links[$0].id != root && unique.insert(links[$0].id).inserted }
        if !threaded {
            return indices.map { Row(id:links[$0].id,source:$0,depth:0,rails:0,next:false,detached:false,parent:nil) }
        }
        var top:[Int] = [],children:[String:[Int]] = [:]
        for i in indices {
            let parent = links[i].parent
            if parent.isEmpty || parent == "0" || parent == root {
                top.append(i)
            } else if parent == links[i].id || !unique.contains(parent) {
                top.append(i)
            } else {
                children[parent,default:[]].append(i)
            }
        }
        var rows:[Row] = []
        var seen = Set<Int>()
        var visits:[TraversalStep] = []
        func walk(_ first:Int,next:Bool) {
            visits.append(.enter(first,parent:nil,depth:0,rails:0,next:next))
            while let step = visits.popLast() {
                switch step {
                case .finish(let index):
                    let count = rows.count-index-1
                    rows[index].descendants = count
                case .enter(let i,let parent,let depth,let rails,let sibling):
                    guard seen.insert(i).inserted else { continue }
                    let link = links[i]
                    let detached = parent == nil && !link.parent.isEmpty && link.parent != "0" && link.parent != root
                    let index = rows.count
                    rows.append(Row(id:link.id,source:i,depth:depth,rails:rails,next:sibling,detached:detached,parent:parent))
                    guard let branch = children[link.id],!branch.isEmpty else { continue }
                    let mask = sibling && (1...30).contains(depth) ? rails | (UInt32(1) << (depth-1)) : rails
                    visits.append(.finish(index))
                    for k in branch.indices.reversed() {
                        visits.append(.enter(branch[k],parent:i,depth:depth+1,rails:mask,next:k+1 < branch.count))
                    }
                }
            }
        }
        for index in top.indices { walk(top[index],next:index+1 < top.count) }
        // A malformed cycle has no natural top. Detach its first visible
        // member, and keep each reply usable exactly once without recursion.
        if rows.count < indices.count {
            for i in indices where !seen.contains(i) { walk(i,next:false) }
        }
        return display(rows,collapsed:collapsed,target:nil).rows
    }
    struct Display:Equatable {
        let rows:[Row]
        let expanded:Set<String>
    }
    // A page arriving later can attach an orphan to an already collapsed
    // ancestor. Only move to a real, still-visible enclosing branch. Scroll
    // position keeps the original id when it survives the reordering.
    static func pagingFallback(_ first:String,tree:[Row],visible:[Row]) -> String? {
        guard let index = tree.firstIndex(where:{ $0.id == first }),
              !visible.contains(where:{ $0.id == first }) else { return nil }
        let ids = Set(visible.map(\.id))
        for i in (0..<index).reversed() where tree[i].descendants >= index-i && ids.contains(tree[i].id) {
            return tree[i].id
        }
        return nil
    }
    // Preserve the actual first row across a late parent insertion, even
    // when its new index is outside LazyVStack's nearby lookup window.
    struct PageAnchor:Equatable {
        struct Frame:Equatable {
            let index:Int
            let top,height:Double
        }
        enum Destination:Equatable {
            case top(String)
            case offset(Double)
            case reveal(String,Int)
        }
        let id:String
        let index:Int?
        let inset:Double?
        init(id:String,frame:Frame?,scroll:Double) {
            self.id = id
            index = frame?.index
            if let frame,frame.top.isFinite,frame.height.isFinite,frame.height > 0,scroll.isFinite,
               scroll >= frame.top,scroll < frame.top+frame.height {
                inset = scroll-frame.top
            } else { inset = nil }
        }
        func y(_ frame:Frame?,at index:Int) -> Double? {
            guard let inset,let frame,frame.index == index,frame.height > 0,
                  frame.height.isFinite,frame.top.isFinite,frame.top >= 0 else { return nil }
            let result = frame.top+min(inset,max(0,frame.height-1))
            return result.isFinite ? result : nil
        }
        func destination(first:String?,frame:Frame?,tree:[Row],visible:[Row]) -> Destination? {
            guard let next = visible.firstIndex(where:{ $0.id == id }) else {
                guard let branch = ReplyThreadPolicy.pagingFallback(id,tree:tree,visible:visible),
                      branch != first else { return nil }
                return .top(branch)
            }
            guard first != id || (index != nil && index != next) else { return nil }
            if let aligned = y(frame,at:next) { return .offset(aligned) }
            return inset == nil ? .top(id) : .reveal(id,next)
        }
    }
    // SubReplyDetailComponents saves the all-replies list upon entry to a
    // conversation. iOS keeps the original scroll view mounted. Preserve its
    // pixel offset whenever the leading id survived at its original place.
    struct Reading {
        struct Owner:Equatable {
            let context:Folds.Context
            let cursor:ObjectIdentifier
            let source:ObjectIdentifier?
            let sort:Int
            let motion:UInt
            let privacy:Bool
        }
        let id = UUID()
        let owner:Owner
        private let order:[String]
        private let index:Int
        init?(owner:Owner,first:String?,visible:[Row]) {
            guard let first,let index = visible.firstIndex(where:{ $0.id == first }) else { return nil }
            self.owner = owner
            self.index = index
            order = visible.map(\.id)
        }
        // A confirmed removal retires a routed highlight, but its surviving
        // siblings still belong to the same open list. Never generalise that
        // exception to a different route, order, account or touch generation.
        func matches(_ current:Owner,removedTarget:String? = nil) -> Bool {
            if owner == current { return true }
            guard let removedTarget,owner.context.target == removedTarget,current.context.target == nil,
                  owner.context.floor == current.context.floor,owner.cursor == current.cursor,
                  owner.source == current.source,owner.sort == current.sort,owner.motion == current.motion,
                  owner.privacy == current.privacy else { return false }
            return true
        }
        func destination(owner current:Owner,first:String?,tree:[Row],visible:[Row],
                         removedTarget:String? = nil) -> String? {
            guard matches(current,removedTarget:removedTarget),!visible.isEmpty else { return nil }
            let anchor = order[index]
            let live = Set(visible.map(\.id))
            if live.contains(anchor) { return first == anchor ? nil : anchor }
            if let parent = ReplyThreadPolicy.pagingFallback(anchor,tree:tree,visible:visible) {
                return first == parent ? nil : parent
            }
            // A deleted or filtered row has no remaining branch. Prefer
            // a known neighbour over a new item at the old numeric index.
            for distance in 1..<order.count {
                for offset in [index+distance,index-distance] where order.indices.contains(offset) {
                    let id = order[offset]
                    if live.contains(id) { return first == id ? nil : id }
                }
            }
            return nil
        }
    }
    struct Folds {
        // Match remember(threadRootId, oid, targetReplyId), scoped to the
        // current account. A style toggle deliberately opens every branch.
        struct Context:Equatable {
            let floor:VideoCommentPolicy.Floor
            let target:String?
        }
        private var context:Context?
        private var ids = Set<String>()
        func collapsed(in current:Context?) -> Set<String> {
            context == current ? ids : []
        }
        mutating func retain(_ current:Context?) {
            if context != current { ids.removeAll(); context = current }
        }
        mutating func resetStyle(in current:Context?) {
            guard context == current else { return }
            ids.removeAll()
        }
        mutating func reveal(_ expanded:Set<String>,in current:Context) {
            retain(current)
            ids.subtract(expanded)
        }
        mutating func toggle(_ id:String,collapsed:Bool,shown:Display,in current:Context) {
            guard let index = shown.rows.firstIndex(where:{ $0.id == id }),
                  shown.rows[index].descendants > 0 else { return }
            retain(current)
            // Keep the tapped branch reachable when navigation is interrupted.
            // Only commit temporary expansions on its path, not unrelated ones.
            var depth = shown.rows[index].depth
            for row in shown.rows[..<index].reversed() where row.depth < depth {
                if shown.expanded.contains(row.id) { ids.remove(row.id) }
                depth = row.depth
                if depth == 0 { break }
            }
            if collapsed { ids.remove(id) }
            else { ids.insert(id) }
        }
    }
    // SubReplyThreadRows.collapsedBranchesHiding. A flattened tree stores
    // every descendant in a contiguous span. Reveal only the enclosing
    // spans, leaving siblings and the target's own children untouched.
    static func display(_ rows:[Row],collapsed:Set<String>,target:String?) -> Display {
        guard !collapsed.isEmpty else { return Display(rows:rows,expanded:[]) }
        var expanded = Set<String>()
        if let target,let position = rows.firstIndex(where:{ $0.id == target }) {
            for i in 0..<position where collapsed.contains(rows[i].id) && rows[i].descendants >= position-i {
                expanded.insert(rows[i].id)
            }
        }
        let hidden = collapsed.subtracting(expanded)
        var visible:[Row] = []
        var i = 0
        while i < rows.count {
            let row = rows[i]
            visible.append(row)
            i += hidden.contains(row.id) ? row.descendants+1 : 1
        }
        return Display(rows:visible,expanded:expanded)
    }

    struct Phase:Equatable {
        let x,y,opacity,blur:Double
    }
    // Invert the time coordinate of the SoftClear cubic (0.40,0,0.55,0.30).
    private static func softClear(_ progress:Double) -> Double {
        if progress <= 0 || progress >= 1 { return progress }
        var lo = 0.0,hi = 1.0
        for _ in 0..<12 {
            let t = (lo+hi)/2,s = 1-t
            let x = 1.2*s*s*t + 1.65*s*t*t + t*t*t
            if x < progress { lo = t } else { hi = t }
        }
        let t = (lo+hi)/2
        return 0.9*(1-t)*t*t + t*t*t
    }
    static func phase(_ progress:Double,index:Int,tree:Bool,exiting:Bool,blur:Bool,scale:Double) -> Phase {
        let raw = progress.isFinite ? min(1,max(0,progress)) : 0
        guard raw > 0.001 else { return Phase(x:0,y:0,opacity:1,blur:0) }
        let delay = 0.055*Double(min(5,max(0,index)))
        let p = exiting ? raw : min(1,max(0,(raw+delay*raw)/(1+delay)))
        let direction = tree ? 1.0 : -1.0
        let alpha = 1-0.24*min(1,max(0,(p-0.12)/0.88))
        let density = scale.isFinite && scale > 0 ? scale : 1
        let pixels = blur ? 7.5*density*softClear(p) : 0
        let radius = pixels > 0.1 ? max(0.5,(pixels*2).rounded()/2)/density : 0
        return Phase(x:-direction*(exiting ? 4 : 7)*p,y:exiting ? 0 : 2.5*p,opacity:alpha,blur:radius)
    }
}
