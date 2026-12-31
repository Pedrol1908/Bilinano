// GPL-3.0 · BiliPai CommentRepository and CommentDetailScreen.
import SwiftUI
import PhotosUI

struct PictureStrip: View {
    let images: [String]
    var replyAspect: Double? = nil
    @State private var selection: Int?
    var body: some View {
        if !images.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: replyAspect == nil ? min(3,images.count) : ReplyMedia.columns(images.count)), spacing: 4) {
                ForEach(images.indices, id: \.self) { index in
                    Button { selection = index } label: {
                        Cover(images[index], symbol: "photo").aspectRatio(images.count == 1 ? (replyAspect ?? 1.6) : 1, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 9))
                    }.buttonStyle(.plain)
                }
            }.fullScreenCover(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    TabView(selection: Binding(get: { selection ?? 0 }, set: { selection = $0 })) {
                        ForEach(images.indices, id: \.self) { index in
                            AsyncImage(url: images[index].secureURL) { phase in
                                switch phase {
                                case .success(let image): image.resizable().scaledToFit()
                                case .failure: Image(systemName: "exclamationmark.triangle")
                                default: ProgressView().tint(.white)
                                }
                            }.tag(index)
                        }
                    }.tabViewStyle(.page)
                    Button { selection = nil } label: { Image(systemName: "xmark.circle.fill").font(.title).padding() }
                        .accessibilityLabel("关闭")
                }.foregroundStyle(.white)
            }
        }
    }
}

// Keep an opaque server cursor with the list that obtained it. A refresh can
// fail while that list still has a next page, so a retry must remember which
// operation failed rather than inferring it from the presence of a cursor.
@MainActor @Observable private final class DiscussionPaging {
    private struct Block {
        let subject:Subject
        let root:String?
        let scope:HistoryScope
        let message:String
    }
    private var blocked:Block?
    func reason(_ subject:Subject,root:String?,scope:HistoryScope) -> String? {
        guard let blocked,blocked.subject == subject,blocked.root == root,blocked.scope == scope else { return nil }
        return blocked.message
    }
    @ObservationIgnored private weak var owner:CursorPage<Remark>?
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var retryFromStart = false
    @ObservationIgnored private var trail = VideoCommentPolicy.PageTrail()
    @ObservationIgnored private var offsets = VideoCommentPolicy.ThreadOffsets()
    @ObservationIgnored private var received = Set<String>()

    @discardableResult
    func fetch(_ page:CursorPage<Remark>,reset:Bool,subject:Subject,root:String?,sort:Int,
               scope:HistoryScope,expectedCount:Int,knownChildren:Int,current:() -> Bool,
               threadStart:MobileCommentPolicy.ThreadStart? = nil,
               directed:Bool = false,probes:Int = 0,
               onScreen:() -> [Remark],
               merge:([Remark],Bool) -> [Remark],
               accept:(VideoCommentBatch,Bool,Bool) -> Void) async -> Bool? {
        guard !Task.isCancelled,current(),!page.busy else { return nil }
        if owner !== page {
            owner = page
            trail = .init()
            offsets = .init()
            received.removeAll()
            retryFromStart = false
        }
        let restart = reset || !page.started || (page.error != nil && retryFromStart)
        guard restart || page.more != nil else { return nil }
        let ticket = UUID()
        request = ticket
        retryFromStart = restart
        func valid() -> Bool {
            !Task.isCancelled && request == ticket && owner === page && current()
        }
        var pending = restart ? VideoCommentPolicy.PageTrail() : trail
        var accepted:VideoCommentBatch?
        var firstPage = false
        var stalled = false
        let thread = subject.type == 1 && root != nil
        var consumed:[String:String] = [:]
        var probe = false
        await page.fetch(restart) { cursor in
            guard valid() else { throw CancellationError() }
            // Service totals use raw IDs. Probe decisions use the rows left
            // after the latest confirmed sends and deletions are applied.
            let existing = restart ? Set<String>() : received
            let data:VideoCommentBatch
            do {
                if let threadStart,restart,cursor.isEmpty,
                   threadStart.matches(subject:subject,root:root,scope:scope,sort:sort,
                                       privacy:UserDefaults.standard.bool(forKey:"privateMode")) {
                    try await Service.shared.requireCommentRead(threadStart.read)
                    data = threadStart.batch
                } else {
                    // One logical page here. Otherwise nested goods probes can
                    // exceed the common budget or discard a successful cursor
                    // when the next page fails.
                    data = try await Service.shared.commentPage(subject,root:root,sort:sort,cursor:cursor,
                        knownChildren:root == nil ? 0 : knownChildren,loaded:existing.count,
                        expectedCount:root == nil ? expectedCount : 0,scope:subject.type == 1 ? scope : nil,
                        followGoods:false)
                }
            } catch {
                guard valid() else { throw CancellationError() }
                if let error = error as? Failure,let reason = VideoCommentPolicy.readBlock(error.code) {
                    blocked = Block(subject:subject,root:root,scope:scope,message:reason)
                    retryFromStart = true
                    throw Failure(reason,error.code)
                }
                throw error
            }
            guard valid() else { throw CancellationError() }
            let merged = merge(data.items,restart)
            let requests = probes + max(1,data.fetchedPages)
            var result = data
            if subject.type == 1 {
                let rules = UserDefaults.standard.data(forKey:LocalCommentRules.storage) ?? Data()
                let blockGoods = LocalCommentRules.read(rules).blockGoods
                let shown = restart ? Set<String>() : Set(onScreen().map(\.id))
                let grew = VideoCommentPolicy.PageTrail.grew(remote:data.items,merged:merged,
                    received:existing,displayed:shown,blockGoods:blockGoods)
                if thread {
                    try offsets.validate(from:cursor,to:result.next)
                    consumed = cursor
                    probe = VideoCommentPolicy.ThreadOffsets.probe(grew:grew,hasNext:result.next != nil,
                        directed:directed,pages:requests)
                } else {
                    switch pending.advance(from:cursor,to:data.next,grew:grew,requests:requests) {
                    case .end:result.next = nil
                    case .stalled:result.next = nil; stalled = true
                    case .more:break
                    case .probe:probe = !directed
                    }
                }
            }
            // Commit each sparse page before probing the next one. A later
            // failure can retry the exact offset and cannot replace the first
            // page cache with a continuation.
            firstPage = restart && cursor.isEmpty && requests == 1 && !probe && !stalled
            accepted = result
            return Batch(items:merged,next:result.next)
        }
        guard valid() else { return nil }
        if page.error != nil { return false }
        guard let accepted else { return nil }
        if restart { received.removeAll(keepingCapacity:true) }
        if thread { offsets.commit(consumed) }
        received.formUnion(accepted.items.map(\.id))
        trail = pending
        blocked = nil
        accept(accepted,restart,firstPage)
        if probe,valid() {
            return await fetch(page,reset:false,subject:subject,root:root,sort:sort,scope:scope,
                               expectedCount:expectedCount,knownChildren:max(knownChildren,accepted.total ?? 0),
                               current:current,probes:probes+max(1,accepted.fetchedPages),
                               onScreen:onScreen,merge:merge,accept:accept)
        }
        if stalled {
            retryFromStart = true
            page.error = "评论分页没有前进，请重试以刷新列表。"
            return false
        }
        return true
    }
}

// One selected comment cursor per confirmed video and account. The initial request
// can outlive a tab change, but never feeds a reply thread or a different sort.
@MainActor @Observable final class VideoCommentPage {
    let translations = VideoCommentTranslations()
    let subject:Subject
    let session:HistoryScope
    private(set) var page = CursorPage<Remark>()
    private let paging = DiscussionPaging()
    private(set) var previewRequest:VideoCommentPreviewCache.Request?
    private let expectedCount:Int
    private let knownChildren:Int
    var readBlock:String? { paging.reason(subject,root:threadID,scope:session) }
    private(set) var positions:PlaybackCommentPositions
    var current:CommentScrollMemory.Session { positions.current }
    private(set) var authoritativeCount:Int?
    private(set) var replyTotal:Int?
    @ObservationIgnored private weak var threadOwner:VideoCommentPage?
    private var portraitCount = ReplyThreadPolicy.Count()
    private var portraitFloor:VideoCommentPolicy.Floor? {
        guard let threadID,let threadOwner,threadOwner.subject == subject,threadOwner.session == session,
              !threadOwner.confirmed.deleted(threadID) else { return nil }
        return .init(subject:subject,root:threadID,scope:session)
    }
    // The portrait header and the thread row read the same receipts. The
    // remote page can predate a local removal or include a freshly sent row.
    func portraitTotal(loaded:Int? = nil) -> Int? {
        guard let floor = portraitFloor,let threadID,let writes = threadOwner?.confirmed else { return nil }
        let rows = loaded ?? writes.replies(selected.items,root:threadID,includeSends:true).count
        return portraitCount.current(floor,balance:writes.replyBalance(threadID),loaded:rows)
    }
    private(set) var confirmed:CommentWritePolicy
    private var pendingRemovals = VideoCommentPolicy.Removals()
    private var reactions = VideoCommentPolicy.Reactions()
    @ObservationIgnored fileprivate var samples = VideoCommentPolicy.Samples()
    func clearSamples() { samples = .init() }
    func pendingReaction(_ id:String) -> CommentWritePolicy.Reaction? { reactions.value(id) }
    fileprivate func reacting(_ id:String) -> Bool {
        pendingReaction(id) != nil || VideoCommentPreviewCache.shared.reacting(id,elsewhere:self)
    }
    fileprivate func beginReaction(_ row:CommentPreview,root:String?,positive:Bool) -> VideoCommentPolicy.Reactions.Ticket? {
        guard threadID == nil,!removingReply(row.id),!reacting(row.id),
              root.map({ !removingReply($0) }) ?? true else { return nil }
        return reactions.begin(row,root:root,positive:positive,writes:confirmed)
    }
    fileprivate func endReaction(_ ticket:VideoCommentPolicy.Reactions.Ticket) { reactions.end(ticket) }
    fileprivate func confirmReaction(_ ticket:VideoCommentPolicy.Reactions.Ticket,share:Bool) -> Bool {
        var writes = confirmed
        guard reactions.confirm(ticket,writes:&writes) else { return false }
        apply(writes,delta:0)
        if share { VideoCommentPreviewCache.shared.reacted(ticket,from:self) }
        return true
    }
    func receiveReaction(_ ticket:VideoCommentPolicy.Reactions.Ticket) {
        var writes = confirmed
        guard !removingReply(ticket.reply),pendingReaction(ticket.reply) == nil,
              ticket.apply(to:&writes) else { return }
        apply(writes,delta:0)
    }
    func pendingDeletion(_ id:String) -> Bool { pendingRemovals.contains(id) }
    fileprivate func removingReply(_ id:String) -> Bool {
        pendingDeletion(id) || VideoCommentPreviewCache.shared.deleting(id,elsewhere:self)
    }
    fileprivate func beginRemoval(_ row:Remark,under parent:Remark?) -> VideoCommentPolicy.Removals.Ticket? {
        guard !removingReply(row.id),!reacting(row.id) else { return nil }
        return pendingRemovals.begin(row,under:parent,writes:confirmed)
    }
    fileprivate func endRemoval(_ ticket:VideoCommentPolicy.Removals.Ticket) {
        pendingRemovals.end(ticket)
    }
    private func currentParent(_ parent:Remark?) -> Remark? {
        parent.map { original in
            selected.items.first(where:{ $0.id == original.id }) ??
                page.items.first(where:{ $0.id == original.id }) ?? original
        }
    }
    func receiveDeletion(_ ticket:VideoCommentPolicy.Removals.Ticket,under parent:Remark?) {
        guard threadID == nil else { return }
        var writes = confirmed
        guard let delta = ticket.apply(under:currentParent(parent),writes:&writes) else { return }
        retainReading(after:ticket)
        apply(writes,delta:delta)
    }
    private func retainReading(after ticket:VideoCommentPolicy.Removals.Ticket) {
        guard threadID == nil else { return }
        for cursor in [current,positions.session(wide:true)] {
            cursor.layout.removed(ticket.id,under:ticket.root)
        }
    }
    fileprivate func confirmRemoval(_ ticket:VideoCommentPolicy.Removals.Ticket,under parent:Remark?) -> Bool {
        var writes = confirmed
        let live = currentParent(parent)
        guard let delta = pendingRemovals.confirm(ticket,under:live,writes:&writes) else { return false }
        retainReading(after:ticket)
        apply(writes,delta:delta)
        VideoCommentPreviewCache.shared.removed(ticket,under:live,from:self)
        return true
    }
    private var headers:[Int:VideoCommentHeaderPolicy] = [:]
    var header:VideoCommentHeaderPolicy? { headers[current.sort] }
    func updateCard(_ vote:DynamicVote) {
        let keys = headers.keys.filter { headers[$0]?.card?.voteID == vote.voteID }
        for key in keys { headers[key]?.card = vote }
    }
    func displayCount(aid:Int,scope:HistoryScope,detail:Int?) -> Int? {
        VideoCommentPolicy.count(authoritative:authoritativeCount,detail:detail,
            sameSubject:threadID == nil && subject == Subject(id:String(aid),type:1) && session == scope)
    }
    private func accept(_ result:VideoCommentBatch,reset:Bool,started:UInt) {
        if reset || result.header != nil { headers[current.sort] = result.header }
        if threadID != nil {
            if reset { replyTotal = nil }
            if let total = result.total { replyTotal = max(total,replyTotal ?? 0) }
        }
        if threadID == nil,let total = result.total {
            // The service count includes nested replies. CursorPage already
            // deduplicated pinned and ordinary rows before this callback.
            if started != confirmed.revision,let count = authoritativeCount {
                authoritativeCount = max(selected.items.count,count)
            } else {
                authoritativeCount = max(total,selected.items.count,reset ? 0 : (authoritativeCount ?? 0))
            }
        }
        if reset { previewRevision &+= 1; clearSamples() }
    }
    fileprivate func apply(_ writes:CommentWritePolicy,delta:Int) {
        guard writes.matches(subject,session) else { return }
        let before = confirmed.revision
        confirmed = writes
        replyDrafts.removeDeleted(writes)
        guard threadID == nil else { return }
        // The hot tablet preview and currently selected sort can coexist.
        // Keep both in sync even when the write came from a detail sheet.
        page.items = writes.main(page.items,includeSends:true,started:before)
        if let secondary { secondary.items = writes.main(secondary.items,includeSends:true,started:before) }
        if before != writes.revision { previewRevision &+= 1; clearSamples() }
        if let count = authoritativeCount ?? (expectedCount > 0 ? expectedCount : nil) {
            if delta > 0 { authoritativeCount = min(Int.max-1,count)+1 }
            if delta < 0 { authoritativeCount = max(0,count-1) }
        }
    }
    let commentDraft:VideoReplyDraft
    func portraitReplyDraft(_ root:String,privateMode:Bool) -> VideoReplyDraft {
        guard let key = ReplyThreadPolicy.DraftKey(subject:subject,scope:session,root:root,target:root,
                  viewer:session.primary,privateMode:privateMode),!confirmed.deleted(root) else { return VideoReplyDraft() }
        return replyDrafts.open(key)
    }
    fileprivate let replyDrafts:VideoReplyDrafts
    let beganPrivately:Bool
    private(set) var secondary:CursorPage<Remark>?
    var selected:CursorPage<Remark> { secondary ?? page }
    // When newest is the default, no hot page has been requested yet.
    // Preview the selected rows without issuing a second network read.
    var previewCursor:CursorPage<Remark> {
        if current.sort == 0,!page.started,!page.busy { return selected }
        return page
    }
    var previewTitle:String { previewCursor === page ? "热门评论" : "最新评论" }
    let threadID:String?
    var previewRevision = 0
    init(aid:Int,session:HistoryScope,threadID:String? = nil,expectedCount:Int = 0,knownChildren:Int = 0,
         draft:VideoReplyDraft? = nil,parent:VideoCommentPage? = nil,
         retainingDraftsFrom previous:VideoCommentPage? = nil) {
        let subject = Subject(id:String(aid),type:1)
        let privacy = UserDefaults.standard.bool(forKey:"privateMode")
        beganPrivately = privacy
        if let previous,threadID == nil,previous.threadID == nil,draft == nil,parent == nil,
           ReplyThreadPolicy.DraftVersion.sharesMainPage(previous.subject,scope:previous.session,
               privateMode:previous.beganPrivately,with:subject,session:session,privacy:privacy) {
            // The previous request can still be unwinding. Do not copy its
            // cursors, import tickets or editor callbacks to the new page.
            previous.commentDraft.open()
            previous.replyDrafts.reopen()
            commentDraft = previous.commentDraft
            replyDrafts = previous.replyDrafts
        } else {
            commentDraft = draft ?? VideoReplyDraft()
            replyDrafts = VideoReplyDrafts()
        }
        self.threadID = threadID
        self.subject = subject
        self.session = session
        self.confirmed = CommentWritePolicy(subject:subject,scope:session)
        self.expectedCount = max(0,expectedCount)
        self.knownChildren = max(0,knownChildren)
        var initial = PlaybackCommentPositions(aid:aid)
        let preferred = UserDefaults.standard.integer(forKey:VideoCommentPolicy.MainOrder.preference)
        initial.select(VideoCommentPolicy.MainOrder.initial(preferred:preferred,thread:threadID != nil))
        self.positions = initial
        if let threadID {
            secondary = CursorPage()
            threadOwner = parent
            if let floor = portraitFloor,let parent {
                let balance = parent.confirmed.replyBalance(threadID)
                portraitCount.enter(floor,declared:self.knownChildren,balance:balance)
            }
        }
        else {
            if initial.current.sort != 1 { secondary = CursorPage() }
            VideoCommentPreviewCache.shared.register(self)
        }
    }
    func select(_ sort:Int) {
        guard VideoCommentPolicy.supports(sort,thread:threadID != nil),current.sort != sort else { return }
        clearSamples()
        previewRequest = nil
        // Retain the hot preview for tablet while viewing another sort. On
        // returning to it, never reuse a request that belonged to an old visit.
        if sort == 1 { page = CursorPage(); secondary = nil }
        else { secondary = CursorPage() }
        headers[sort] = nil
        replyTotal = nil
        if let floor = portraitFloor,let threadID,let parent = threadOwner {
            portraitCount.report(nil,in:floor,reset:true,started:parent.confirmed.replyBalance(threadID))
        }
        positions.select(sort)
    }
    @discardableResult
    func fetch(_ reset:Bool,children:Int = 0,stillCurrent:() -> Bool = { true }) async -> Bool? {
        let cursor = selected
        let origin = current
        guard !Task.isCancelled,!cursor.busy,stillCurrent() else { return nil }
        let cache = VideoCommentPreviewCache.shared
        let preview = !reset && !cursor.started && cursor.error == nil && cursor.items.isEmpty && readBlock == nil
        let mayReplace = threadID == nil && (reset || !cursor.started || cursor.error != nil)
        let ticket = mayReplace ? cache.begin(subject,scope:session,sort:origin.sort,preview:preview) : nil
        if preview { previewRequest = ticket }
        var replaced = false
        var fresh:VideoCommentBatch?
        let started = confirmed.revision
        let entry = portraitFloor
        let balance = threadID.flatMap { threadOwner?.confirmed.replyBalance($0) } ?? 0
        let outcome = await paging.fetch(cursor,reset:reset,subject:subject,root:threadID,sort:origin.sort,
            scope:session,expectedCount:authoritativeCount ?? expectedCount,knownChildren:max(knownChildren,children),
            current:{ current === origin && selected === cursor && entry == portraitFloor && stillCurrent() },
            onScreen:{
                if let threadID {
                    return (threadOwner?.confirmed ?? confirmed).replies(cursor.items,root:threadID,includeSends:true)
                }
                return cursor.items
            },
            merge:{ rows,restart in
                if let threadID { return (threadOwner?.confirmed ?? confirmed).replies(rows,root:threadID,includeSends:false) }
                return confirmed.main(rows,includeSends:restart,started:started)
            },
            accept:{ response,restart,firstPage in
                accept(response,reset:restart,started:started)
                if let entry { portraitCount.report(response.total,in:entry,reset:restart,started:balance) }
                replaced = replaced || restart
                if firstPage,!confirmed.hasWrites { fresh = response }
            })
        if let ticket {
            if previewRequest == ticket { previewRequest = nil }
            cache.finish(ticket,replaced:replaced,first:outcome == true ? fresh : nil)
        }
        if current === origin,selected === cursor,readBlock != nil || header?.disabled == true {
            cache.invalidate(subject)
        }
        return outcome
    }
    func load() async {
        let cursor = selected
        guard !cursor.started,!cursor.busy,cursor.error == nil else { return }
        await fetch(false)
    }
    func refreshInline(stillCurrent:() -> Bool) async -> Bool? {
        guard threadID == nil else { return nil }
        return await fetch(true,stillCurrent:stillCurrent)
    }
}

// Remember the offset in SwiftUI points for this particular subject and sort.
// A delayed callback must carry the session that produced it.
struct RelatedScrollTarget:Hashable {
    let id = UUID()
    let key:String?
    let offset:Double
    init?(anchor:RelatedRowAnchor,items:[Media]) {
        // Use the actual scroll offset if the same row stayed in place. If the
        // source has changed, locate the part by identity, never by BV alone.
        guard !anchor.bvid.isEmpty,let index = anchor.indexAfterReorder(items) else { return nil }
        key = index != anchor.listIndex ? anchor.key : nil
        offset = max(0,anchor.offset)
    }
}

// VideoCommentLayoutSwitchUiTest.kt. Measure rows relative to the comment
// content, independent of both the moving player and the system safe area.
private struct CommentOwnerKey:EnvironmentKey {
    static let defaultValue:UUID? = nil
}
private extension EnvironmentValues {
    var commentOwner:UUID? {
        get { self[CommentOwnerKey.self] }
        set { self[CommentOwnerKey.self] = newValue }
    }
}
private struct CommentRowBounds:PreferenceKey {
    struct Value:Equatable {
        var rows:[CommentLayoutPolicy.Row] = []
        var owner:UUID?
        var shown:[String] = []
        var revision:UInt?
    }
    static let defaultValue = Value()
    static func reduce(value:inout Value,nextValue:() -> Value) {
        let next = nextValue()
        value.rows.append(contentsOf:next.rows)
        if let owner = next.owner {
            value.owner = owner
            value.shown = next.shown
            value.revision = next.revision
        }
    }
}
private enum CommentSpace:Hashable { case content }

// TabletVideoLayout: the floor belongs to the comments column. Keep the
// main list mounted beneath it so the video and companion pane remain live.
private struct SideReplyColumn:EnvironmentKey {
    static let defaultValue = false
}
private extension EnvironmentValues {
    var sideReplyColumn:Bool {
        get { self[SideReplyColumn.self] }
        set { self[SideReplyColumn.self] = newValue }
    }
}
private struct SideReplyContent:PreferenceKey {
    @MainActor final class Panel {
        let id:UUID
        let view:AnyView
        init(_ id:UUID,_ view:some View) {
            self.id = id
            self.view = AnyView(view)
        }
    }
    static let defaultValue:Panel? = nil
    static func reduce(value:inout Panel?,nextValue:() -> Panel?) {
        if let next = nextValue() { value = next }
    }
}

struct DiscussionPosition:ViewModifier {
    let memory:VideoCommentPage?
    let section:Int
    let mediaKey:String
    var related:RelatedScrollTarget? = nil
    var pane:InlinePlayerPane? = nil
    var wide = false
    @State private var coveredByFloor:UUID?
    private var commentHost:PlaybackCommentPositions.Host { .init(wide:wide,hasPane:pane != nil) }
    var reading:DetailReadingHost? = nil
    var holdInline = false
    var allowRefresh = false
    var tabTarget:VideoCommentPolicy.TabTaps.Target? = nil
    var tabReturn:VideoCommentPolicy.TabTaps.Request? = nil
    var mouseEnabled = false
    @State private var mouseLease:UUID?
    @State private var wheel = DetailMousePolicy.Wheel()
    @State private var readingMount = DetailReadingMount()
    @State private var position = ScrollPosition(edge:.top)
    @State private var scrolling:Destination?
    @State private var touchingComments = false
    @State private var lease = DetailScrollLease()
    private var attached:UUID? { lease.owner }
    @State private var mounted:Destination?
    @State private var queuedRelated:RelatedScrollTarget?
    @State private var previousSession:CommentScrollMemory.Session?
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var token:Int?
    @State private var commentOwner:UUID?
    @State private var panelWidth = 0
    @Environment(\.displayScale) private var pixelScale
    @Environment(\.accessibilityReduceMotion) private var reduceReturn
    @AppStorage("reduceMotion") private var steadyReturn = false
    @AppStorage("videoBackToTop") private var backEnabled = true
    @State private var showBack = false
    private func updateBack(_ offset:Double,session:CommentScrollMemory.Session?) {
        let index = session?.layout.anchor?.index ?? 0
        let next = VideoCommentPolicy.backToTop(index:index,offset:offset,scale:Double(pixelScale))
        if showBack != next { showBack = next }
    }
    private func scrollToTop(_ destination:Destination,_ owner:UUID?,_ session:CommentScrollMemory.Session?) {
        guard owns(owner),mounted == destination,!holdInline,
              memory?.positions.session(commentHost) === session else { return }
        // Retire late restoration and drag completions. Keep the current
        // inline player height, independent of the list. The programmatic
        // scroll must not finish an interrupted pull-to-refresh gesture.
        lease.touch(owner)
        readingMount.touch(owner)
        session?.layout.touch(commentOwner)
        pane?.motion.holdForNavigation()
        pull.reset()
        scrolling = nil
        token = nil
        store(0,session:session)
        showBack = false
        withAnimation(reduceReturn || steadyReturn ? nil : .easeOut(duration:0.24)) {
            if let pane,pane.travel > 0 { position.scrollTo(y:CGFloat(pane.travel)) }
            else { position.scrollTo(edge:.top) }
        }
    }
    @ViewBuilder private func backButton(_ destination:Destination,_ owner:UUID?,
                                         _ session:CommentScrollMemory.Session?) -> some View {
        if backEnabled,showBack,mounted == destination,section == 0 || section == 1,
           pane != nil || (session != nil && section == 1) {
            Button {
                scrollToTop(destination,owner,session)
            } label: {
                Image(systemName:"arrow.up.to.line")
                    .font(.body.weight(.semibold)).frame(width:44,height:44)
                    .background(.regularMaterial,in:Circle())
                    .shadow(color:.black.opacity(0.1),radius:4,y:2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(section == 1 ? "回到评论顶部" : "回到简介顶部")
            .accessibilityIdentifier(section == 1 ? "video-comment-back-top" : "video-intro-back-top")
            .padding(.trailing,20).padding(.bottom,12)
        }
    }
    private struct RefreshRequest:Identifiable {
        let id = UUID()
        let lease:UUID
        let destination:Destination
    }
    @State private var pull = InlineCommentRefreshPolicy()
    @State private var refreshing:RefreshRequest?
    @State private var refreshHint:String?
    @State private var interruptedList:InlineScrollBookmark?
    @State private var deferredMount:UUID?
    @State private var deferredFrames:DetailReadingFrames?
    @State private var frozenInline = false
    @State private var motionRevision = 0
    @State private var dragFrame:InlineScrollFrame?
    private struct GeometrySample:Equatable {
        let position:CommentLayoutPolicy.Sample?
        let frame:InlineScrollFrame?
        init(_ value:ScrollGeometry) {
            let width = Double(value.containerSize.width)
            frame = InlineScrollFrame(width:width,height:Double(value.containerSize.height),
                top:Double(value.contentInsets.top),bottom:Double(value.contentInsets.bottom))
            position = CommentLayoutPolicy.Sample(signed:Double(value.contentOffset.y + value.contentInsets.top),
                                                   width:width)
        }
    }

    private var refreshEnabled:Bool {
        allowRefresh && !holdInline && section == 1 && pane != nil && memory != nil
    }
    private var pullEnabled:Bool {
        refreshEnabled && refreshing == nil && memory?.selected.busy == false &&
            InlineCommentRefreshPolicy.expanded(pane?.progress ?? 1)
    }
    private func retireRefresh() {
        wheel.cancel()
        pull.reset()
        refreshing = nil
        refreshHint = nil
    }
    private func interruptMouse() {
        if wheel.ticket != nil { pull.reset() }
        wheel.cancel()
        guard let id = mouseLease else { return }
        mouseLease = nil
        guard owns(id) else { return }
        pane?.motion.holdForNavigation()
        scrolling = nil
        touchingComments = false
        token = nil
        dragFrame = nil
        pull.reset()
    }
    private func mouse(_ event:DetailMouseEvent,lease id:UUID?,destination:Destination,
                       session:CommentScrollMemory.Session?) {
        guard let id,let pane,owns(id),mounted == destination,!holdInline,!frozenInline,
              memory?.positions.session(commentHost) === session else { return }
        switch event {
        case .press:
            if wheel.ticket != nil { wheel.cancel(); pull.reset() }
        case .wheel:
            if pullEnabled,mouseLease == nil { wheel.event(pressed:false) }
        case .begin(let y):
            mouseLease = id
            lease.touch(id)
            readingMount.touch(id)
            session?.layout.touch(commentOwner)
            touchingComments = session != nil
            scrolling = destination
            dragFrame = nil
            token = pane.motion.begin(id,at:y,engine:pane.engine)
            refreshPhase(.tracking,offset:y,lease:id,destination:destination)
        case .pull(let y):
            if mouseLease == id,scrolling == destination { pull.observe(offset:y,allowed:pullEnabled) }
        case .release(let y,let speed):
            guard mouseLease == id,scrolling == destination,let token else { return }
            if let list = pane.motion.follow(token,y:max(0,y)) { store(list,session:session) }
            pane.motion.release(token,speed:speed)
            refreshPhase(.decelerating,offset:y,lease:id,destination:destination)
        case .finish(let y):
            guard mouseLease == id,scrolling == destination,let token else { interruptMouse(); return }
            mouseLease = nil
            touchingComments = false
            scrolling = nil
            self.token = nil
            pane.motion.finish(token,y:y,engine:pane.engine,reduced:pane.reduced) { result in
                store(result.listOffset,session:session)
                if abs(result.y-y) > 0.5 { position.scrollTo(y:CGFloat(result.y)) }
            }
        case .cancel:interruptMouse()
        }
    }
    private func requestRefresh(_ id:UUID?,destination:Destination) {
        guard let id,owns(id),mounted == destination,pullEnabled else { return }
        refreshHint = nil
        refreshing = RefreshRequest(lease:id,destination:destination)
    }
    private func refresh(_ request:RefreshRequest?) async {
        guard let request,let memory,let session = previousSession else { return }
        func current() -> Bool {
            refreshEnabled && refreshing?.id == request.id && owns(request.lease) &&
                mounted == request.destination && memory.positions.session(commentHost) === session
        }
        guard current(),!Task.isCancelled else { return }
        let outcome = await memory.refreshInline(stillCurrent:current)
        guard !Task.isCancelled,current() else { return }
        refreshing = nil
        if let outcome { refreshHint = outcome ? "刷新完成" : "评论刷新失败，请下拉重试" }
    }
    // Never swap out the scroll host or change its content inset for the
    // indicator. The first rows and the composer retain their identities.
    @ViewBuilder private var refreshIndicator:some View {
        if refreshEnabled {
            let label:String? = refreshing != nil ? "正在刷新评论…" :
                (pull.hint == .release ? "松手刷新" : (pull.hint == .pull ? "下拉刷新…" : refreshHint))
            if let label {
                HStack(spacing:6) {
                    if refreshing != nil,!steadyReturn,!reduceReturn { ProgressView().controlSize(.small) }
                    Text(label).font(.footnote.weight(.medium))
                }
                .padding(.horizontal,14).padding(.vertical,8)
                .background(.regularMaterial,in:Capsule())
                .padding(.top,8+CGFloat(pane?.remaining ?? 0))
                .allowsHitTesting(false)
                .accessibilityIdentifier("inline-comment-refresh")
            }
        }
    }
    private func refreshPhase(_ phase:ScrollPhase,offset:Double,lease id:UUID?,destination:Destination) {
        guard refreshEnabled,mounted == destination else { return }
        if phase == .tracking || phase == .interacting {
            pull.begin(offset:offset,collapse:pane?.progress ?? 1,allowed:pullEnabled,tracking:phase == .tracking)
            if phase == .interacting { pull.observe(offset:offset,allowed:pullEnabled) }
        } else if phase == .decelerating || phase == .idle {
            if pull.release(offset:offset,allowed:pullEnabled) { requestRefresh(id,destination:destination) }
        } else { pull.reset() }
    }
    private func suspendMotion(_ id:UUID?,destination:Destination,session:CommentScrollMemory.Session?) {
        guard let id,let pane,owns(id),mounted == destination else { return }
        if holdInline {
            // Invalidate a pending snap without issuing any play/pause intent.
            // A retained split view may not disappear when the player expands.
            pane.motion.holdForNavigation()
            // An idle list may be aligned by a row ID rather than points.
            // Never replace that alignment when no drag was interrupted.
            if scrolling == destination || touchingComments {
                interruptedList = InlineScrollBookmark(owner:id,offset:session?.offset ?? pane.motion.offset(section))
            }
            dragFrame = nil
            scrolling = nil
            touchingComments = false
            token = nil
        } else {
            defer { interruptedList = nil; deferredMount = nil; deferredFrames = nil }
            guard memory?.positions.session(commentHost) === session else { return }
            if let frames = deferredFrames,frames.owner == id {
                readingMount.measure(frames,host:reading,id:id,pane:pane,position:$position)
            }
            // A different layout can mount during a cancelled navigation.
            // Its own retained anchor takes precedence over the old points.
            if deferredMount == id {
                restorePosition(id,session:session)
            } else if let target = interruptedList?.target(id,travel:pane.travel) {
                position.scrollTo(y:CGFloat(target))
            }
        }
    }
    private func acceptsFrame(_ frame:InlineScrollFrame?,owner id:UUID?,destination:Destination,
                              session:CommentScrollMemory.Session?) -> Bool {
        guard let pane,let dragFrame,scrolling == destination,!dragFrame.accepts(frame) else { return true }
        guard owns(id),mounted == destination else { return false }
        // SwiftUI can report a keyboard or split-window correction as the
        // last delta of an old finger. Do not settle that into a pause.
        pane.motion.holdForNavigation()
        self.dragFrame = nil
        scrolling = nil
        touchingComments = false
        token = nil
        pull.reset()
        let bookmark = InlineScrollBookmark(owner:id,offset:session?.offset ?? pane.motion.offset(section))
        if let target = bookmark?.target(id,travel:pane.travel) { position.scrollTo(y:CGFloat(target)) }
        return false
    }
    private struct Destination:Equatable {
        let session:ObjectIdentifier?
        let commentHost:PlaybackCommentPositions.Host?
        let section:Int
        let key:String
        let readingScope:DetailReadingScope?
        let textSize:DynamicTypeSize
        let layout:InlineViewport?
        let restore:Int?
        let panelWidth:Int
    }
    private func store(_ y:Double,session:CommentScrollMemory.Session?) {
        readingMount.remember(y,host:reading,id:attached)
        pane?.motion.remember(y,section:section,owner:attached)
        if let memory,let session,memory.positions.session(commentHost) === session,
           session.layout.save(y,owner:commentOwner) {
            memory.positions.record(session,host:commentHost,owner:commentOwner,offset:y)
        }
        updateBack(y,session:session)
    }
    private func owns(_ id:UUID?) -> Bool {
        lease.owns(id) && (pane?.motion.owns(id) ?? true) &&
            (previousSession?.layout.owns(commentOwner) ?? true)
    }
    private func restoreIntro(_ target:RelatedScrollTarget?,id:UUID?) -> Bool {
        guard !frozenInline,section == 0,let pane,owns(id) else { return false }
        let fresh = target.map { pane.motion.takeRelated($0,owner:id) } ?? false
        guard lease.canRestore(id),scrolling == nil else { return true }
        if readingMount.restore(reading,id:id,pane:pane,position:$position) { return true }
        guard let target,fresh else { return false }
        if let key = target.key { position.scrollTo(id:key,anchor:.center) }
        else { position.scrollTo(y:CGFloat(target.offset+pane.travel)) }
        return true
    }
    private func restore(_ session:CommentScrollMemory.Session?,destination:Destination) async {
        guard !Task.isCancelled else { return }
        interruptMouse()
        mounted = nil
        retireRefresh()
        interruptedList = nil
        deferredMount = nil
        deferredFrames = nil
        dragFrame = nil
        queuedRelated = related
        scrolling = nil
        touchingComments = false
        token = nil
        let id:UUID
        if let pane { id = pane.motion.attach(pane.layout) }
        else { id = UUID() }
        lease.attach(id)
        readingMount.attach(reading,id,pane:pane)
        previousSession?.layout.detach(commentOwner)
        previousSession = session
        // Claim synchronously: an old task resuming after the yield must not
        // steal the cursor from the new pane. Expose it only after mounting.
        commentOwner = session?.layout.attach()
        // Rebind layout and the retained comment cursor before measuring the list.
        await Task.yield()
        guard !Task.isCancelled,owns(id),memory?.positions.session(commentHost) === session,
              session == nil || destination.panelWidth == panelWidth else { return }
        mounted = destination
        lease.mounted(id)
        if frozenInline,pane != nil {
            deferredMount = id
            return
        }
        restorePosition(id,session:session)
    }
    private func restorePosition(_ id:UUID,session:CommentScrollMemory.Session?) {
        guard owns(id),!frozenInline else { return }
        let offset = session?.offset ?? (pane?.motion.offset(section) ?? 0)
        let travel = pane?.travel ?? 0
        updateBack(offset,session:session)
        if restoreIntro(queuedRelated,id:id) { return }
        guard lease.canRestore(id),scrolling == nil else { return }
        // Preserve a numeric fallback for the composer and removed replies.
        if offset+travel > 0 {
            position.scrollTo(y:CGFloat(offset+travel))
        } else { position.scrollTo(edge:.top) }
    }
    func body(content:Content) -> some View {
        let session = memory?.positions.session(commentHost)
        let sideReplies = ReplyThreadPolicy.inline(wide:wide,section:section,hasPane:pane != nil,
                                                   hasList:session != nil)
        let destination = Destination(session:session.map { ObjectIdentifier($0) },
            commentHost:session == nil ? nil : commentHost,section:section,
            key:mediaKey,readingScope:reading?.content.scope,textSize:textSize,
            layout:pane?.layout,restore:pane?.motion.restoreRevision,
            panelWidth:panelWidth)
        let activeCommentOwner = mounted == destination ? commentOwner : nil
        let activeLease = attached
        let mouseOwner = mouseEnabled && pane != nil && mounted == destination && !holdInline &&
            !frozenInline && coveredByFloor == nil ? activeLease : nil
        let revision = motionRevision
        content.scrollPosition($position)
            .gesture(DetailMouseScroll(owner:mouseOwner,pull:pullEnabled,reduced:reduceReturn || steadyReturn) { event in
                mouse(event,lease:mouseOwner,destination:destination,session:session)
            })
            .onChange(of:mouseOwner) { _,next in
                if next == nil || mouseLease != nil && next != mouseLease { interruptMouse() }
            }
            .task(id:wheel.ticket) {
                guard let ticket = wheel.ticket,let mouseOwner else { return }
                do { try await Task.sleep(for:.milliseconds(DetailMousePolicy.Wheel.delay)) } catch { return }
                guard !Task.isCancelled,owns(mouseOwner),mounted == destination,ticket == wheel.ticket else { return }
                guard let y = wheel.take(ticket,enabled:pullEnabled,refreshing:refreshing != nil) else {
                    if scrolling == nil { pull.reset() }
                    return
                }
                if pull.release(offset:y,allowed:pullEnabled) {
                    requestRefresh(mouseOwner,destination:destination)
                }
            }
            .environment(\.sideReplyColumn,sideReplies)
            .environment(\.commentOwner,activeCommentOwner)
            .environment(\.detailReadingOwner,reading == nil ? nil : activeLease)
            .onPreferenceChange(CommentRowBounds.self) { value in
                guard let session,let activeCommentOwner,value.owner == activeCommentOwner else { return }
                Task { @MainActor in
                    guard !frozenInline,revision == motionRevision,
                          let memory,owns(activeLease),activeCommentOwner == commentOwner,
                          mounted == destination,destination.panelWidth == panelWidth,
                          memory.positions.session(commentHost) === session,
                          value.revision == memory.confirmed.revision else { return }
                    // A reply can be removed before this queued geometry reaches the main actor.
                    // Check the current page once, then evaluate the measured rows in constant time.
                    let selected = Set(memory.selected.items.map(\.id))
                    let shown = Set(value.shown)
                    if touchingComments || scrolling != nil { session.layout.touch(activeCommentOwner) }
                    let removing = session.layout.recoveringRemoval
                    let target = session.layout.measure(value.rows,owner:activeCommentOwner,order:value.shown) { key in
                        shown.contains(key) && selected.contains(key)
                    }
                    guard lease.canRestore(activeLease) || removing,
                          !touchingComments,scrolling == nil,mounted == destination else { return }
                    switch target {
                    case .none: break
                    case .reveal(let id): position.scrollTo(id:id,anchor:.top)
                    case .align(let y):
                        guard memory.positions.record(session,host:commentHost,owner:activeCommentOwner,offset:y) else { return }
                        pane?.motion.remember(y,section:section,owner:activeLease)
                        updateBack(y,session:session)
                        position.scrollTo(y:CGFloat(y + (pane?.travel ?? 0)))
                    }
                }
            }
            .task(id:destination) { await restore(session,destination:destination) }
            .onDisappear {
                interruptMouse()
                retireRefresh()
                interruptedList = nil
                deferredMount = nil
                deferredFrames = nil
                dragFrame = nil
                previousSession?.layout.detach(commentOwner)
                previousSession = nil
                commentOwner = nil
                pane?.motion.detach(attached)
                let old = attached
                lease.detach(old)
                readingMount.detach()
                queuedRelated = nil
                mounted = nil
                scrolling = nil
                token = nil
            }
            .onPreferenceChange(DetailFramesKey.self) { value in
                guard let activeLease,value.owner == activeLease else { return }
                Task { @MainActor in
                    guard revision == motionRevision,owns(activeLease) else { return }
                    if frozenInline { deferredFrames = value; return }
                    readingMount.measure(value,host:reading,id:activeLease,pane:pane,position:$position)
                }
            }
            .onChange(of:related?.id) {
                queuedRelated = related
                guard related != nil,mounted == destination else { return }
                _ = restoreIntro(related,id:activeLease)
            }
            .onChange(of:reading?.content) { old,new in
                guard !frozenInline,old?.scope == new?.scope,mounted == destination,owns(activeLease),
                      lease.canRestore(activeLease),scrolling == nil else { return }
                readingMount.restore(reading,id:activeLease,pane:pane,position:$position)
            }
            .scrollDisabled(holdInline || coveredByFloor != nil)
            .scrollBounceBehavior(allowRefresh ? .always : .automatic,axes:.vertical)
            .onChange(of:holdInline,initial:true) { _,held in
                guard frozenInline != held else { return }
                frozenInline = held
                motionRevision &+= 1
                suspendMotion(activeLease,destination:destination,session:session)
            }
            .onChange(of:refreshEnabled) { if !refreshEnabled { retireRefresh() } }
            .task(id:refreshing?.id) { await refresh(refreshing) }
            .task(id:refreshHint) {
                guard let hint = refreshHint else { return }
                try? await Task.sleep(for:.seconds(2))
                if !Task.isCancelled,refreshHint == hint { refreshHint = nil }
            }
            .onScrollPhaseChange { _,phase,context in
                guard mouseLease == nil,owns(activeLease),!holdInline,!frozenInline,mounted == destination else { return }
                let geo = context.geometry
                let frame = GeometrySample(geo).frame
                if phase != .tracking,phase != .interacting,
                   !acceptsFrame(frame,owner:activeLease,destination:destination,session:session) { return }
                let offset = Double(geo.contentOffset.y+geo.contentInsets.top)
                guard offset.isFinite else { return }
                if session != nil {
                    guard destination.panelWidth == panelWidth,
                          let sample = CommentLayoutPolicy.Sample(signed:offset,width:Double(geo.containerSize.width)),
                          panelWidth == 0 || sample.width == panelWidth else { return }
                }
                refreshPhase(phase,offset:offset,lease:activeLease,destination:destination)
                if phase == .idle || phase == .decelerating { wheel.cancel() }
                let y = max(0,offset)
                if session != nil {
                    touchingComments = phase == .tracking || phase == .interacting || phase == .decelerating
                }
                if phase == .tracking || phase == .interacting {
                    lease.touch(activeLease)
                    readingMount.touch(activeLease)
                    session?.layout.touch(commentOwner)
                }
                if phase == .interacting {
                    if pane != nil,frame == nil { return }
                    dragFrame = frame
                    scrolling = destination
                    if let pane { token = pane.motion.begin(attached,at:y,engine:pane.engine) }
                }
                guard owns(activeLease),scrolling == destination else { return }
                if phase == .decelerating,let pane,let token {
                    pane.motion.release(token,speed:Double(context.velocity?.dy ?? 0))
                }
                if phase == .idle {
                    scrolling = nil
                    defer { token = nil; dragFrame = nil }
                    guard let pane,let token else {
                        if self.pane == nil { store(y,session:session) }
                        return
                    }
                    pane.motion.finish(token,y:y,engine:pane.engine,reduced:pane.reduced) { result in
                        store(result.listOffset,session:session)
                        if abs(result.y-y) > 0.5 { position.scrollTo(y:CGFloat(result.y)) }
                    }
                }
            }
            .onScrollGeometryChange(for:GeometrySample.self) { geometry in
                GeometrySample(geometry)
            } action: { previous,reading in
                guard let sample = reading.position else { return }
                if let session {
                    guard destination.panelWidth == panelWidth,memory?.positions.session(commentHost) === session,
                          activeLease == nil || owns(activeLease) else { return }
                    // A stacked tablet can change column width without a
                    // window resize. Rebind the owner before accepting any
                    // offset measured against the replacement column.
                    if panelWidth != sample.width {
                        panelWidth = sample.width
                        return
                    }
                }
                let y = sample.y
                guard !holdInline,!frozenInline,owns(activeLease),mounted == destination,
                      acceptsFrame(reading.frame,owner:activeLease,destination:destination,session:session) else { return }
                if mouseOwner != nil,wheel.ticket != nil,mouseLease == nil,pullEnabled {
                    let offset = Double(sample.signed)
                    wheel.observe(offset)
                    if scrolling == nil,let prior = previous.position {
                        pull.begin(offset:Double(prior.signed),collapse:pane?.progress ?? 1,allowed:true,tracking:false)
                        pull.observe(offset:offset,allowed:true)
                    }
                }
                if refreshEnabled,scrolling == destination,mouseLease == nil {
                    pull.observe(offset:Double(sample.signed),allowed:pullEnabled)
                }
                if scrolling == nil {
                    updateBack(max(0,Double(y)-(pane?.travel ?? 0)),session:session)
                }
                guard scrolling == destination else { return }
                if let pane,let token {
                    if let list = pane.motion.follow(token,y:Double(y)) { store(list,session:session) }
                } else if pane == nil { store(Double(y),session:session) }
            }
            .overlay(alignment:.top) { refreshIndicator }
            .accessibilityActions {
                if pullEnabled,session?.offset == 0,scrolling == nil {
                    Button("刷新评论") { requestRefresh(activeLease,destination:destination) }
                }
            }
            .onChange(of:tabReturn) { _,request in
                // Do not replay old commands on remount. Intro is backed by
                // section 3 in a split pane and section 0 on a phone.
                guard let request,request.target == tabTarget,request.target.key == mediaKey,
                      pane != nil,refreshing == nil,coveredByFloor == nil,
                      request.target.cursor == session.map({ ObjectIdentifier($0) }),
                      request.target.tab == 1 ? section == 1 : (section == 0 || section == 3) else { return }
                scrollToTop(destination,activeLease,session)
            }
            .overlay(alignment:.bottomTrailing) { backButton(destination,activeLease,session) }
            .allowsHitTesting(coveredByFloor == nil)
            .accessibilityHidden(coveredByFloor != nil)
            .overlayPreferenceValue(SideReplyContent.self) { panel in
                if sideReplies,let panel {
                    panel.view
                        .id(panel.id)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(Color.paper)
                        .environment(\.sideReplyColumn,false)
                        .accessibilityIdentifier("video-inline-reply-floor")
                        .onAppear { coveredByFloor = panel.id }
                        .onDisappear { if coveredByFloor == panel.id { coveredByFloor = nil } }
                }
            }
    }
}

// Local editing and presentations must suppress the parent return gesture.
struct DetailCommentSuppression:PreferenceKey {
    static let defaultValue = false
    static func reduce(value:inout Bool,nextValue:() -> Bool) { value = value || nextValue() }
}

// ReplyComponents uses the selected reply, including in a nested thread.
// Keep the presentation outside both transient menu builders and never bind
// all rows in a discussion to one presenting selection.
struct BpxReplyMenuHost<Content:View>:View {
    let item:Remark
    let allowed:Bool
    let content:(Binding<BpxRowChoice?>?) -> Content
    @State private var bpxChoice:BpxRowChoice?
    var body:some View {
        content(allowed && item.canReply ? $bpxChoice : nil)
            .bpxRowPanel($bpxChoice,options:.comment(id:item.id,author:item.name,content:item.text))
            .onChange(of:item.id) { bpxChoice = nil }
            .onChange(of:allowed) { if !allowed { bpxChoice = nil } }
    }
}

// Only the scroll view that owns a reply list supplies its visible targets.
// A covered parent, comment preview or search result must not drive paging
// in a child sheet. Keep the viewport out of the row-building view.
private struct ReplyPagingKey:EnvironmentKey {
    static let defaultValue = VideoCommentPolicy.ThreadPaging.Viewport()
}
private extension EnvironmentValues {
    var replyPagingViewport:VideoCommentPolicy.ThreadPaging.Viewport {
        get { self[ReplyPagingKey.self] }
        set { self[ReplyPagingKey.self] = newValue }
    }
}
struct ReplyPagingHost:ViewModifier {
    var enabled = true
    @State private var viewport = VideoCommentPolicy.ThreadPaging.Viewport()
    func body(content:Content) -> some View {
        if enabled {
            content
                .environment(\.replyPagingViewport,viewport)
                .onScrollTargetVisibilityChange(idType:String.self,threshold:0.001) { ids in
                    viewport.visible = Set(ids)
                }
                .onScrollGeometryChange(for:Bool?.self) { geometry in
                    VideoCommentPolicy.ThreadPaging.Viewport.end(content:Double(geometry.contentSize.height),
                        viewport:Double(geometry.containerSize.height),bottom:Double(geometry.visibleRect.maxY))
                } action: { _,end in viewport.atEnd = end }
        } else { content }
    }
}

private struct ReplyPagingTrigger:View {
    typealias Paging = VideoCommentPolicy.ThreadPaging
    let owner:Paging.Owner?
    let window:Paging.Window?
    let load:(Paging.Window) async -> Void
    @Environment(\.replyPagingViewport) private var viewport
    @State private var paging = Paging()
    @State private var running:Paging.Window?
    private var demand:Paging.Window? {
        guard let owner else { return nil }
        // The request itself toggles busy and can move the footer. Only
        // invalidating the owning list should cancel an accepted read.
        if let running,running.owner == owner { return running }
        guard let window,window.owner == owner,window.nearEnd(viewport) else { return nil }
        return window
    }
    var body:some View {
        let next = demand
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .task(id:next) {
                guard let next else { return }
                // Allow new row geometry to replace the previous page's
                // end-of-list observation before chaining a short page.
                do { try await Task.sleep(for:.milliseconds(90)) } catch { return }
                guard !Task.isCancelled,demand == next,paging.claim(next) else { return }
                running = next
                defer { if running == next { running = nil } }
                await load(next)
            }
    }
}

// Only a live VideoCommentPage retains these. Never serialize unpublished
// text, picture handles or a reply target to defaults or the preview cache.
@MainActor @Observable final class VideoReplyDraft {
    private(set) var text = ""
    private(set) var mentions:[CommentMentionPolicy.Mention] = []
    var syncDynamic = false { didSet { if syncDynamic != oldValue { revision = UUID() } } }
    let attachments = PictureDraft()
    // Only this live draft knows the picker identifiers. Do not upload or
    // export them, and retain them across a reopened reply on the same video.
    private(set) var pictureAssets:[UUID:String] = [:]
    private(set) var pictureImport:UUID?
    var preparingPictures:Bool { pictureImport != nil || attachments.loading }
    func reservePictures(_ ticket:ReplyThreadPolicy.PictureSelection) -> Bool {
        guard !preparingPictures,pending == nil,session == ticket.session,
              attachments.photos.map(\.id) == ticket.existing else { return false }
        pictureImport = ticket.id
        return true
    }
    func releasePictures(_ id:UUID) {
        if pictureImport == id { pictureImport = nil }
    }
    func appendPicture(_ photo:DraftPhoto,asset:String?,batch:ReplyThreadPolicy.PictureSelection.Batch) -> Bool {
        guard pictureImport == batch.ticket.id,session == batch.ticket.session,
              pending == nil,batch.index != nil,!batch.expected.contains(photo.id),
              attachments.appendCommentSticker(photo,user:batch.ticket.scope.primary,expected:batch.expected)
        else { return false }
        if let asset,!asset.isEmpty { pictureAssets[photo.id] = asset }
        return true
    }
    func removePicture(_ id:UUID) {
        guard !preparingPictures,pending == nil else { return }
        attachments.remove(id)
        pictureAssets.removeValue(forKey:id)
    }
    private(set) var session = UUID()
    private var revision = UUID()
    private(set) var transfer:ReplyThreadPolicy.Posts.Entry?
    var pending:UUID? { transfer?.token }
    // The landscape panel and the detail editor can outlive one another.
    // Share cancellation only through this live draft, never via a post key
    // alone. Release the handle before sending the write to the service.
    @ObservationIgnored private var preparation:Task<Void,Never>?
    private var attempt = UUID()
    private var interrupted:ReplyThreadPolicy.Posts.Interruption?
    var interruption:ReplyThreadPolicy.Posts.Interruption? {
        guard let interrupted,interrupted.matches(version) else { return nil }
        return interrupted
    }
    func hideInterruption(_ token:UUID) {
        if interrupted?.token == token { interrupted = nil }
    }
    func sendButton(_ visit:UUID) -> ReplyThreadPolicy.Posts.SendButton {
        .init(visit:visit,attempt:attempt,draft:version)
    }
    // Private sessions never share a ledger. Keep the outcome on this
    // draft alone until the editor explicitly acknowledges the receipt.
    private(set) var localReceipt:ReplyThreadPolicy.Posts.Entry?
    var version:ReplyThreadPolicy.DraftVersion {
        .init(session:session,revision:revision,photos:attachments.photos.map(\.id))
    }
    var hasContent:Bool {
        ReplyThreadPolicy.DraftVersion.retained(text:text,pictures:attachments.photos.count,sync:syncDynamic)
    }
    func replace(_ next:String,oldEnd:Int? = nil) {
        guard !text.utf16.elementsEqual(next.utf16) else { return }
        mentions = CommentMentionPolicy.replacing(mentions,before:text,after:next,oldEnd:oldEnd)
        text = next
        revision = UUID()
    }
    func applyComposer(_ edit:BpxCommentFormatterPolicy.Draft,mentions restored:[CommentMentionPolicy.Mention],
                       expected:ReplyThreadPolicy.DraftVersion) -> Bool {
        guard pending == nil,session == expected.session,revision == expected.revision,
              restored.allSatisfy({ $0.matches(edit.text) }) else { return false }
        text = edit.text
        mentions = restored
        revision = UUID()
        return true
    }
    func insert(_ users:[CommentMentionPolicy.User],cursor:Int,expected:ReplyThreadPolicy.DraftVersion) -> Int? {
        guard version == expected,pending == nil,!users.isEmpty,users.allSatisfy({ $0.uid > 0 }),
              let edit = CommentMentionPolicy.inserting(users.map(\.name),in:text,cursor:cursor) else { return nil }
        let updated = CommentMentionPolicy.edited(mentions,before:text,after:edit.text,cursor:edit.cursor,selected:users)
        let start = edit.cursor - users.reduce(0) { $0 + $1.name.utf16.count + 2 }
        guard updated.filter({ $0.start >= start && $0.start < edit.cursor }).map(\.user) == users else { return nil }
        mentions = updated
        text = edit.text
        revision = UUID()
        return edit.cursor
    }
    func beginSend(_ token:UUID,sync:Bool,preparing task:Task<Void,Never>) -> Bool {
        guard pending == nil,localReceipt == nil,!preparingPictures,!task.isCancelled,
              let state = ReplyThreadPolicy.Posts.Phase.start(pictures:attachments.photos.count) else { return false }
        attempt = token
        preparation = task
        interrupted = nil
        transfer = .init(token:token,sync:sync,phase:state)
        return true
    }
    @discardableResult func stopPreparation(_ token:UUID) -> Bool {
        guard let preparation,transfer?.stop(token) == true else { return false }
        preparation.cancel()
        return true
    }
    func uploaded(_ count:Int,token:UUID) -> Bool {
        transfer?.uploaded(count,token:token) == true
    }
    func dispatch(_ token:UUID) -> Bool {
        guard preparation?.isCancelled == false,transfer?.dispatch(token) == true else { return false }
        preparation = nil
        return true
    }
    func finish(_ token:UUID,result:ReplyThreadPolicy.Posts.Phase? = nil,
                interruptedDraft:ReplyThreadPolicy.DraftVersion? = nil) {
        guard var entry = transfer,entry.token == token else { return }
        if let result {
            guard entry.phase == .posting,result.finished else { return }
            entry.phase = result
            localReceipt = entry
        } else if let interruptedDraft,entry.phase.canCancel {
            interrupted = .init(entry,draft:interruptedDraft)
        }
        preparation = nil
        transfer = nil
    }
    func acknowledge(_ entry:ReplyThreadPolicy.Posts.Entry) {
        if localReceipt == entry { localReceipt = nil }
    }
    func open() {
        if let pending { stopPreparation(pending) }
        session = UUID()
        pictureImport = nil
    }
    func clear() {
        open()
        preparation = nil
        interrupted = nil
        transfer = nil
        localReceipt = nil
        mentions = []
        syncDynamic = false
        text = ""
        revision = UUID()
        pictureAssets.removeAll()
        attachments.clear()
    }
    @discardableResult func complete(_ sent:ReplyThreadPolicy.DraftVersion,token:UUID,visible:Bool) -> Bool {
        guard transfer?.phase == .posting,
              sent.acceptsReceipt(current:version,loading:attachments.loading,visible:visible,expected:token,pending:pending)
        else { return false }
        clear()
        return true
    }
}

// CommentInputDialog: only the close control removes an image. Stage one
// selection at a time, keeping each accepted photo when the view disappears.
private struct VideoReplyPictures:View {
    typealias Ticket = ReplyThreadPolicy.PictureSelection
    private struct Selection {
        let items:[PhotosPickerItem]
        var batch:Ticket.Batch
        var failure:String?
    }
    let draft:VideoReplyDraft
    let subject:Subject
    let root,recipient:String?
    let current:() -> Bool
    @Environment(Library.self) private var library
    @AppStorage("privateMode") private var privacy = false
    @State private var showing = false
    @State private var picker:Ticket?
    @State private var importing:Selection?
    @State private var staged = PictureDraft()
    @State private var issue:String?
    private var tray:PictureDraft { draft.attachments }
    private var enabled:Bool {
        current() && !library.privacy.locked && !library.showLogin && draft.pending == nil &&
            library.account?.id == library.historyScope.primary && library.historyScope.primary > 0 &&
            (tray.owner == nil || tray.owner == library.account?.id)
    }
    private var completed:UUID? { staged.loading ? nil : importing?.batch.step }
    private func matches(_ ticket:Ticket,appended:[UUID] = []) -> Bool {
        enabled && ticket.accepts(scope:library.historyScope,viewer:library.account?.id,
            subject:subject,root:root,recipient:recipient,draft:draft.version,privacy:privacy,appended:appended)
    }
    private func present() {
        guard enabled,!draft.preparingPictures,!showing,
              let ticket = Ticket(scope:library.historyScope,viewer:library.account?.id,
                subject:subject,root:root,recipient:recipient,draft:draft.version,privacy:privacy) else { return }
        picker = ticket
        issue = nil
        showing = true
    }
    private func choose(_ items:[PhotosPickerItem],for ticket:Ticket?) {
        guard let ticket,ticket.id == picker?.id,!items.isEmpty,matches(ticket),
              draft.reservePictures(ticket) else { return }
        picker = nil
        let batch = Ticket.Batch(ticket:ticket,assets:draft.pictureAssets,selection:items.map(\.itemIdentifier))
        prepare(Selection(items:items,batch:batch))
    }
    private func prepare(_ selection:Selection) {
        let batch = selection.batch
        importing = selection
        guard let next = batch.index else {
            let added = batch.appended.count
            if let problem = selection.failure {
                issue = "已添加 \(added) 张，部分图片未能读取。\(problem)"
            } else if added < selection.items.count {
                issue = "已添加 \(added) 张。重复或超出 9 张的图片已跳过。"
            }
            cancel()
            return
        }
        staged.clear()
        staged.append([selection.items[next]],use:.comment,user:batch.ticket.scope.primary)
    }
    private func cancel() {
        showing = false
        picker = nil
        if let importing { draft.releasePictures(importing.batch.ticket.id) }
        importing = nil
        staged.clear()
    }
    private func insert(_ id:UUID) {
        guard var selection = importing,selection.batch.step == id,
              let index = selection.batch.index,!staged.loading else { return }
        let ticket = selection.batch.ticket
        guard matches(ticket,appended:selection.batch.appended),draft.pictureImport == ticket.id,
              staged.owner == ticket.scope.primary else { cancel(); return }
        var accepted:UUID?
        if let problem = staged.issue { selection.failure = problem }
        if let image = staged.photos.first,
           draft.appendPicture(image,asset:selection.items[index].itemIdentifier,batch:selection.batch) {
            accepted = image.id
        }
        guard selection.batch.advance(id,accepted:accepted) else { cancel(); return }
        prepare(selection)
    }
    private func thumbnail(_ image:DraftPhoto,index:Int) -> some View {
        ZStack(alignment:.topTrailing) {
            Group {
                if let preview = UIImage(data:image.preview) {
                    Image(uiImage:preview).resizable().scaledToFill()
                } else { Image(systemName:"photo") }
            }
            .frame(width:64,height:64).clipShape(.rect(cornerRadius:8))
            .accessibilityLabel("已选图片 \(index+1)")
            Button {
                guard enabled,!draft.preparingPictures,tray.photos.contains(where:{ $0.id == image.id }) else { return }
                draft.removePicture(image.id)
                issue = nil
            } label: {
                Image(systemName:"xmark.circle.fill").font(.title3).symbolRenderingMode(.palette)
                    .foregroundStyle(.white,.black.opacity(0.7)).frame(width:34,height:34)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(draft.preparingPictures || !enabled)
                .accessibilityLabel("移除第 \(index+1) 张图片")
        }
    }
    var body:some View {
        let captured = picker
        let count = tray.photos.count
        return VStack(alignment:.leading,spacing:5) {
            HStack {
                if count < PictureUse.comment.limit {
                    Button("配图 \(count)/9",systemImage:"photo.on.rectangle",action:present)
                        .disabled(!enabled || draft.preparingPictures)
                        .accessibilityIdentifier("video-comment-pick-images")
                } else { Text("已选 9/9 张图片") }
                if let batch = importing?.batch {
                    ProgressView("准备 \(batch.processed+1)/\(batch.indices.count)")
                    Button("停止添加",action:cancel)
                }
            }.font(.subheadline).buttonStyle(.borderless)
            if count > 0 {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:8) {
                        ForEach(Array(tray.photos.enumerated()),id:\.element.id) { index,image in
                            thumbnail(image,index:index)
                        }
                    }
                }
                Text("单张上限 15 MB，以静态 JPEG 发送。动图只保留第一帧。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
        }
        .privacySensitive()
        .photosPicker(isPresented:$showing,selection:Binding<[PhotosPickerItem]>(
            get:{ [] },set:{ choose($0,for:captured) }),maxSelectionCount:9,
            selectionBehavior:.ordered,matching:.images,preferredItemEncoding:.current)
        .onChange(of:completed) { if let completed { insert(completed) } }
        .onChange(of:enabled) { if !enabled { cancel() } }
        .onChange(of:privacy) { cancel() }
        .onChange(of:library.historyScope) { cancel() }
        .onDisappear(perform:cancel)
    }
}

// An unknown POST must never turn a refresh, app resume or sheet dismissal
// into another write. This button only unlocks the retained draft.
private struct CommentReceiptControl:View {
    let uncertain:Bool
    let sync:Bool
    let acknowledge:() -> Void
    @State private var asking = false
    var body:some View {
        Button(uncertain ? "已核对，保留草稿" : "知道了，保留草稿") {
            if uncertain { asking = true } else { acknowledge() }
        }
        .confirmationDialog("是否已核对发布结果？",isPresented:$asking,titleVisibility:.visible) {
            Button("已核对，仅解除发送限制",action:acknowledge)
            Button("继续等待",role:.cancel) {}
        } message: {
            Text(sync ? "评论或动态可能已经发布。解除限制后仍需手动点击发布，请勿重复发送。" :
                "这条评论可能已经发布。解除限制后仍需手动点击发布，请勿重复发送。")
        }
    }
}

// This sheet is a read-only view of the author's feed, never a repost,
// a delivery receipt, or a reason to clear a draft on their behalf.
private struct CommentDynamicLookupButton:View {
    let lookup:ReplyThreadPolicy.Posts.Lookup
    let current:() -> Bool
    @State private var presented = false
    var body:some View {
        if lookup.sync {
            Button("查看我的动态",systemImage:"rectangle.stack") {
                if current() { presented = true }
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("comment-post-dynamic-lookup")
            .sheet(isPresented:$presented) {
                CommentDynamicLookup(lookup:lookup,current:{ presented && current() }).id(lookup.token)
            }
        }
    }
}

private struct CommentDynamicLookup:View {
    typealias Lookup = ReplyThreadPolicy.Posts.Lookup
    let lookup:Lookup
    let current:() -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @State private var rows = [Lookup.Dynamic]()
    @State private var expanded = Set<String>()
    @State private var trail = VideoCommentPolicy.PageTrail()
    @State private var offset:String? = ""
    @State private var request:UUID? = UUID()
    @State private var issue:String?
    private var valid:Bool {
        current() && !library.privacy.locked && !library.showLogin && phase != .background &&
            lookup.dynamicFields(offset:"",scope:library.historyScope,viewer:library.account?.id,hidden:privacy) != nil
    }
    private func start(first:Bool) {
        guard valid,phase == .active,request == nil else { return }
        if first {
            rows.removeAll()
            expanded.removeAll()
            offset = ""
            trail = .init()
        }
        guard offset != nil else { return }
        issue = nil
        request = UUID()
    }
    private func read(_ id:UUID) async {
        defer { if request == id { request = nil } }
        func active() -> Bool {
            !Task.isCancelled && id == request && valid &&
                UserDefaults.standard.bool(forKey:"privateMode") == lookup.privacy
        }
        guard active(),let cursor = offset,
              let fields = lookup.dynamicFields(offset:cursor,scope:library.historyScope,
                                               viewer:library.account?.id,hidden:privacy) else { return }
        do {
            let response = try await Service.shared.scopedRequest(.getUserDynamicFeed,fields,scope:lookup.scope)
            guard active(),cursor == offset else { return }
            guard response["items"].isList,response["items"].list.count <= 100 else { throw Failure("动态列表格式异常") }
            var known = Set(rows.map(\.id))
            let additions = lookup.dynamics(response).filter { known.insert($0.id).inserted }
            rows.append(contentsOf:additions)
            let next = response["offset"].text
            let more = response["has_more"].exists ? response["has_more"].yes : !next.isEmpty
            guard more else { offset = nil; return }
            guard !next.trimmed.isEmpty,lookup.dynamicFields(offset:next,scope:library.historyScope,
                    viewer:library.account?.id,hidden:privacy) != nil,
                  trail.advance(from:["offset":cursor],to:["offset":next],grew:!additions.isEmpty,requests:1) != .stalled else {
                offset = nil
                issue = "没有收到可用的下一页位置，请重新查询。"
                return
            }
            offset = next
        } catch {
            if active() { issue = "暂时无法读取本页动态。当前草稿和发布状态已保留。" }
        }
    }
    private func row(_ item:Lookup.Dynamic) -> some View {
        VStack(alignment:.leading,spacing:7) {
            if item.date > 0 {
                Text(Date(timeIntervalSince1970:Double(item.date)),format:.dateTime.year().month().day().hour().minute().second())
                    .font(.caption).foregroundStyle(.secondary)
            }
            if item.sameVideo { Label("关联本视频",systemImage:"play.rectangle").font(.caption) }
            if !item.text.isEmpty { Text(verbatim:item.text).textSelection(.enabled) }
            Text("动态编号 " + item.id).font(.caption.monospacedDigit()).textSelection(.enabled)
            if !item.images.isEmpty {
                Button(expanded.contains(item.id) ? "收起图片" : "查看 \(item.images.count) 张图片") {
                    guard valid else { return }
                    if !expanded.insert(item.id).inserted { expanded.remove(item.id) }
                }.buttonStyle(.borderless)
                if expanded.contains(item.id) { PictureStrip(images:item.images) }
            }
        }
    }
    var body:some View {
        let job = request
        return NavigationStack {
            List {
                if valid {
                    Section {
                        if lookup.pictures > 0 { LabeledContent("本次提交图片",value:"\(lookup.pictures) 张") }
                        Text("这里只列出当前账号的动态。内容相同或关联同一视频，都不能确认本次同步成功。查询不会重发或解除发送限制。")
                    }
                    ForEach(rows) { row($0) }
                    if job != nil { ProgressView("正在查询我的动态") }
                    else {
                        if let issue { Text(issue).foregroundStyle(.secondary) }
                        else if rows.isEmpty { Text("已读取的页面没有当前账号的动态。").foregroundStyle(.secondary) }
                        if offset != nil { Button(issue == nil ? "继续查下一页" : "重试当前页") { start(first:false) } }
                        Button("从头查询") { start(first:true) }
                    }
                }
            }
            .privacySensitive()
            .navigationTitle("查看同步动态").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("返回草稿") { dismiss() } } }
        }
        .task(id:job) { if let job { await read(job) } }
        .onChange(of:valid,initial:true) {
            if !valid { request = nil; rows.removeAll(); expanded.removeAll(); dismiss() }
        }
    }
}

@MainActor private final class VideoReplyDrafts {
    typealias Key = ReplyThreadPolicy.DraftKey
    private var values:[Key:VideoReplyDraft] = [:]
    func open(_ key:Key) -> VideoReplyDraft {
        let value = values[key] ?? VideoReplyDraft()
        value.open()
        values[key] = value
        return value
    }
    func reopen() {
        for value in values.values { value.open() }
    }
    func removeDeleted(_ writes:CommentWritePolicy) {
        for key in values.keys.filter({ $0.removed { writes.deleted($0) } }) {
            values.removeValue(forKey:key)?.clear()
        }
    }
    func reset() {
        for value in values.values { value.clear() }
        values.removeAll()
    }
}

// The parent holds the navigation state only for OpenedThread.id.
// The reply draft can outlive that visit on the same video page.
@MainActor @Observable final class ReplyThreadVisitMemory {
    var visit:ReplyThreadPolicy.Visit
    let composer:VideoReplyDraft
    init(_ floor:VideoCommentPolicy.Floor,composer:VideoReplyDraft) {
        visit = .init(owner:floor)
        self.composer = composer
    }
}

// CommentSortFilterBar.kt. Keep the two primary choices directly reachable.
// The menu also lets the user set the starting mode for new videos without
// moving this page, clearing its draft, or reloading its current cursor.
private struct MainCommentSortBar:View {
    private typealias Mode = VideoCommentPolicy.MainOrder
    @Binding var sort:Int
    @AppStorage(VideoCommentPolicy.MainOrder.preference) private var preferred = VideoCommentPolicy.MainOrder.hot.rawValue
    @AppStorage("glass") private var glass = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var textSize
    private var current:String { Mode.allCases.first { $0.sort == sort }?.label ?? "回复最多" }
    private var defaultOrder:Binding<Int> {
        Binding(get:{ Mode(preferred:preferred).rawValue },set:{ preferred = Mode(preferred:$0).rawValue })
    }
    private var menu:some View {
        Menu {
            Picker("本视频排序",selection:$sort) {
                ForEach(Mode.allCases,id:\.rawValue) { mode in Text(mode.label).tag(mode.sort) }
                Text("回复最多").tag(2)
            }.pickerStyle(.inline)
            Divider()
            Picker("新视频默认排序",selection:defaultOrder) {
                ForEach(Mode.allCases,id:\.rawValue) { mode in Text(mode.label).tag(mode.rawValue) }
            }.pickerStyle(.menu)
        } label: {
            Image(systemName:"arrow.up.arrow.down.circle").frame(width:36,height:40)
        }
        .accessibilityLabel("评论排序").accessibilityValue(current)
        .accessibilityIdentifier("comment-sort")
    }
    var body:some View {
        HStack(spacing:4) {
            if sort == 2 || textSize.isAccessibilitySize {
                Text(current).font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
            } else {
                Picker("评论排序",selection:$sort) {
                    ForEach(Mode.allCases,id:\.rawValue) { mode in
                        Text(mode.label).tag(mode.sort).accessibilityLabel("切换至" + mode.label)
                    }
                }.pickerStyle(.segmented)
                .frame(width:CGFloat(Mode.slotWidth(glass:glass && !reduceTransparency))*2,height:40)
                .accessibilityIdentifier("video-comment-sort-tabs")
            }
            menu
        }
    }
}

struct Discussion: View {
    let subject: Subject
    var root: Remark? = nil
    var highlighted: Remark? = nil
    var replyViewport:ReplyThreadViewport? = nil
    var threadStart:MobileCommentPolicy.ThreadStart? = nil
    @State private var usedThreadStart = false
    @State private var removedHighlight = false
    @State private var location = VideoCommentPolicy.Entry()
    @State private var initialLocation:VideoCommentPolicy.Entry.Run?
    @State private var flash:VideoCommentPolicy.Entry.Key?
    private enum ReplyTop { static let head = "subreply-root-header" }
    private struct PageReading:Equatable {
        let anchor:ReplyThreadPolicy.PageAnchor
        let count:Int
        let motion:UInt
        let list:ListKey
        let cursor:ObjectIdentifier
    }
    @State private var pageReading:PageReading?
    @State private var replyTotal:Int?
    @State private var floorCount = ReplyThreadPolicy.Count()
    @State private var threadRefresh = 0
    @Environment(\.scenePhase) private var replyScene
    @AppStorage("showVideoDetailCommentCount") private var displayReplyCount = true
    @State private var threadReading:ReplyThreadPolicy.Reading?
    var seek: ((Double)->Void)? = nil
    var initial:VideoCommentPage? = nil
    var duration = 0
    var panel = false
    var picture = false
    var portrait:PortraitCommentVisit? = nil
    var portraitCurrent:(() -> Bool)? = nil
    private var deletedFloor:Bool { root.map { confirmed.deleted($0.id) } == true }
    private var canAct:Bool {
        guard !deletedFloor,portrait == nil || portraitCurrent?() == true else { return false }
        guard let dialogVisit else { return true }
        return dialogVisit.key.matches(floor) && dialogCurrent?() == true
    }
    var commentCreator = 0
    @State private var searchingComments = false
    private struct OpenedThread:Identifiable {
        let id = UUID()
        let row:Remark
        let list:ListKey
        let source:VideoCommentPage?
        let route:CommentAnchor?
        let privacy:Bool
        let memory:ReplyThreadVisitMemory?
    }
    // A live LocatedDiscussion already owns its sibling list. Removing
    // its highlight should leave that list mounted. After moving from the
    // tablet column to a sheet (or back), start directly at the known root
    // instead of sending a new request for a deleted child.
    private struct ThreadMount<Content:View>:View {
        @State private var routed:Bool
        private let content:(Bool) -> Content
        init(routed:Bool,@ViewBuilder content:@escaping (Bool) -> Content) {
            _routed = State(initialValue:routed)
            self.content = content
        }
        var body:some View { content(routed) }
    }
    @State private var openedThread:OpenedThread?
    @Environment(\.sideReplyColumn) private var sideReplyColumn
    private var inlineFloor:SideReplyContent.Panel? {
        guard sideReplyColumn,root == nil,let visit = openedThread,ownsThread(visit) else { return nil }
        return .init(visit.id,threadBody(visit,inline:true))
    }
    private var modalThread:Binding<OpenedThread?> {
        Binding(get:{ sideReplyColumn ? nil : openedThread },
                set:{ if !sideReplyColumn { openedThread = $0 } })
    }
    private func openThread(_ item:Remark,route:CommentAnchor? = nil) {
        guard canAct,!working,!picture,target == nil,openedThread == nil,!confirmed.deleted(item.id) else { return }
        if let route {
            guard !privateComments,route.subject == subject,String(route.root) == item.id,
                  !confirmed.deleted(String(route.target)),videoPage != nil else { return }
        }
        editing = false
        if let portrait { portrait.show(item) }
        else {
            let owner = VideoCommentPolicy.Floor(subject:subject,root:item.id,scope:library.historyScope)
            let memory = videoPage != nil && videoActions && !privateComments
                ? ReplyThreadVisitMemory(owner,composer:replyBody(item).value) : nil
            openedThread = .init(row:item,list:listKey,source:videoPage,route:route,privacy:privateComments,memory:memory)
        }
    }
    private func ownsThread(_ visit:OpenedThread) -> Bool {
        guard canAct,!picture,openedThread?.id == visit.id,visit.list == listKey,
              visit.source === videoPage,visit.privacy == privateComments,!library.privacy.locked,!library.showLogin,
              !confirmed.deleted(visit.row.id) else { return false }
        // A child may be deleted while reading its floor. Only removal of
        // the root invalidates the whole visit and its other replies.
        return true
    }
    private func threadBody(_ visit:OpenedThread,inline:Bool) -> some View {
        let jump:(Double)->Void = { time in
            guard ownsThread(visit) else { return }
            if !inline { openedThread = nil }
            seek?(time)
        }
        let routeAvailable = visit.route.map { !confirmed.deleted(String($0.target)) } ?? false
        return NavigationStack {
            ThreadMount(routed:routeAvailable) { routed in
                if ownsThread(visit) {
                    if routed,let route = visit.route,let source = visit.source {
                        LocatedDiscussion(anchor:route,parentComments:source,duration:duration,creator:commentCreator,
                                          seek:jump,threadMemory:visit.memory,knownRoot:visit.row)
                    } else {
                        LocatedReplyScroll { viewport in
                            let live = visit.source?.selected.items.first(where:{ $0.id == visit.row.id }) ?? visit.row
                            Discussion(subject:subject,root:live,replyViewport:viewport,seek:jump,
                                duration:duration,commentCreator:commentCreator,parentComments:visit.source,
                                threadMemory:visit.memory)
                        }
                    }
                }
            }
            .id(visit.id)
            .navigationTitle(routeAvailable ? "定位到的回复" : "评论详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if inline {
                    ToolbarItem(placement:.topBarLeading) {
                        Button("返回评论",systemImage:"chevron.backward") {
                            if openedThread?.id == visit.id { openedThread = nil }
                        }.accessibilityIdentifier("video-inline-reply-back")
                    }
                } else {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("完成") { if openedThread?.id == visit.id { openedThread = nil } }
                    }
                }
            }.destinations()
        }
    }
    @Environment(\.commentOwner) private var commentOwner
    @AppStorage("commentRep") private var rep = false
    @AppStorage("commentPreviewVisible") private var previewVisible = true
    @AppStorage("subReplyPreviewLikesEnabled") private var previewLikes = true
    @AppStorage("commentPreviewLimit") private var previewLimit = 3
    private struct PreviewValue {
        let rows:[CommentPreview]
        let created = ContinuousClock.now
        var fresh:Bool { ContinuousClock.now < created.advanced(by:.seconds(60)) }
    }
    @State private var previews:[PreviewKey:PreviewValue] = [:]
    @State private var previewRefused:HistoryScope?
    private struct PreviewKey:Hashable {
        let subject:Subject
        let root:String
        let scope:HistoryScope
        let sort:Int
        let count:Int
        let epoch:ObjectIdentifier
        let revision:Int
        let total:Int
        let seed:[CommentContent]
        // Equality includes the server sample. Keep dictionary lookup cheap
        // without hashing every message, mention and media field on every row.
        func hash(into hasher:inout Hasher) {
            hasher.combine(subject)
            hasher.combine(root)
            hasher.combine(scope)
            hasher.combine(sort)
            hasher.combine(count)
            hasher.combine(epoch)
            hasher.combine(revision)
            hasher.combine(total)
        }
    }
    private var previewRevision:Int { videoPage?.previewRevision ?? Int(truncatingIfNeeded:confirmed.revision) }
    private func previewKey(_ row:Remark) -> PreviewKey {
        PreviewKey(subject:subject,root:row.id,scope:library.historyScope,sort:sort,
            count:CommentPreview.target(limit:previewLimit,total:row.replies,existing:row.previews.count),
            epoch:ObjectIdentifier(page),revision:previewRevision,total:row.replies,seed:row.snippets)
    }
    private func rememberPreview(_ rows:[CommentPreview],for key:PreviewKey) {
        if previews.count >= 128,let oldest = previews.min(by:{ $0.value.created < $1.value.created }) {
            previews.removeValue(forKey:oldest.key)
        }
        previews[key] = PreviewValue(rows:rows)
    }
    private func loadPreview(_ item:Remark,key:PreviewKey) async {
        guard root == nil,previewVisible,canAct,!library.privacy.locked,item.previews.count < key.count,previews[key]?.fresh != true,
              previewRefused != key.scope,key == previewKey(item) else { return }
        func current() -> Remark? {
            guard !Task.isCancelled,canAct,previewVisible,!library.privacy.locked,!library.showLogin,!picture,root == nil,
                  !privateComments,previewRefused != key.scope,
                  !confirmed.deleted(key.root),let row = page.items.first(where:{ $0.id == key.root }),
                  key == previewKey(row) else { return nil }
            return row
        }
        let source = VideoCommentPolicy.Samples.Source(item)
        let shared = videoPage
        let owner = VideoCommentPolicy.Samples.Owner(subject:key.subject,scope:key.scope,sort:key.sort,
                                                      revision:key.revision,rules:commentRules)
        func reuse() -> Bool {
            guard let shared,shared === videoPage,owner.rules == commentRules,
                  let existing = shared.samples.get(source,owner:owner) else { return false }
            let rows = confirmed.supplements(existing,for:key.root)
            guard rows.count >= key.count else { return false }
            rememberPreview(rows,for:key)
            return true
        }
        let queue = CommentSampleRequests.shared
        guard current() != nil,!reuse(),await queue.acquire() else { return }
        defer { queue.release() }
        guard current() != nil,previews[key]?.fresh != true,!reuse() else { return }
        previews = previews.filter { $0.value.fresh }
        do {
            try Task.checkCancellation()
            let rows = try await Service.shared.previewReplies(key.subject,root:key.root,count:key.count)
            guard let live = current() else { return }
            let supplement = confirmed.supplements(rows,for:key.root).filter {
                VideoCommentPolicy.Preview.belongs($0.content,to:key.subject,root:key.root)
            }
            let merged = CommentPreview.merge(live.previews,with:supplement,excluding:key.root,limit:key.count)
            guard merged.count > live.previews.count else { return }
            if let shared,shared === videoPage,owner.rules == commentRules,VideoCommentPolicy.Samples.Source(live) == source {
                shared.samples.put(merged,for:source,owner:owner)
            }
            rememberPreview(merged,for:key)
        } catch {
            guard current() != nil else { return }
            if let code = (error as? Failure)?.code,[401,403,412,429,-101,-352,-412].contains(code) {
                previewRefused = key.scope
            }
            // The full thread remains independently accessible on a short-page error.
        }
    }
    @AppStorage(LocalCommentRules.storage) private var commentRules = Data()
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    @State private var undo: LocalCommentRules.Edit?
    @State private var showRules = false
    @State private var keyword: String?
    @State private var showKeyword = false
    private struct SummaryInput:Equatable {
        let list:ListKey
        let rules:LocalCommentRules
        let creator,viewer:Int
        let privacy:Bool
        let rows:[CommentProjectionPolicy.SummaryRow]
    }
    @State private var enhancedInput:SummaryInput?
    @State private var pins: [Wire] = []
    @State private var hiddenIDs = Set<String>()
    @State private var expanded = false
    @Environment(Library.self) private var library
    @AppStorage("subReplyThreadedEnabled") private var threadedPreference = false
    @AppStorage("reduceMotion") private var steadyReplies = false
    @Environment(\.accessibilityReduceMotion) private var reduceReplies
    @Environment(\.accessibilityReduceTransparency) private var clearReplies
    @Environment(\.displayScale) private var replyScale
    @State private var indentLimit = 2
    @State private var folds = ReplyThreadPolicy.Folds()
    private var foldContext:ReplyThreadPolicy.Folds.Context? {
        guard canStyleReplies,let root else { return nil }
        let target:String? = highlighted.flatMap { row in
            removedHighlight || removedInFloor.contains(row.id) || confirmed.deleted(row.id) ? nil : row.id
        }
        return .init(floor:.init(subject:subject,root:root.id,scope:library.historyScope),target:target)
    }
    @State private var departingStyle:Bool?
    @State private var requestedStyle:Bool?
    @State private var focusProgress = 0.0
    @State private var focusExit = false
    @State private var focusToken:UUID?
    @State private var focusBlur = false
    @State private var styleFeedback:UInt = 0
    private var canStyleReplies:Bool {
        dialogVisit == nil && root != nil && subject.type == 1 && (floor != nil || replyViewport != nil)
    }
    private var threading:Bool { canStyleReplies && (departingStyle ?? threadedPreference) }
    private var reduceStyle:Bool { reduceReplies || steadyReplies }
    private func finishStyle() {
        var transaction = Transaction(animation:nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            focusToken = nil
            requestedStyle = nil
            departingStyle = nil
            focusExit = false
            focusProgress = 0
        }
    }
    private func switchStyle() {
        guard canStyleReplies,!page.busy,!working,canAct else { return }
        let old = departingStyle ?? threadedPreference
        let next = !threadedPreference
        finishStyle()
        stopLocating(keepExcerpt:true)
        folds.resetStyle(in:foldContext)
        styleFeedback &+= 1
        if !reduceStyle,old != next {
            departingStyle = old
            requestedStyle = next
            focusExit = true
            let device = ProcessInfo.processInfo
            focusBlur = !device.isLowPowerModeEnabled && device.thermalState != .serious && device.thermalState != .critical
            focusToken = UUID()
        }
        threadedPreference = next
    }
    private func animateStyle(_ token:UUID?) async {
        guard let token,token == focusToken,requestedStyle == threadedPreference else { return }
        withAnimation(.timingCurve(0.32,0,0.67,0,duration:0.085)) { focusProgress = 1 }
        do { try await Task.sleep(for:.milliseconds(85)) } catch { return }
        guard !Task.isCancelled,token == focusToken,!reduceStyle else { return }
        departingStyle = nil
        focusExit = false
        // Allow the newly ordered list to lay out before springing into focus.
        do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
        guard !Task.isCancelled,token == focusToken,!reduceStyle else { return }
        let spring = Animation.interpolatingSpring(mass:1,stiffness:360,
            damping:2*0.92*sqrt(360.0),initialVelocity:0)
        withAnimation(spring) { focusProgress = 0 }
        do { try await Task.sleep(for:.milliseconds(560)) } catch { return }
        if !Task.isCancelled,token == focusToken { finishStyle() }
    }
    private var styleButton:some View {
        Button(action:switchStyle) {
            HStack(spacing:5) {
                Image(systemName:threadedPreference ? "list.bullet.indent" : "list.bullet")
                    .contentTransition(.symbolEffect(.replace))
                Text(threadedPreference ? "树状" : "经典").lineLimit(1)
            }
            .font(.subheadline.weight(.medium)).frame(minWidth:48,minHeight:48)
            .contentShape(.rect)
        }
        .disabled(page.busy || working || !canAct)
        .animation(reduceStyle ? nil : .easeOut(duration:0.16),value:threadedPreference)
        .accessibilityLabel("切换楼中楼评论样式")
        .accessibilityValue(threadedPreference ? "YouTube 树状" : "B 站经典")
        .accessibilityIdentifier("subreply_detail_style_toggle")
        .sensoryFeedback(.selection,trigger:styleFeedback)
    }
    private func nestedReply(_ node:ReplyThreadPolicy.Row,index:Int,shown:[Remark],filter:LocalCommentFilter,
                             display:ReplyThreadPolicy.Display) -> some View {
        let item = shown[node.source]
        let parent = node.parent.map { shown[$0].name }
        let annotation = node.parentText(parent,message:item.text,limit:indentLimit)
        let context = foldContext
        let cursor = page
        let collapsed = folds.collapsed(in:context).contains(node.id) && !display.expanded.contains(node.id)
        let action = ReplyBranchAction(row:node,collapsed:collapsed,toggle:{
            guard let context,context == foldContext,cursor === page,canAct,threading,!working,
                  focusToken == nil,!confirmed.deleted(node.id),
                  !library.privacy.locked,!library.showLogin else { return }
            stopLocating(keepExcerpt:true)
            folds.toggle(node.id,collapsed:collapsed,shown:display,in:context)
        })
        return ReplyThreadBranch(row:node,limit:indentLimit,collapsed:collapsed) {
            measuredComment(item,index:index,filter:filter,replyTo:annotation,tree:threading,
                            branch:node.descendants > 0 ? action : nil)
        }
        .background {
            if replyViewport != nil,threading {
                GeometryReader { proxy in
                    let rect = proxy.frame(in:.named(ReplyThreadFrames.Space.list))
                    Color.clear.preference(key:ReplyFramePreference.self,value:[
                        node.id:.init(index:index,top:Double(rect.minY),height:Double(rect.height))
                    ])
                }.allowsHitTesting(false)
            }
        }
        .modifier(ReplyRowFocus(index:index,tree:requestedStyle ?? threadedPreference,exiting:focusExit,
                              blur:focusBlur && !clearReplies && !reduceStyle,scale:Double(replyScale),
                              animatableData:focusProgress))
        .accessibilityIdentifier("subreply_detail_item_"+node.id)
    }
    @State private var sentReplies = VideoCommentPolicy.Sent()
    var parentComments:VideoCommentPage? = nil
    var threadMemory:ReplyThreadVisitMemory? = nil
    private var floorMemory:ReplyThreadVisitMemory? {
        guard replyViewport != nil,dialogVisit == nil,let threadMemory,!deletedFloor,
              threadMemory.visit.owns(floor,privateMode:privateComments) else { return nil }
        return threadMemory
    }
    var dialogVisit:VideoConversationPolicy.Visit? = nil
    var dialogCurrent:(() -> Bool)? = nil
    var dialogChange:((VideoConversationPolicy.Change) -> Void)? = nil
    @State private var conversation:VideoConversationPolicy.Visit?
    @Environment(\.videoReplySource) private var replySource
    @State private var replyExport:ExportVisit?
    @State private var visibilityTarget:CommentVisibilityPolicy.Target?
    private struct ExportVisit:Identifiable {
        let key:ListKey
        let reply:String
        let document:ReplySharePolicy.Document
        var id:UUID { document.id }
    }
    private var canExportReply:Bool {
        videoActions && canAct && !picture && !working && !library.privacy.locked && !privateComments
    }
    @State private var dialogFallback:[Remark] = []
    @State private var dialogOffsets = VideoConversationPolicy.Offsets()
    @State private var dialogTotal:Int?
    @State private var dialogDisabled = false
    @State private var childHeader:VideoCommentHeaderPolicy?
    private var inheritedHeader:VideoCommentHeaderPolicy? {
        guard let parentComments,parentComments.subject == subject,parentComments.session == library.historyScope else { return nil }
        return parentComments.header
    }
    private var pageHeader:VideoCommentHeaderPolicy? { videoPage?.header ?? childHeader }
    private var readBlock:String? {
        if let videoPage {
            if let message = videoPage.readBlock { return message }
        } else if let message = localPaging.reason(subject,root:root?.id,scope:library.historyScope) {
            return message
        }
        guard let parentComments,parentComments.subject == subject,
              parentComments.session == library.historyScope else { return nil }
        return parentComments.readBlock
    }
    private var inputDisabled:Bool {
        readBlock != nil || dialogDisabled || pageHeader?.disabled == true || inheritedHeader?.disabled == true ||
            root.map { confirmed.deleted($0.id) } == true
    }
    private var childHint:String { (pageHeader?.replyHint ?? "").or(inheritedHeader?.replyHint ?? "") }
    @ViewBuilder private var commentHeader:some View {
        if let page = videoPage,root == nil,let header = page.header {
            if !header.notice.isEmpty {
                Label(header.notice,systemImage:"info.circle").font(.footnote).foregroundStyle(.secondary)
            }
            if let card = header.card {
                VideoCommentVote(page:page,card:card,current:{ videoPage === page && canAct && !picture && !working })
                    .id(card.voteID)
            }
        }
    }
    @State private var removedInFloor = Set<String>()
    @Environment(\.dismiss) private var dismissConversation
    private var floor:VideoCommentPolicy.Floor? {
        guard let root,subject.type == 1,seek != nil else { return nil }
        return .init(subject:subject,root:root.id,scope:library.historyScope)
    }
    private var displayedRows:[Remark] {
        if dialogVisit != nil && !canAct { return [] }
        let source = dialogVisit != nil && page.items.isEmpty ? dialogFallback : page.items
        guard let root else { return source }
        let writes = confirmed
        var merged = writes.replies(source,root:root.id,includeSends:dialogVisit == nil)
        if sentReplies.pending(floor) {
            merged = writes.replies(sentReplies.rows(for:floor,after:merged),root:root.id,includeSends:false)
        }
        return removedInFloor.isEmpty ? merged : merged.filter { !removedInFloor.contains($0.id) }
    }
    private func openConversation(_ item:Remark,key:VideoConversationPolicy.Key) {
        guard canAct,canStyleReplies,!working,!picture,target == nil,conversation == nil,
              VideoConversationPolicy.Key(floor:floor,anchor:item) == key,
              displayedRows.contains(where:{ $0.id == item.id }) else { return }
        editing = false
        let local = confirmed.replies([],root:String(key.root),includeSends:true)
        conversation = .init(key:key,anchor:item,rows:displayedRows,sent:sentReplies.rows(for:floor,after:local))
    }
    private func ownsConversation(_ visit:VideoConversationPolicy.Visit) -> Bool {
        canAct && !picture && conversation?.id == visit.id && visit.key.matches(floor)
    }
    private func reflectConversation(_ change:VideoConversationPolicy.Change,from visit:VideoConversationPolicy.Visit) {
        guard ownsConversation(visit),let floor else { return }
        switch change {
        case .sent(let item):
            if changesOwner == nil { record(.sent(item,known:page.items.contains { $0.id == item.id }),under:root) }
            if !page.items.contains(where:{ $0.id == item.id }) { sentReplies.include(item,for:floor) }
        case .updated(let item):
            if changesOwner == nil { record(.reaction(item),under:root) }
            if let i = page.items.firstIndex(where:{ $0.id == item.id }) { page.items[i] = item }
            else if displayedRows.contains(where:{ $0.id == item.id }) { sentReplies.include(item,for:floor) }
        case .deleted(let id):
            if changesOwner == nil { record(.removed(id),under:root) }
            removedInFloor.insert(id)
            page.items.removeAll { $0.id == id }
            sentReplies.acknowledge([id],for:floor)
        }
    }
    private func conversationSheet(_ visit:VideoConversationPolicy.Visit) -> some View {
        NavigationStack {
            ScrollView {
                Discussion(subject:subject,root:root,seek:{ time in
                    guard ownsConversation(visit) else { return }
                    conversation = nil
                    seek?(time)
                },duration:duration,portrait:portrait,portraitCurrent:portraitCurrent,commentCreator:commentCreator,
                parentComments:parentComments,dialogVisit:visit,dialogCurrent:{ ownsConversation(visit) },
                dialogChange:{ reflectConversation($0,from:visit) })
                .id(visit.id)
            }
            .modifier(ReplyPagingHost())
            .navigationTitle("查看对话")
            .navigationBarTitleDisplayMode(.inline)
            .destinations()
        }
        .presentationDetents([.medium,.large])
        .presentationBackground(Color.paper)
    }
    private func loadConversation(_ visit:VideoConversationPolicy.Visit,reset:Bool) async {
        guard canAct,!privateComments,!working,!standalone.busy,target == nil else { return }
        let current = standalone
        await current.fetch(reset) { cursor in
            let previous = cursor["offset"]
            let batch = try await Service.shared.videoConversation(visit.key,offset:previous)
            try Task.checkCancellation()
            guard current === standalone,canAct,!privateComments,visit.id == dialogVisit?.id else {
                throw CancellationError()
            }
            var offsets = reset ? VideoConversationPolicy.Offsets() : dialogOffsets
            try offsets.accept(batch,after:previous)
            dialogOffsets = offsets
            dialogDisabled = dialogDisabled || batch.disabled
            if let total = batch.total { dialogTotal = total }
            if !batch.items.isEmpty { dialogFallback = [] }
            let rows = confirmed.replies(batch.items,root:root?.id ?? "",includeSends:false)
            return Batch(items:rows.filter { !removedInFloor.contains($0.id) },
                         next:batch.next.map { ["offset":$0] })
        }
    }
    @State private var standaloneChanges:CommentWritePolicy?
    private var changesOwner:VideoCommentPage? {
        if let host = portrait?.page ?? parentComments,host.threadID == nil,
           host.subject == subject,host.session == library.historyScope { return host }
        return videoPage
    }
    private var confirmed:CommentWritePolicy {
        if let host = changesOwner { return host.confirmed }
        if let standaloneChanges,standaloneChanges.matches(subject,library.historyScope) { return standaloneChanges }
        return CommentWritePolicy(subject:subject,scope:library.historyScope)
    }
    @discardableResult
    private func record(_ event:CommentWritePolicy.Change,under parent:Remark?) -> Bool {
        let host = changesOwner
        var writes = confirmed
        let before = writes.revision
        let live = parent.map { target in
            let roots = host?.selected.items ?? (root == nil ? page.items : [])
            return roots.first(where:{ $0.id == target.id }) ?? target
        }
        guard let delta = writes.record(event,under:live) else { return false }
        if let host { host.apply(writes,delta:delta) }
        else {
            standaloneChanges = writes
            if root == nil { page.items = writes.main(page.items,includeSends:true,started:before) }
        }
        return true
    }
    @State private var standalone = CursorPage<Remark>()
    @State private var localPaging = DiscussionPaging()
    private var page:CursorPage<Remark> { videoPage?.selected ?? standalone }
    @State private var localTranslation = VideoCommentTranslations()
    @AppStorage("privateMode") private var privateComments = false
    private var translationOwner:VideoCommentTranslations {
        if let page = portrait?.page ?? parentComments ?? videoPage,
           page.subject == subject,page.session == library.historyScope { return page.translations }
        return localTranslation
    }
    private var videoActions:Bool { subject.type == 1 && seek != nil }
    @ViewBuilder private func message(_ item:Remark,allowReply:Bool) -> some View {
        let owner = translationOwner
        let action:(()->Void)? = allowReply ? { beginReply(item) } : nil
        if videoActions,item.translationAvailable,!privateComments,
           let key = CommentTranslationPolicy.Key(subject:subject,reply:item.id,scope:library.historyScope) {
            let cached = owner.cache.values[key]
            let shown = cached?.visible == true ? (cached?.text ?? item.text) : item.text
            ReplyMessage(content:shown,duration:duration,seek:seek,reply:action).videoReadingText()
            CommentTranslateButton(key:key,session:owner,current:{ canAct && !working && !picture })
                .id(key)
        } else {
            ReplyMessage(content:item.text,duration:duration,seek:seek,reply:action)
                .videoReadingText(enabled:subject.type == 1).font(.body)
        }
    }
    @State private var localSort:Int?
    @State private var sortVisit = UUID()
    private var videoPage:VideoCommentPage? {
        guard highlighted == nil,let initial,initial.threadID == root?.id,initial.session == library.historyScope,
              initial.subject == subject else { return nil }
        return initial
    }
    private var sort:Int {
        videoPage?.current.sort ?? localSort ?? floorMemory?.visit.order ??
            VideoCommentPolicy.defaultSort(thread:root != nil && subject.type == 1)
    }
    // VideoCommentViewModel.setSubReplySortMode cancels an in-flight
    // DetailList fetch, including a passive append. The replacement list
    // must not wait for the old cursor or accept its late pages.
    private var sortBlocked:Bool {
        working || !canAct || picture || dialogVisit != nil || conversation != nil ||
            removing != nil || target != nil || library.privacy.locked || library.showLogin
    }
    private var sortBinding:Binding<Int> {
        let visit = listKey
        return Binding(get:{ sort },set:{ value in
            guard visit == listKey,!sortBlocked,value != sort,
                  VideoCommentPolicy.supports(value,thread:root != nil) else { return }
            if let replyViewport {
                stopLocating()
                threadReading = nil
                replyViewport.reader.scrollTo(ReplyTop.head,anchor:.top)
            }
            if let videoPage { videoPage.select(value) }
            else {
                // Invalidate requests before SwiftUI starts the next list task.
                standalone = CursorPage()
                sortVisit = UUID()
                localSort = value
                floorMemory?.visit.select(value,for:floor)
            }
        })
    }
    private struct ListKey:Hashable {
        let scope:HistoryScope
        let subject:Subject
        let root:String?
        let highlighted:String?
        let sort:Int
        let owner:ObjectIdentifier?
        let orderVisit:UUID?
    }
    private var listKey:ListKey {
        ListKey(scope:library.historyScope,subject:subject,root:root?.id,highlighted:highlighted?.id,sort:sort,
            owner:videoPage.map { ObjectIdentifier($0.current) },orderVisit:videoPage == nil ? sortVisit : nil)
    }
    private var entryKey:VideoCommentPolicy.Entry.Key? {
        guard replyViewport != nil,dialogVisit == nil,let root,let highlighted,
              !removedHighlight,!removedInFloor.contains(highlighted.id),
              !confirmed.deleted(root.id),!confirmed.deleted(highlighted.id) else { return nil }
        return .init(subject:subject,scope:library.historyScope,root:root,target:highlighted)
    }
    private var retainedTarget:Remark? {
        guard let highlighted,!removedHighlight,!confirmed.deleted(highlighted.id),
              root.map({ confirmed.deleted($0.id) }) != true else { return nil }
        if replyViewport == nil || subject.type != 1 {
            return displayedRows.first(where:{ $0.id == highlighted.id }) ?? highlighted
        }
        guard let entryKey,location.matches(entryKey,sort:sort),
              location.state != .ready,!displayedRows.contains(where:{ $0.id == entryKey.id }) else { return nil }
        return highlighted
    }
    private func stopLocating(keepExcerpt:Bool = false) {
        pageReading = nil
        initialLocation = nil
        guard location.key != nil else { return }
        if keepExcerpt { location.interrupt() }
        else { location.cancel() }
        flash = nil
    }
    private func preserveReading(_ snapshot:PageReading?,tree:[ReplyThreadPolicy.Row],
                                 visible:[ReplyThreadPolicy.Row]) async {
        guard let snapshot,let replyViewport else { return }
        await Task.yield()
        guard !Task.isCancelled,pageReading == snapshot else { return }
        defer { if pageReading == snapshot { pageReading = nil } }
        func active() -> Bool {
            !Task.isCancelled && pageReading == snapshot && canAct && threading && !picture &&
                replyScene == .active && !blocksDetailReturn && !library.privacy.locked && !library.showLogin &&
                snapshot.list == listKey && snapshot.cursor == ObjectIdentifier(page) &&
                snapshot.motion == replyViewport.motion.wrappedValue && !replyViewport.moving.wrappedValue &&
                page.started && !page.busy && page.error == nil && page.items.count > snapshot.count &&
                location.run == nil
        }
        let anchor = snapshot.anchor
        guard active(),let destination = anchor.destination(first:replyViewport.leading.wrappedValue,
            frame:replyViewport.frames.visible[anchor.id],tree:tree,visible:visible) else { return }
        switch destination {
        case .top(let id):replyViewport.reader.scrollTo(id,anchor:.top)
        case .offset(let y):replyViewport.position.wrappedValue.scrollTo(y:CGFloat(y))
        case .reveal(let id,let index):
            // Register the displaced lazy row first. Only its new frame
            // can authorise the fine adjustment, never last page's frame.
            replyViewport.reader.scrollTo(id,anchor:.top)
            for _ in 0..<3 {
                do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
                guard active() else { return }
                if let y = anchor.y(replyViewport.frames.visible[id],at:index) {
                    replyViewport.position.wrappedValue.scrollTo(y:CGFloat(y))
                    return
                }
            }
        }
    }
    private struct ThreadReturn:Equatable {
        let bookmark:UUID
        let revision:UInt
        let rules:Data
        let count:Int
    }
    private var readingOwner:ReplyThreadPolicy.Reading.Owner? {
        guard let context = foldContext,let replyViewport,canAct,!picture,
              !library.privacy.locked,!library.showLogin else { return nil }
        if let parentComments {
            guard parentComments.session == context.floor.scope,parentComments.subject == subject else { return nil }
        }
        return .init(context:context,cursor:ObjectIdentifier(page),source:parentComments.map { ObjectIdentifier($0) },
                     sort:sort,motion:replyViewport.motion.wrappedValue,privacy:privateComments)
    }
    private func bookmark(_ visible:[ReplyThreadPolicy.Row]) -> ReplyThreadPolicy.Reading? {
        guard let owner = readingOwner,let replyViewport,!replyViewport.moving.wrappedValue else { return nil }
        return .init(owner:owner,first:replyViewport.leading.wrappedValue,visible:visible)
    }
    private var retiredTarget:String? {
        guard let id = threadReading?.owner.context.target,confirmed.deleted(id) else { return nil }
        return id
    }
    private var threadReturn:ThreadReturn? {
        guard let saved = threadReading,!blocksDetailReturn,let owner = readingOwner,
              saved.matches(owner,removedTarget:retiredTarget),
              !page.busy,location.run == nil,focusToken == nil else { return nil }
        return ThreadReturn(bookmark:saved.id,revision:confirmed.revision,rules:commentRules,count:page.items.count)
    }
    private func returnToThread(_ request:ThreadReturn?,tree:[ReplyThreadPolicy.Row],
                                visible:[ReplyThreadPolicy.Row]) async {
        guard let request else { return }
        await Task.yield()
        guard !Task.isCancelled,threadReturn == request,let saved = threadReading,let owner = readingOwner,
              let replyViewport else { return }
        let removed = retiredTarget
        threadReading = nil
        guard !replyViewport.moving.wrappedValue,
              let destination = saved.destination(owner:owner,first:replyViewport.leading.wrappedValue,
                                                  tree:tree,visible:visible,removedTarget:removed) else { return }
        replyViewport.reader.scrollTo(destination,anchor:.top)
    }
    private struct Arrival:Equatable {
        let run:VideoCommentPolicy.Entry.Run
        let cursor:ObjectIdentifier
        let visible:Bool
        let expanded:Set<String>
    }
    private func arrival(_ display:ReplyThreadPolicy.Display,key:VideoCommentPolicy.Entry.Key?) -> Arrival? {
        guard let key,let run = location.run,location.matches(key,sort:sort),!page.busy,page.started,page.error == nil else { return nil }
        return Arrival(run:run,cursor:ObjectIdentifier(page),visible:display.rows.contains { $0.id == key.id },
                       expanded:display.expanded)
    }
    private func reveal(_ arrival:Arrival?) async {
        guard let arrival,let replyViewport else { return }
        // Let the LazyVStack register the new row before consuming the
        // one-shot request. A finger drag or another sheet wins the race.
        await Task.yield()
        let key = arrival.run.key
        if !Task.isCancelled,location.run == arrival.run,replyViewport.moving.wrappedValue {
            stopLocating(keepExcerpt:true)
            return
        }
        guard !Task.isCancelled,entryKey == key,ObjectIdentifier(page) == arrival.cursor,let context = foldContext,
              canAct,!picture,replyScene == .active,!blocksDetailReturn,!library.privacy.locked,!library.showLogin,
              location.accepts(arrival.run,motion:replyViewport.motion.wrappedValue),!page.busy,
              location.consume(key,sort:sort,visible:arrival.visible) else { return }
        folds.reveal(arrival.expanded,in:context)
        replyViewport.reader.scrollTo(key.id,anchor:.center)
        flash = key
    }
    private func canLocate(_ run:VideoCommentPolicy.Entry.Run) -> Bool {
        guard let replyViewport,!replyViewport.moving.wrappedValue,entryKey == run.key,sort == run.sort,canAct,!picture,
              replyScene == .active,!blocksDetailReturn,!library.privacy.locked,!library.showLogin,
              run.key.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              location.accepts(run,motion:replyViewport.motion.wrappedValue) else { return false }
        if let parentComments {
            return parentComments.subject == run.key.subject && parentComments.session == run.key.scope
        }
        return true
    }
    private func locate(_ run:VideoCommentPolicy.Entry.Run,cursor:CursorPage<Remark>) async {
        guard let replyViewport else { return }
        while !Task.isCancelled,canLocate(run),page === cursor,cursor.started,
              !cursor.busy,cursor.error == nil,readBlock == nil {
            let found = displayedRows.contains { $0.id == run.key.id }
            switch location.follow(run,motion:replyViewport.motion.wrappedValue,found:found,
                                   cursor:cursor.more,start:privateComments ? nil : threadStart) {
            case .stop:return
            case .pause:
                do { try await Task.sleep(for:.milliseconds(160)) } catch { return }
            case .load:
                await readPage(false,directed:run)
            }
        }
        // A failed cursor must not leave the one-shot intent running with
        // no worker. Retrying the request is distinct from asking to jump.
        if page === cursor,location.run == run,location.state == .searching {
            location.interrupt()
        }
    }
    private typealias Projection = CommentProjectionPolicy
    private struct ProjectionInput:Equatable {
        let key:ListKey
        let rules:LocalCommentRules
        let unified:String
        var options:Projection.Options { rules.detection }
        let creator,viewer:Int
        let rows:[CommentContent]
        let visits:[CommentHitPolicy.Visit]
        let privacy:Bool
        func sharesRules(with other:Self) -> Bool {
            key == other.key && rules == other.rules && unified == other.unified && privacy == other.privacy &&
                creator == other.creator && viewer == other.viewer
        }
    }
    private struct Projected {
        let input:ProjectionInput
        let result:Projection.Result
        let coverage:Projection.Coverage
    }
    @State private var detector:Projection.Worker?
    @State private var projected:Projected?
    private struct Disclosure:Equatable {
        let content:CommentContent
        let label:String
    }
    @State private var revealedComments:[String:Disclosure] = [:]
    @State private var historyEntry:HistoryScope?
    @State private var privateReplyIDs = Set<String>()

    private func discardCommentProjection() {
        projected = nil
        detector = nil
        revealedComments.removeAll()
    }

    private func detectionInput(_ items:[Remark],rules:LocalCommentRules) -> ProjectionInput? {
        let hasLocalRules = rules.enabled && (!rules.entries.isEmpty || rules.pureEmotes || rules.mentions != .off)
        guard videoActions,canAct,!library.privacy.locked,
              rules.detection.active || hasLocalRules || rules.blockGoods || privateComments || !contentFilter.isEmpty else { return nil }
        var rows = [CommentContent]()
        var visits = [CommentHitPolicy.Visit]()
        // Thread headers, conversation seeds and cached previews can predate
        // a receipt from the other host. They must not influence classification
        // or be recorded again as local rule hits after a confirmed deletion.
        let writes = confirmed
        func removed(_ id:String) -> Bool { removedInFloor.contains(id) || writes.deleted(id) }
        func append(_ row:Remark,under parent:String?,including fetched:[CommentPreview]? = nil,
                    evidenceOnly:Bool = false,threadRoot:Bool = false) {
            guard !removed(row.id),parent.map(removed) != true else { return }
            let index = rows.count
            if !evidenceOnly { visits.append(.init(index:index,threadRoot:threadRoot)) }
            rows.append(row.content.enclosing(parent))
            for child in fetched ?? row.previews where !removed(child.id) {
                if parent == nil,subject.type == 1,!VideoCommentPolicy.Preview.belongs(child.content,to:subject,root:row.id) {
                    continue
                }
                if !evidenceOnly { visits.append(.init(index:rows.count,previewOf:index)) }
                rows.append(child.content.enclosing(parent ?? row.id))
            }
        }
        for item in items {
            append(item,under:root?.id,including:root == nil && previewVisible && !privateComments ? previews[previewKey(item)]?.rows : nil)
        }
        if let visit = dialogVisit {
            for item in visit.local { append(item,under:root?.id,evidenceOnly:true) }
        }
        if let root {
            append(root,under:nil,evidenceOnly:dialogVisit != nil,threadRoot:true)
            // Preserve evidence from the parent page, including sibling
            // previews that led to a fold before this sheet was presented.
            if let parentComments,parentComments.subject == subject,parentComments.session == library.historyScope {
                for item in parentComments.selected.items { append(item,under:nil,evidenceOnly:true) }
            }
        }
        if let retainedTarget { append(retainedTarget,under:root?.id) }
        return ProjectionInput(key:listKey,rules:rules,unified:contentFilter,creator:commentCreator,
                               viewer:library.account?.id ?? 0,rows:rows,visits:visits,privacy:privateComments)
    }
    private func mayRecord(_ input:ProjectionInput) -> Bool {
        guard !input.privacy,!privateComments,!picture,input.key == listKey,canAct,
              historyEntry == input.key.scope,readBlock == nil else { return false }
        for source in [initial,parentComments,portrait?.page].compactMap({ $0 }) {
            if source.session != input.key.scope || source.subject != subject { return false }
        }
        return true
    }
    private func refreshDetection(_ input:ProjectionInput?) async {
        guard !Task.isCancelled else { return }
        guard let input else {
            projected = nil
            detector = nil
            revealedComments.removeAll()
            return
        }
        let worker = detector ?? Projection.Worker()
        if detector == nil { detector = worker }
        if historyEntry == nil { historyEntry = input.key.scope }
        // Exclude previously loaded private rows if this mounted discussion
        // goes public and a new page later triggers a combined projection.
        if input.privacy { privateReplyIDs.formUnion(input.rows.map(\.replyID)) }
        let history = CommentHitHistory.shared
        let ticket = mayRecord(input) ? history.begin(input.key.scope,library:library) : nil
        let result = await worker.project(input.rows,options:input.options,creator:input.creator,
                                          viewer:input.viewer,session:input.key.scope.session)
        var hits:[CommentHitPolicy.Hit] = []
        if let ticket,!Task.isCancelled,mayRecord(input),ticket == history.ticket(input.key.scope,library:library),
           let object = Int(input.key.subject.id) {
            let visits = privateReplyIDs.isEmpty ? input.visits : input.visits.filter {
                !privateReplyIDs.contains(input.rows[$0.index].replyID)
            }
            hits = await worker.hits(input.rows,visits:visits,object:object,rules:input.rules,result:result)
        }
        guard !Task.isCancelled,input == detectionInput(displayedRows,rules:LocalCommentRules.read(commentRules)) else { return }
        if let ticket,mayRecord(input) { history.publish(hits,for:ticket,library:library) }
        let coverage = Projection.Coverage(rows:input.rows,visits:input.visits)
        projected = Projected(input:input,result:result,coverage:coverage)
        revealedComments = revealedComments.filter { id,disclosure in
            let content = disclosure.content
            return coverage.includes(content.enclosing(id == root?.id ? nil : root?.id)) &&
                result.decision(content,root:id == root?.id).label == disclosure.label
        }
    }
    private func displayFilter(_ rules:LocalCommentRules,input:ProjectionInput?) -> LocalCommentFilter {
        var filter = LocalCommentFilter(rules)
        guard let input else { return filter }
        guard input.options.active else { return filter }
        if let projected,projected.input.sharesRules(with:input) {
            filter.projection = projected.result
            if input != projected.input { filter.pending = projected.coverage }
        } else {
            filter.pending = Projection.Coverage()
        }
        return filter
    }
    @ViewBuilder private func foldable<Content:View>(_ item:Remark,filter:LocalCommentFilter,
                                                   root:Bool = false,tree:Bool = false,@ViewBuilder content:() -> Content) -> some View {
        if let label = filter.projection?.decision(item.content,root:root).label {
            let disclosure = Disclosure(content:item.content,label:label)
            let open = revealedComments[item.id] == disclosure
            Button {
                guard canAct,filter.rules == LocalCommentRules.read(commentRules) else { return }
                revealedComments[item.id] = open ? nil : disclosure
            } label: {
                Label(label + (open ? " · 收起" : " · 展开"),systemImage:open ? "chevron.up" : "chevron.down")
                    .font(.footnote).foregroundStyle(.secondary).frame(minHeight:36)
            }
            .accessibilityIdentifier("comment-fold-"+item.id)
            .padding(.leading,tree ? 46 : 0)
            if open { content() }
        } else { content() }
    }
    private struct ReplyEditor:Identifiable {
        let id:UUID
        let item:Remark
        let scope:HistoryScope
        let privacy,retained,restored:Bool
        let value:VideoReplyDraft
    }
    @State private var replySession:ReplyEditor?
    private var target:Remark? { replySession?.item }
    private func replyBody(_ item:Remark) -> (value:VideoReplyDraft,retained:Bool) {
        let rootID = root?.id ?? item.id
        guard videoActions,let owner = changesOwner,owner.subject == subject,owner.session == library.historyScope,
              let key = ReplyThreadPolicy.DraftKey(subject:subject,scope:owner.session,root:rootID,target:item.id,
                  viewer:library.account?.id,privateMode:privateComments),
              !key.removed({ owner.confirmed.deleted($0) }) else { return (VideoReplyDraft(),false) }
        return (owner.replyDrafts.open(key),true)
    }
    private func activeReply(_ session:ReplyEditor) -> Bool {
        replySession?.id == session.id && session.value.session == session.id &&
            session.privacy == privateComments && session.scope == library.historyScope &&
            !library.privacy.locked && !library.showLogin && !confirmed.deleted(session.item.id) && canAct
    }
    @State private var replyFailure:String?
    @FocusState private var replyEditing:Bool
    @State private var standaloneDraft = VideoReplyDraft()
    private var composerDraft:VideoReplyDraft { videoPage?.commentDraft ?? floorMemory?.composer ?? standaloneDraft }
    private var draft:String { composerDraft.text }
    private var pictures:PictureDraft { composerDraft.attachments }
    @State private var publishing:Task<Void,Never>?
    @State private var postTicket:UUID?
    @State private var postVisit = UUID()
    private typealias Posts = ReplyThreadPolicy.Posts
    private func postKey(_ recipient:Remark?) -> Posts.Key? {
        guard videoActions else { return nil }
        return Posts.Key(subject:subject,scope:library.historyScope,root:root?.id,recipient:recipient?.id,
                         viewer:library.account?.id,privateMode:privateComments)
    }
    private func postHeld(_ recipient:Remark?) -> Bool {
        library.videoPosts.entry(postKey(recipient)) != nil
    }
    @State private var working = false
    @State private var failure: String?
    private struct Removal {
        let item:Remark
        let list:ListKey
        let cursor:ObjectIdentifier
        let source:ObjectIdentifier?
        let presentation:UUID
        let privacy:Bool
    }
    @State private var removalPresentation = UUID()
    @State private var removing:Removal?
    @State private var dissolving:(request:Removal,effect:ReplyDissolve)?
    private func sameRemovalTarget(_ request:Removal) -> Bool {
        request.presentation == removalPresentation && request.list == listKey &&
            request.cursor == ObjectIdentifier(page) && request.source == changesOwner.map(ObjectIdentifier.init) &&
            request.privacy == privateComments
    }
    private func currentRemoval(_ request:Removal) -> Bool {
        sameRemovalTarget(request) && !working && canAct && !picture && !library.privacy.locked && !library.showLogin &&
            !confirmed.deleted(request.item.id) && request.item.mid == library.account?.id
    }
    private var animateRemoval:Bool {
        VideoCommentPolicy.Dissolve.eligible(video:videoActions,
            active:replyScene == .active && canAct && !picture && !library.privacy.locked && !library.showLogin &&
                conversation == nil && openedThread == nil && !searchingComments && !showRules,
            reduced:reduceStyle,privateMode:privateComments)
    }
    private func removalEffect(_ id:String) -> ReplyDissolve? {
        guard let dissolving,dissolving.effect.reply == id,sameRemovalTarget(dissolving.request),
              animateRemoval else { return nil }
        return dissolving.effect
    }
    private func measuredComment(_ item:Remark,index:Int,filter:LocalCommentFilter,
                                 replyTo:String? = nil,tree:Bool = false,branch:ReplyBranchAction? = nil) -> some View {
        VStack(alignment:.leading,spacing:0) {
            row(item,filter:filter,replyTo:replyTo,tree:tree)
            if let branch { branch.padding(.leading,46) }
            Divider().padding(.top,tree ? 6 : 16).padding(.leading,tree ? 46 : 0)
        }
        .background {
            if videoPage != nil,let commentOwner {
                GeometryReader { proxy in
                    let rect = proxy.frame(in:.named(CommentSpace.content))
                    Color.clear.preference(key:CommentRowBounds.self,value:.init(rows:[
                        .init(owner:commentOwner,id:item.id,index:index,top:Double(rect.minY),height:Double(rect.height))
                    ]))
                }.allowsHitTesting(false)
            }
            if flash?.id == item.id,flash == entryKey {
                RoundedRectangle(cornerRadius:12).fill(Color.accentColor.opacity(0.14))
                    .padding(-6).allowsHitTesting(false)
            }
        }
    }
    private struct LocationControl {
        let key:VideoCommentPolicy.Entry.Key
        let action:VideoCommentPolicy.Entry.Return
        let cursor:ObjectIdentifier
        let run:VideoCommentPolicy.Entry.Run?
        let sort:Int
        let motion,revision:UInt
        let rules:Data
        let loaded:Bool
    }
    private func locationControl(_ shown:[Remark],classified:Bool,filter:LocalCommentFilter) -> LocationControl? {
        guard let replyViewport,let key = entryKey,let highlighted,canAct,!picture,!privateComments,
              !library.privacy.locked,!library.showLogin,replyScene == .active,!blocksDetailReturn,
              key.scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return nil }
        let loaded = shown.contains { $0.id == key.id }
        guard let action = location.action(for:key,sort:sort,loaded:loaded,cursor:page.more,start:threadStart) else { return nil }
        if action != .stop {
            guard classified,page.started,!page.busy,page.error == nil,readBlock == nil,focusToken == nil,
                  !filter.blocks(highlighted.content),
                  loaded || !displayedRows.contains(where:{ $0.id == key.id }) else { return nil }
        }
        return .init(key:key,action:action,cursor:ObjectIdentifier(page),run:location.run,sort:sort,
            motion:replyViewport.motion.wrappedValue,revision:confirmed.revision,rules:commentRules,loaded:loaded)
    }
    private func performLocation(_ control:LocationControl) {
        guard let replyViewport,control.key == entryKey,control.sort == sort,control.cursor == ObjectIdentifier(page),
              control.run == location.run,control.rules == commentRules,control.revision == confirmed.revision,
              control.motion == replyViewport.motion.wrappedValue,canAct,!picture,!privateComments,
              !library.privacy.locked,!library.showLogin,replyScene == .active,!blocksDetailReturn,
              control.key.scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return }
        if let parentComments,parentComments.subject != subject || parentComments.session != control.key.scope { return }
        if control.action == .stop { stopLocating(keepExcerpt:true); return }
        guard !replyViewport.moving.wrappedValue,!page.busy,page.started,page.error == nil,
              readBlock == nil,focusToken == nil,
              control.loaded == displayedRows.contains(where:{ $0.id == control.key.id }) else { return }
        var next = location
        guard next.reenter(control.action,key:control.key,sort:sort,motion:control.motion,loaded:control.loaded,
                           cursor:page.more,start:threadStart) else { return }
        if case .restore(let order) = control.action {
            guard !sortBlocked else { return }
            sortBinding.wrappedValue = order
        }
        threadReading = nil
        initialLocation = nil
        pageReading = nil
        flash = nil
        location = next
    }
    @ViewBuilder private func resumeLocation(_ key:VideoCommentPolicy.Entry.Key,control:LocationControl?) -> some View {
        if let control,control.key == key,control.action != .stop {
            Button(control.action == .follow ? "继续定位这条回复" : control.action.title,systemImage:"scope") {
                performLocation(control)
            }
            .accessibilityIdentifier("subreply-resume-location")
            .disabled(replyViewport?.moving.wrappedValue == true)
        }
    }
    @ViewBuilder private func targetPreview(_ row:Remark,filter:LocalCommentFilter,control:LocationControl?) -> some View {
        VStack(alignment:.leading,spacing:8) {
            if location.state == .missing {
                Label("当前楼层列表未返回这条回复，保留定位内容",systemImage:"info.circle")
            } else if location.state == .searching,location.run != nil {
                HStack {
                    Label("正在定位楼层中的回复",systemImage:"scope").font(.caption).foregroundStyle(.tint)
                    Spacer()
                    if let control,control.action == .stop {
                        Button("停止定位") { performLocation(control) }
                            .accessibilityIdentifier("subreply-stop-location")
                    }
                }
            } else if privateComments,location.canResume {
                Text("无痕模式下保留已读取的回复").font(.caption).foregroundStyle(.secondary)
            } else if location.canResume,let key = entryKey,!filter.blocks(row.content) {
                resumeLocation(key,control:control)
            } else {
                Label("定位到的回复",systemImage:"scope").font(.caption).foregroundStyle(.tint)
            }
            if filter.blocks(row.content) { placeholder }
            else { self.row(confirmed.reaction(row),filter:filter) }
        }.padding(12).background(Color.accentColor.opacity(0.09),in:.rect(cornerRadius:12))
    }
    @FocusState private var editing: Bool
    private var blocksDetailReturn:Bool {
        editing || replyEditing || working || composerDraft.preparingPictures || composerDraft.hasContent ||
            searchingComments || openedThread != nil || conversation != nil || replyExport != nil || target != nil || removing != nil || showRules || showKeyword || undo != nil
    }
    private typealias ThreadPaging = VideoCommentPolicy.ThreadPaging
    private var pagingOwner:ThreadPaging.Owner? {
        guard let floor,canAct,!picture,replyScene == .active,!privateComments,!blocksDetailReturn,
              !library.privacy.locked,!library.showLogin,readBlock == nil,focusToken == nil,
              location.run == nil,!location.canResume,
              floor.scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return nil }
        if let parentComments,parentComments.subject != subject || parentComments.session != floor.scope { return nil }
        if initial != nil,videoPage == nil { return nil }
        return .init(floor:floor,cursor:ObjectIdentifier(page),sort:sort,dialog:dialogVisit?.id,
                     refresh:videoPage?.previewRevision ?? threadRefresh)
    }
    private func pagingWindow(_ owner:ThreadPaging.Owner?,classified:Bool,shown:[Remark],
                              display:ReplyThreadPolicy.Display,treeCount:Int) -> ThreadPaging.Window? {
        guard let owner,classified,page.started,!page.busy,page.error == nil,
              let next = page.more,!next.isEmpty,pageReading == nil,threadReturn == nil else { return nil }
        let collapsed:Set<String> = display.rows.count < treeCount
            ? folds.collapsed(in:foldContext).subtracting(display.expanded) : []
        let tail = canStyleReplies ? display.rows.suffix(2).map(\.id) : shown.suffix(2).map(\.id)
        return .init(owner:owner,next:next,count:canStyleReplies ? display.rows.count : shown.count,
                     tail:tail,collapsed:collapsed)
    }
    private func prefetchReplies(_ request:ThreadPaging.Window) async {
        guard !Task.isCancelled,pagingOwner == request.owner,page.started,!page.busy,page.error == nil,
              page.more == request.next,pageReading == nil,threadReturn == nil else { return }
        // A passive read cannot consume the locate intent, clear a retained
        // excerpt or restart a failed cursor. Explicit retry stays available.
        await appendOrRefresh(false)
    }
    private func repliesTitle(_ row:Remark,loaded:Int) -> String {
        guard displayReplyCount,videoActions else { return "回复" }
        let adjusted = floor.flatMap { floorCount.current($0,balance:confirmed.replyBalance(row.id),loaded:loaded) }
        let count = videoPage?.portraitTotal(loaded:loaded) ?? adjusted ?? ThreadPaging.total(declared:max(row.replies,row.previews.count),
            remote:videoPage?.replyTotal ?? replyTotal,loaded:loaded)
        return count > 0 ? "回复 · " + Format.count(count) : "回复"
    }
    var body: some View {
        let rules = LocalCommentRules.read(commentRules)
        let combined = displayedRows
        let detection = detectionInput(combined,rules:rules)
        let filter = displayFilter(rules,input:detection)
        let ready = filter.pending == nil ? combined : combined.filter { filter.classified($0.content,under:root?.id) }
        let visible = ready.filter { !filter.blocks($0.content) }
        let canSummarize = rep && root == nil && canAct && !library.privacy.locked && !library.showLogin &&
            (detection == nil || projected?.input == detection)
        let summaries = canSummarize ? visible.filter { filter.projection?.decision($0.content).label == nil } : []
        let summary = summaries.isEmpty ? nil : SummaryInput(list:listKey,rules:rules,creator:commentCreator,
            viewer:library.account?.id ?? 0,privacy:privateComments,rows:Projection.SummaryRow.source(summaries))
        let enhanced = summary != nil && summary == enhancedInput
        let hidden = ready.count - visible.count
        let retained = retainedTarget
        let shown = visible.filter { $0.id != retained?.id && (!enhanced || expanded || !hiddenIDs.contains($0.id)) }
        let classified = detection == nil || projected?.input == detection
        let pending = location.state == .ready && classified ? entryKey : nil
        let continuation = location.continuation ?? (initialLocation == location.run ? initialLocation : nil)
        let allBranches = canStyleReplies ? ReplyThreadPolicy.build(
            shown.map { .init(id:$0.id,parent:$0.threadParent) },root:root?.id ?? "",
            threaded:threading,collapsed:[]) : []
        let display = ReplyThreadPolicy.display(allBranches,collapsed:threading ? folds.collapsed(in:foldContext) : [],target:pending?.id)
        let branches = display.rows
        let owner = pagingOwner
        let moreReplies = pagingWindow(owner,classified:classified,shown:shown,display:display,treeCount:allBranches.count)
        let destination = arrival(display,key:pending)
        let control = locationControl(shown,classified:classified,filter:filter)
        let back = classified ? threadReturn : nil
        let reading:PageReading? = pageReading.flatMap { snapshot in
            classified && !page.busy && page.items.count > snapshot.count ? snapshot : nil
        }
        LazyVStack(alignment: .leading, spacing: 16) {
            if let root,dialogVisit == nil {
                Group {
                    if confirmed.deleted(root.id) {
                        Label("这条评论已删除",systemImage:"trash").foregroundStyle(.secondary)
                    } else if !filter.classified(root.content) {
                        ProgressView("正在更新楼层显示")
                    } else if filter.blocks(root.content,root:true) {
                        placeholder
                    } else {
                        foldable(root,filter:filter,root:true) {
                            if canStyleReplies,replyViewport != nil,videoActions {
                                replyRowContent(confirmed.reaction(root),filter:filter,replyTo:nil,tree:false,choice:nil)
                                    .accessibilityIdentifier("subreply-root-"+root.id)
                            } else {
                                Text(root.name).font(.subheadline.bold())
                                if videoActions { CommentMetadataLine(item:root) }
                                message(root,allowReply:false)
                                PictureStrip(images:root.pictures,replyAspect:root.singleAspect)
                            }
                        }
                    }
                }.id(ReplyTop.head)
                Divider()
            }
            HStack {
                if dialogVisit != nil {
                    if let dialogTotal { Text("对话 · \(dialogTotal)").font(.headline) }
                    else { Text("对话").font(.headline) }
                } else if !panel {
                    Text(root.map { repliesTitle($0,loaded:combined.count) } ?? "评论")
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer()
                if videoActions,root == nil,videoPage != nil,!privateComments {
                    Button { editing = false; searchingComments = true } label: {
                        Image(systemName:"magnifyingglass").frame(width:34,height:34)
                    }.disabled(working || picture || !canAct)
                    .accessibilityLabel("搜索本视频评论").accessibilityIdentifier("video-comment-search")
                }
                Button { showRules = true } label: {
                    Image(systemName:"line.3.horizontal.decrease.circle").frame(width:34,height:34)
                }.accessibilityLabel("评论屏蔽")
                if canStyleReplies { styleButton }
                if dialogVisit == nil,videoActions,root == nil,videoPage != nil {
                    MainCommentSortBar(sort:sortBinding).disabled(sortBlocked)
                } else if dialogVisit == nil {
                    Picker("排序", selection:sortBinding) {
                        if root != nil,subject.type == 1 {
                            Text("按时间").tag(0); Text("按热度").tag(1)
                        } else {
                            Text("最热").tag(1); Text("最新").tag(0)
                            if root == nil { Text("回复最多").tag(2) }
                        }
                    }.pickerStyle(.menu).disabled(sortBlocked)
                    .accessibilityIdentifier("comment-sort")
                } else {
                    Button("返回楼层") { dismissConversation() }.disabled(working)
                        .accessibilityIdentifier("comment-dialog-return")
                }
            }
            if hidden > 0 {
                Button("本页隐藏了 \(hidden) 条评论，管理规则") { showRules = true }
                    .font(.footnote).foregroundStyle(.secondary)
            }
            commentHeader
            if deletedFloor {
                EmptyView()
            } else if dialogVisit == nil {
                if inputDisabled {
                    Label(readBlock ?? (root == nil ? pageHeader?.mainHint ?? "" : childHint).or("此评论区已关闭回复"),
                          systemImage:"lock").font(.footnote).foregroundStyle(.secondary)
                } else { composer }
            }
            else if privateComments { Text("无痕模式下仅显示本地已有的对话").font(.footnote).foregroundStyle(.secondary) }
            else if inputDisabled { Text("此对话已关闭回复").font(.footnote).foregroundStyle(.secondary) }
            if let retained,filter.classified(retained.content,under:root?.id) {
                targetPreview(retained,filter:filter,control:control)
            }
            else if location.canResume,let key = entryKey,location.matches(key,sort:sort),
                    classified,shown.contains(where:{ $0.id == key.id }) {
                // An in-flight page may have supplied the real row after a drag.
                // Offer an explicit jump without drawing a second copy of it.
                resumeLocation(key,control:control)
            }
            if enhanced,!pins.isEmpty,let seek {
                GroupBox("热评指路速览") {
                    ForEach(pins.indices,id:\.self) { idx in
                        let second = max(0,pins[idx]["timeSec"].int)
                        Button {
                            guard let summary,summary == enhancedInput,summary.list == listKey,canAct,
                                  summary.rules == LocalCommentRules.read(commentRules) else { return }
                            seek(Double(second))
                        } label: {
                            HStack { Text(Format.clock(second)).monospacedDigit(); Text(pins[idx]["label"].text).lineLimit(1); Spacer() }
                        }.font(.subheadline)
                    }
                }
            }
            if enhanced && !hiddenIDs.isEmpty {
                Button(expanded ? "收起抽奖评论" : "展开 \(hiddenIDs.count) 条折叠评论") {
                    if summary == enhancedInput { expanded.toggle() }
                }.font(.caption)
            }
            if videoActions,root == nil,dialogVisit == nil,highlighted == nil,canAct,!privateComments,
               !library.privacy.locked,!picture,combined.isEmpty,page.busy,!page.started,page.error == nil,
               let videoPage,videoPage.readBlock == nil,let request = videoPage.previewRequest {
                VideoCommentPendingPreview(request:request,creator:commentCreator).id(request.id)
            }
            if canStyleReplies {
                ForEach(Array(branches.enumerated()),id:\.element.id) { index,node in
                    nestedReply(node,index:index,shown:shown,filter:filter,display:display).id(node.id)
                }
            } else {
                ForEach(Array(shown.enumerated()),id:\.element.id) { index,item in
                    measuredComment(item,index:index,filter:filter).id(item.id)
                }
            }
            if ready.count < combined.count || (retained != nil && filter.pending != nil) {
                ProgressView("正在更新评论显示").frame(maxWidth:.infinity)
            }
            if !deletedFloor,!page.items.isEmpty || (combined.isEmpty && (root != nil || pageHeader?.card == nil)) || page.more != nil || page.error != nil || page.busy {
                if videoActions,dialogVisit == nil,!page.started,!page.busy,page.error == nil {
                    Button("加载评论") { Task { await load(true) } }.frame(maxWidth:.infinity)
                } else {
                    CursorFooter(page: page, empty: (pageHeader?.empty ?? "").or("暂无评论"), load: load)
                }
            }
        }
        .scrollTargetLayout(isEnabled:videoPage != nil || replyViewport != nil || dialogVisit != nil)
        .toolbar {
            if let control {
                ToolbarItem(placement:.topBarTrailing) {
                    Button(control.action.title) { performLocation(control) }
                        .disabled(control.action != .stop && replyViewport?.moving.wrappedValue == true)
                        .accessibilityIdentifier("subreply-location-control")
                }
            }
        }
        .preference(key:DetailCommentSuppression.self,value:blocksDetailReturn)
        .preference(key:SideReplyContent.self,value:inlineFloor)
        .background {
            if root != nil,videoActions {
                ReplyPagingTrigger(owner:owner,window:moreReplies,load:prefetchReplies)
            }
            if let videoPage,let commentOwner {
                Color.clear.preference(key:CommentRowBounds.self,
                    value:.init(owner:commentOwner,shown:canStyleReplies ? branches.map(\.id) : shown.map(\.id),
                                revision:classified ? videoPage.confirmed.revision : nil))
                    .allowsHitTesting(false)
            }
        }
        .padding(14)
        .coordinateSpace(name:CommentSpace.content)
        .onGeometryChange(for:Int.self) { proxy in
            ReplyThreadPolicy.depthLimit(Double(proxy.size.width))
        } action: { limit in
            if canStyleReplies { indentLimit = limit }
        }
        .task(id:focusToken) { await animateStyle(focusToken) }
        .task(id:destination) { await reveal(destination) }
        .task(id:reading) { await preserveReading(reading,tree:allBranches,visible:branches) }
        .task(id:back) { await returnToThread(back,tree:allBranches,visible:branches) }
        .task(id:continuation) {
            guard let continuation else { return }
            await locate(continuation,cursor:page)
        }
        .task(id:flash) {
            guard let key = flash else { return }
            do { try await Task.sleep(for:.milliseconds(1400)) } catch { return }
            if !Task.isCancelled,flash == key { flash = nil }
        }
        .onChange(of:replyViewport?.motion.wrappedValue) { _,motion in
            threadReading = nil
            if motion != location.run?.motion { stopLocating(keepExcerpt:true) }
        }
        .onChange(of:replyScene) { _,scene in
            if scene != .active { stopLocating(keepExcerpt:true) }
            if scene == .background { publishing?.cancel() }
        }
        .onChange(of:conversation != nil || showRules) { _,presented in
            if presented { threadReading = bookmark(branches) }
        }
        .onChange(of:blocksDetailReturn) { if blocksDetailReturn { stopLocating(keepExcerpt:true) } }
        .onChange(of:library.privacy.locked || library.showLogin) {
            if library.privacy.locked || library.showLogin {
                publishing?.cancel()
                removalPresentation = UUID()
                removing = nil
                videoPage?.clearSamples()
                previews.removeAll()
                openedThread = nil
                threadReading = nil
                stopLocating()
            }
        }
        .onChange(of:reduceStyle) { if reduceStyle { finishStyle() } }
        .onChange(of:threadedPreference) { _,next in
            stopLocating(keepExcerpt:true)
            folds.resetStyle(in:foldContext)
            if next != requestedStyle { finishStyle() }
        }
        .onChange(of:foldContext) { _,context in folds.retain(context) }
        .onChange(of:entryKey) { _,key in
            if key == nil { stopLocating() }
        }
        .onDisappear {
            stopLocating(keepExcerpt:true)
            if focusToken != nil { finishStyle() }
        }
        .task(id:detection) { await refreshDetection(detection) }
        .onChange(of:listKey) {
            pageReading = nil
            threadReading = nil
            replyTotal = nil
            revealedComments.removeAll()
        }
        .onChange(of:previewRevision) { _,revision in
            previews = previews.filter { $0.key.revision == revision }
        }
        .task(id:listKey) {
            let entry = entryKey
            let sameEntry = entry != nil && location.key == entry
            folds.retain(foldContext)
            location.enter(entry,sort:sort,motion:replyViewport?.motion.wrappedValue ?? 0)
            if !sameEntry,let entry,let floorMemory,!floorMemory.visit.firstVisit(entry) {
                // A layout transition is not a second request to scroll.
                location.interrupt()
            }
            if sameEntry,standalone.started { return }
            childHeader = nil
            if focusToken != nil { finishStyle() }
            previews.removeAll()
            if let dialogVisit {
                guard canAct,let floor,!standalone.started,!standalone.busy else { return }
                dialogFallback = dialogVisit.local
                for row in dialogVisit.sent { sentReplies.include(row,for:floor) }
                if !privateComments { await loadConversation(dialogVisit,reset:true) }
            } else if let videoPage {
                let selected = videoPage.selected
                if !selected.started,!selected.busy,selected.error == nil { await load(false) }
            } else {
                standalone = CursorPage()
                let cursor = standalone
                let initialRun = location.run
                let first = usedThreadStart ? nil : threadStart
                usedThreadStart = true
                await readPage(true,first:first)
                // Use the same cancellable task for the initial navigation
                // and a later user continuation. The first page stays put.
                if !Task.isCancelled,let initialRun,page === cursor,location.run == initialRun {
                    initialLocation = initialRun
                }
            }
        }
        .task(id:summary) {
            guard !Task.isCancelled else { return }
            pins = []; hiddenIDs = []; expanded = false; enhancedInput = nil
            guard let summary else { return }
            let items = summary.rows.map { ["rpid":$0.id,"content":$0.body] }
            if let result = try? await ScriptRuntime.cookbook("comment-rep",handler:"enhanceComments",input:["comments":items]),
               !Task.isCancelled,rep,summary.list == listKey,summary.privacy == privateComments,
               summary.rules == LocalCommentRules.read(commentRules),canAct,!library.privacy.locked,!library.showLogin {
                pins = result["pinnedCard"]["timestamps"].list
                hiddenIDs = Set(result["foldRpids"].list.map(\.text)).intersection(summary.rows.map(\.id))
                enhancedInput = summary
            }
        }
        .sheet(isPresented:$searchingComments) {
            if let page = videoPage,root == nil,!privateComments {
                VideoCommentSearch(page:page,creator:commentCreator,duration:duration,current:{
                    searchingComments && !picture && canAct && videoPage === page
                },seek:{ time in
                    guard canAct,videoPage === page,!picture else { return }
                    searchingComments = false
                    seek?(time)
                }).id(ObjectIdentifier(page))
            }
        }
        .onChange(of:listKey) { searchingComments = false }
        .onChange(of:picture || !canAct || privateComments) { if picture || !canAct || privateComments { searchingComments = false } }
        .sheet(item:$conversation) { visit in conversationSheet(visit) }
        .sheet(item:$visibilityTarget) { key in
            CommentVisibilitySheet(key:key,current:{
                visibilityTarget == key && key.subject == subject && !picture && canAct &&
                    !confirmed.deleted(String(key.reply)) && (key.isRoot || root?.id == String(key.root))
            })
        }
        .sheet(item:$replyExport) { export in
            ReplySharePreview(document:export.document,scope:export.key.scope,current:{
                canExportReply && export.key == listKey && replyExport?.id == export.id && !confirmed.deleted(export.reply) &&
                export.document.source == replySource
            }).id(export.id)
        }
        .onChange(of:replySource) { replyExport = nil }
        .onChange(of:listKey) { replyExport = nil }
        .onChange(of:commentRules) { replyExport = nil }
        .onChange(of:canExportReply) { if !canExportReply { replyExport = nil } }
        .interactiveDismissDisabled(dialogVisit != nil && working)
        .onChange(of:privateComments) { _,hidden in
            removalPresentation = UUID()
            removing = nil
            stopLocating(keepExcerpt:true)
            clearPrivateDrafts()
            threadReading = nil
            openedThread = nil
            videoPage?.clearSamples()
            previews.removeAll()
            if hidden || projected?.input.privacy == true {
                privateReplyIDs.formUnion(projected?.input.rows.map(\.replyID) ?? [])
            }
            discardCommentProjection()
            conversation = nil
        }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked {
                postVisit = UUID()
                discardCommentProjection()
                showRules = false
                if !working { replySession = nil }
            }
        }
        .onChange(of:canAct) { if !canAct { stopLocating(keepExcerpt:true); conversation = nil } }
        .sheet(item:$replySession,onDismiss:clearReply) { session in
            replyEditor(session)
        }
        .onChange(of:previewRevision) { previews.removeAll() }
        .onChange(of:inputDisabled) {
            if inputDisabled {
                publishing?.cancel()
                editing = false
                replyEditing = false
                if !working { replySession = nil }
            }
        }
        .onChange(of:floor) { _,next in
            sentReplies.retain(next)
            removedInFloor.removeAll()
            dialogFallback = []
            conversation = nil
        }
        .onChange(of:sentReplies.pending(floor) ? page.items.map(\.id) : []) { _,ids in
            if !ids.isEmpty { sentReplies.acknowledge(Set(ids),for:floor) }
        }
        .onChange(of:picture) { if picture { stopLocating(keepExcerpt:true); conversation = nil; openedThread = nil } }
        .sheet(item:modalThread) { visit in
            threadBody(visit,inline:false)
                .presentationDetents([.medium,.large])
                .presentationBackground(Color.paper)
        }
        .sheet(isPresented:$showRules) {
            NavigationStack {
                CommentBlockSettings().toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("完成") { showRules = false } }
                }
            }
        }
        .onChange(of:commentRules) {
            videoPage?.clearSamples()
            if location.run != nil { stopLocating(keepExcerpt:true) }
            revealedComments.removeAll()
            if let target,LocalCommentFilter(LocalCommentRules.read(commentRules)).blocks(target.content) { replySession = nil }
        }
        .onChange(of:contentFilter) {
            videoPage?.clearSamples()
            if location.run != nil { stopLocating(keepExcerpt:false) }
            revealedComments.removeAll()
            replyExport = nil
            if let target,LocalCommentFilter(LocalCommentRules.read(commentRules)).blocks(target.content) { replySession = nil }
        }
        .onChange(of:confirmed.revision) {
            let writes = confirmed
            if let openedThread,!ownsThread(openedThread) { self.openedThread = nil }
            if let removing,writes.deleted(removing.item.id) { self.removing = nil }
            if let target,writes.deleted(target.id) { replySession = nil }
            if let replyExport,writes.deleted(replyExport.reply) { self.replyExport = nil }
            if let highlighted,writes.deleted(highlighted.id) {
                stopLocating()
                removedHighlight = true
            }
            if let root,writes.deleted(root.id) {
                stopLocating()
                conversation = nil
                replySession = nil
                removing = nil
            }
        }
        .alert("屏蔽正文关键词",isPresented:$showKeyword) {
            TextField("按原文匹配",text:Binding(get:{keyword ?? ""},set:{keyword = $0}))
            Button("取消",role:.cancel) { keyword = nil }
            Button("添加") { add(.keyword,keyword ?? ""); keyword = nil }
        }
        .alert("已添加本地评论规则",isPresented:Binding(get:{undo != nil},set:{ if !$0 { undo = nil } }),presenting:undo) { change in
            Button("撤销") {
                var current = LocalCommentRules.read(commentRules)
                if current.undo(change),let bytes = try? JSONEncoder().encode(current) { commentRules = bytes }
            }
            Button("好",role:.cancel) {}
        } message: { change in
            Text(change.added.kind.title + " · " + change.added.value)
        }
        .problem($failure)
        .onChange(of:listKey) { previous,next in
            postVisit = UUID()
            publishing?.cancel()
            // A located floor can use this view without a shared page.
            // Preserve its draft across sorting, never across destinations.
            if (previous.subject.type == 1 || next.subject.type == 1) &&
                (previous.subject != next.subject || previous.root != next.root || previous.scope != next.scope) {
                standaloneDraft = VideoReplyDraft()
                editing = false
                replyEditing = false
            }
            dissolving?.effect.skip()
            removing = nil
            visibilityTarget = nil
            conversation = nil
            openedThread = nil
            if target != nil { publishing?.cancel(); replySession = nil }
        }
        .onChange(of:library.historyScope) {
            discardCommentProjection()
            privateReplyIDs.removeAll()
            showRules = false
            clearPrivateDrafts()
            clearReply()
            localTranslation = VideoCommentTranslations()
            publishing?.cancel(); standaloneDraft.clear(); replySession = nil; openedThread = nil
            previews.removeAll(); previewRefused = nil; undo = nil; removing = nil
        }
        .onDisappear {
            postVisit = UUID()
            dissolving?.effect.skip()
            removalPresentation = UUID()
            removing = nil
            publishing?.cancel()
        }
        .onChange(of:animateRemoval) { if !animateRemoval { dissolving?.effect.skip() } }
        .confirmationDialog("删除这条评论？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { request in
            Button("删除评论", role: .destructive) {
                remove(request,reading:bookmark(branches))
            }
        }
    }
    private func clearPrivateDrafts() {
        postVisit = UUID()
        publishing?.cancel()
        replySession?.value.clear()
        replySession = nil
        if subject.type == 1 {
            // The prior account's owner is no longer returned by changesOwner.
            for owner in [initial,parentComments,portrait?.page].compactMap({ $0 }) where owner.subject == subject {
                owner.replyDrafts.reset()
                owner.commentDraft.clear()
            }
            threadMemory?.composer.clear()
            standaloneDraft.clear()
        }
    }
    private func clearReply() {
        guard replySession == nil else { return }
        replyFailure = nil
        replyEditing = false
    }
    private func postStatus(_ entry:Posts.Entry) -> String {
        switch entry.phase {
        case .preparing:return "正在准备评论…"
        case .uploading(let completed,let total):
            if completed == total { return "已上传 \(total) 张图片，正在准备提交评论。" }
            return "正在上传第 \(completed+1)/\(total) 张图片，评论尚未提交。"
        case .posting:return "已提交，正在等待 B 站返回评论编号。"
        case .confirmed(let id):return "上一条已发布，评论编号 \(id)。当前编辑内容已保留。"
        case .unknown:return entry.sync ? "发布结果未确认。请先查看评论和动态，避免重复发布。" :
            "发布结果未确认。请先查看评论，避免重复发送。"
        }
    }
    @ViewBuilder private func transferNotice(_ entry:Posts.Entry,value:VideoReplyDraft,reply:Bool) -> some View {
        let local = value.pending == entry.token && entry.phase.canCancel
        let stopping = entry.stopping || (local && value.transfer?.stopping == true)
        VStack(alignment:.leading,spacing:5) {
            HStack {
                if !entry.phase.finished { ProgressView().controlSize(.small) }
                Text(stopping ? "正在停止，评论不会提交。" : postStatus(entry))
                    .foregroundStyle(.secondary)
                if local,!stopping {
                    Button("取消发送") {
                        guard canAct,replyScene == .active,!picture,!library.privacy.locked,!library.showLogin,
                              (reply ? replySession?.value === value : composerDraft === value),
                              value.stopPreparation(entry.token) else { return }
                        if let key = postKey(reply ? target : nil) {
                            library.videoPosts.stop(key,token:entry.token)
                        }
                    }.buttonStyle(.bordered).accessibilityIdentifier("comment-stop-upload")
                }
            }
            if case let .uploading(count,total) = entry.phase {
                ProgressView(value:Double(count),total:Double(total))
                    .accessibilityLabel("图片上传进度").accessibilityValue("\(count) / \(total)")
            }
            if entry.phase.finished,entry.pictures > 0 {
                Text("本次提交了 \(entry.pictures) 张图片，请以实际发布内容为准。").foregroundStyle(.secondary)
            }
        }.font(.footnote).accessibilityIdentifier("comment-post-progress")
    }
    @ViewBuilder private func pendingNotice(_ value:VideoReplyDraft,reply:Bool) -> some View {
        if let key = postKey(reply ? target : nil),let entry = library.videoPosts.entry(key),!library.privacy.locked {
            VStack(alignment:.leading,spacing:6) {
                transferNotice(entry,value:value,reply:reply)
                if entry.phase.finished {
                    if let lookup = Posts.Lookup(subject:subject,scope:key.scope,root:key.root,recipient:key.target,
                                                 viewer:library.account?.id,privacy:false,entry:entry) {
                        CommentPostLookupButton(lookup:lookup,current:{
                            key == postKey(reply ? target : nil) && library.videoPosts.entry(key) == entry &&
                                canAct && !working && !picture && (reply ? replySession?.value === value : composerDraft === value)
                        }).id(entry.token).buttonStyle(.bordered)
                        if lookup.sync {
                            CommentDynamicLookupButton(lookup:lookup,current:{
                                key == postKey(nil) && library.videoPosts.entry(key) == entry &&
                                    canAct && !working && !picture && composerDraft === value
                            }).id(lookup.token.uuidString + "-dynamic")
                        }
                    }
                    HStack {
                        Button("刷新评论") {
                            guard key == postKey(reply ? target : nil),library.videoPosts.entry(key) == entry,
                                  canAct,!working,!page.busy,!library.privacy.locked else { return }
                            if reply,replySession?.retained == true { replySession = nil }
                            Task { await load(true) }
                        }.disabled(page.busy)
                        CommentReceiptControl(uncertain:entry.phase == .unknown,sync:entry.sync) {
                            guard key == postKey(reply ? target : nil),canAct,!working,!library.privacy.locked,
                                  replyScene == .active,library.videoPosts.entry(key) == entry else { return }
                            library.videoPosts.acknowledge(key,entry:entry)
                            if reply { replyFailure = nil }
                        }.id(entry.token)
                    }.buttonStyle(.bordered)
                }
            }.font(.footnote).accessibilityIdentifier("comment-post-session")
        } else if let entry = value.transfer,!library.privacy.locked {
            transferNotice(entry,value:value,reply:reply)
        } else if let entry = value.localReceipt,!library.privacy.locked {
            VStack(alignment:.leading,spacing:6) {
                transferNotice(entry,value:value,reply:reply)
                if videoActions,privateComments,
                   let lookup = Posts.Lookup(subject:subject,scope:library.historyScope,root:root?.id,
                                             recipient:reply ? target?.id : nil,viewer:library.account?.id,
                                             privacy:true,entry:entry) {
                    CommentPostLookupButton(lookup:lookup,current:{
                        value.localReceipt == entry && canAct && !working && !picture && privateComments &&
                            (reply ? replySession?.value === value : composerDraft === value)
                    }).id(entry.token).buttonStyle(.bordered)
                    if lookup.sync {
                        CommentDynamicLookupButton(lookup:lookup,current:{
                            value.localReceipt == entry && canAct && !working && !picture &&
                                privateComments && composerDraft === value
                        }).id(lookup.token.uuidString + "-dynamic")
                    }
                }
                HStack {
                    Button("刷新评论") {
                        guard value.localReceipt == entry,canAct,!working,!page.busy,!library.privacy.locked else { return }
                        if reply,replySession?.retained == true { replySession = nil }
                        Task { await load(true) }
                    }.disabled(page.busy)
                    CommentReceiptControl(uncertain:entry.phase == .unknown,sync:entry.sync) {
                        guard canAct,!working,!library.privacy.locked,replyScene == .active,value.localReceipt == entry else { return }
                        value.acknowledge(entry)
                        if reply { replyFailure = nil }
                    }.id(entry.token)
                }.buttonStyle(.bordered)
            }.font(.footnote).accessibilityIdentifier("comment-post-unconfirmed")
        } else if videoActions,let notice = value.interruption,!library.privacy.locked,!library.showLogin {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:4) {
                    Text("上次评论未提交，草稿已保留。")
                    if notice.total > 0 {
                        Text("已上传 \(notice.completed)/\(notice.total) 张图片。再次发布会重新上传所有配图。")
                    }
                }
                Spacer(minLength:4)
                Button("关闭提示",systemImage:"xmark") { value.hideInterruption(notice.token) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }.font(.footnote).foregroundStyle(.secondary).privacySensitive()
                .accessibilityIdentifier("comment-send-interrupted")
        }
    }
    private func replyEditor(_ session:ReplyEditor) -> some View {
        let item = session.item
        let value = session.value
        let button = value.sendButton(postVisit)
        let replyPictures = value.attachments
        let text = Binding<String>(get:{ activeReply(session) ? value.text : "" },set:{ next in
            guard activeReply(session),!working else { return }
            value.replace(next)
        })
        return NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text(item.text).lineLimit(3).videoReadingText(enabled:subject.type == 1)
                        .font(.callout).foregroundStyle(.secondary)
                    Group {
                    if videoActions {
                        CommentMentionField(draft:value,focus:$replyEditing,reply:true,enabled:!working,
                            scope:library.historyScope,parent:subject.id+"/"+item.id,
                            current:{ activeReply(session) && !working && !picture },
                            replyToName:item.name,inputHint:childHint,pictures:replyPictures)
                    } else {
                        TextField("写下回复",text:text,axis:.vertical)
                            .lineLimit(3...8).textFieldStyle(.roundedBorder).focused($replyEditing)
                            .accessibilityIdentifier("comment-reply-field")
                    }
                    if library.account != nil {
                        if videoActions {
                            VideoReplyPictures(draft:value,subject:subject,root:root?.id,recipient:item.id,
                                current:{ activeReply(session) && !working && !picture && !inputDisabled })
                                .id(session.id)
                        } else { PicturePicker(draft:replyPictures,use:.comment) }
                    }
                    if session.retained,value.hasContent {
                        Text(session.restored ? "已恢复这条回复的草稿。离开当前视频评论页后可能清除。" :
                             "关闭后可在当前视频评论页继续回复。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("丢弃这条回复的草稿",role:.destructive) {
                            guard activeReply(session),!working,!value.preparingPictures else { return }
                            value.clear()
                            replySession = nil
                        }
                        .disabled(value.preparingPictures)
                        .accessibilityIdentifier("comment-discard-reply-draft")
                    }
                    }.disabled(working || value.pending != nil)
                    pendingNotice(value,reply:true)
                    if let replyFailure { Text(replyFailure).font(.footnote).foregroundStyle(.red) }
                }.frame(maxWidth:.infinity,alignment:.leading).padding().disabled(!activeReply(session))
            }
            .navigationTitle("回复 @" + item.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(session.retained && value.hasContent ? "留存草稿" : "取消回复") {
                        if replySession?.id == session.id { replySession = nil }
                    }.disabled(working || value.preparingPictures)
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("发布") {
                        guard activeReply(session),!working else { return }
                        publish(button,reply:item,editor:session)
                    }
                    .disabled(!activeReply(session) || working || value.pending != nil || value.localReceipt != nil ||
                              postHeld(item) || value.preparingPictures ||
                              (value.text.trimmed.isEmpty && replyPictures.photos.isEmpty))
                }
            }
            .task(id:item.id) {
                await Task.yield()
                if !Task.isCancelled,activeReply(session) { replyEditing = true }
            }
        }.presentationDetents([.medium,.large]).interactiveDismissDisabled(working || value.preparingPictures)
    }
    private func beginReply(_ item:Remark) {
        guard canAct,!working,target == nil,openedThread == nil,conversation == nil,
              !inputDisabled,!confirmed.deleted(item.id),dialogVisit == nil || !page.busy else { return }
        if root?.id == item.id,dialogVisit == nil {
            guard item.canReply else { return }
            stopLocating(keepExcerpt:true)
            if library.account == nil { library.showLogin = true }
            else { editing = true }
            return
        }
        let action = ReplyPrimaryTap.resolve(canReply:item.canReply && root?.canReply != false,
            hasThread:root == nil && (item.replies > 0 || !item.previews.isEmpty))
        editing = false
        switch action {
        case .reply:
            let body = replyBody(item)
            replyFailure = nil
            replySession = ReplyEditor(id:body.value.session,item:item,scope:library.historyScope,
                privacy:privateComments,retained:body.retained,restored:body.value.hasContent,value:body.value)
        case .thread: openThread(item)
        case .none: break
        }
    }
    private var composer: some View {
        let value = composerDraft
        let session = value.session
        let button = value.sendButton(postVisit)
        return VStack(alignment: .leading) {
            pendingNotice(value,reply:false)
            Group {
            if library.account != nil {
                if videoActions {
                    VideoReplyPictures(draft:value,subject:subject,root:root?.id,recipient:nil,
                        current:{ canAct && target == nil && !working && !picture && !inputDisabled &&
                                  openedThread == nil && composerDraft === value && postVisit == button.visit &&
                                  value.session == session })
                        .id(value.session)
                } else { PicturePicker(draft:pictures,use:.comment) }
                if root == nil && target == nil && (editing || value.hasContent) {
                    Toggle("同时公开发布到动态",isOn:Binding(get:{ value.syncDynamic },set:{ next in
                        guard postVisit == button.visit,value.session == session,composerDraft === value,target == nil,!working,
                              value.pending == nil,!library.privacy.locked,!library.showLogin else { return }
                        value.syncDynamic = next
                    })).font(.footnote)
                }
            }
            HStack(alignment: .bottom) {
                if videoActions {
                    CommentMentionField(draft:value,focus:$editing,
                        reply:false,enabled:!working,scope:library.historyScope,parent:subject.id+"/"+(root?.id ?? "0"),
                        current:{ canAct && target == nil && !working && !picture && openedThread == nil &&
                                  postVisit == button.visit && composerDraft === value && value.session == session },
                        replyToName:root?.name ?? "",
                        inputHint:root == nil ? (pageHeader?.mainHint ?? "") : childHint.or("写下回复"),pictures:pictures)
                } else {
                    TextField("写下评论", text: Binding(get:{ value.text },set:{ value.replace($0) }), axis: .vertical).lineLimit(1...6)
                        .textFieldStyle(.roundedBorder).focused($editing).accessibilityIdentifier("comment-compose")
                }
                Button("发布") { publish(button) }.buttonStyle(.borderedProminent)
                    .disabled(working || value.localReceipt != nil || postHeld(nil) || value.preparingPictures ||
                              (draft.trimmed.isEmpty && pictures.photos.isEmpty))
            }
            }.disabled(working || value.pending != nil)
        }
    }
    private var placeholder:some View {
        Button("此评论已在本机屏蔽，管理规则") { showRules = true }
            .font(.footnote).foregroundStyle(.secondary)
    }
    private func add(_ kind:CommentMatch,_ value:String) {
        var current = LocalCommentRules.read(commentRules)
        guard let edit = current.add(kind,value),let bytes = try? JSONEncoder().encode(current) else {
            failure = "规则已存在或格式不正确"
            return
        }
        commentRules = bytes
        undo = edit
    }
    @ViewBuilder private func replyExports(_ item:Remark,compact:Bool) -> some View {
        if canExportReply,
           let link = ReplySharePolicy.address(subject:subject,item:item,root:root?.id,source:replySource) {
            let key = listKey
            if compact {
                Button("复制用户名",systemImage:"person.crop.rectangle") {
                    guard canExportReply,key == listKey,!confirmed.deleted(item.id) else { return }
                    UIPasteboard.general.string = item.shareExtras.author
                }
            } else if item.shareExtras.allowed {
                ShareLink(item:ReplySharePolicy.plain(item,address:link)) {
                    Label("分享评论",systemImage:"square.and.arrow.up")
                }
            }
            Button("保存评论图片",systemImage:"photo") {
                guard canExportReply,replyExport == nil,key == listKey,!confirmed.deleted(item.id),
                      ReplySharePolicy.address(subject:subject,item:item,root:root?.id,source:replySource) == link,
                      !LocalCommentFilter(LocalCommentRules.read(commentRules)).blocks(item.content) else { return }
                editing = false
                replyExport = ExportVisit(key:key,reply:item.id,document:ReplySharePolicy.document(item,address:link,source:replySource))
            }.accessibilityIdentifier("comment-save-card-"+item.id)
            Divider()
        }
    }
    private func markAuthor(_ mid:Int,as feedback:Projection.Options.Feedback,key:ListKey) {
        guard key == listKey,canAct,videoActions,!privateComments,!library.privacy.locked,
              mid > 0,mid != commentCreator,mid != library.account?.id else { return }
        var current = LocalCommentRules.read(commentRules)
        guard current.detection.ai else { return }
        current.detection.set(feedback,for:mid)
        if let bytes = try? JSONEncoder().encode(current) { commentRules = bytes }
        else { failure = "未能保存本机标记" }
    }
    @ViewBuilder private func blockActions(_ item:Remark) -> some View {
        let mid = item.content.author
        let key = listKey
        let options = LocalCommentRules.read(commentRules).detection
        if videoActions,options.ai,!privateComments,mid > 0,mid != commentCreator,mid != library.account?.id {
            if !options.allowed.contains(mid) {
                Button("此作者不作 AI 识别") { markAuthor(mid,as:.allow,key:key) }
            }
            if !options.confirmed.contains(mid) {
                Button("在本机标记为 AI 作者") { markAuthor(mid,as:.confirm,key:key) }
            }
            if options.allowed.contains(mid) || options.confirmed.contains(mid) {
                Button("恢复自动识别此作者") { markAuthor(mid,as:.reset,key:key) }
            }
        }
        if item.mid > 0 { Button("屏蔽该 UID") { add(.author,String(item.mid) + " " + item.name) } }
        if !item.content.name.trimmed.isEmpty {
            Button("屏蔽完整昵称") { add(.exactNickname,item.content.name) }
            Button("屏蔽昵称包含该名称的用户") { add(.nickname,item.content.name) }
        }
        Button("屏蔽正文关键词…") { keyword = String(item.text.prefix(160)); showKeyword = true }
        Button("管理屏蔽规则") { showRules = true }
    }
    private func row(_ item:Remark,filter:LocalCommentFilter,replyTo:String? = nil,tree:Bool = false) -> some View {
        let allowed = canExportReply && target == nil && openedThread == nil && conversation == nil &&
            replyExport == nil && !searchingComments && removing == nil && !library.showLogin
        return foldable(item,filter:filter,tree:tree) {
            BpxReplyMenuHost(item:item,allowed:allowed) { choice in
                replyRowContent(item,filter:filter,replyTo:replyTo,tree:tree,choice:choice)
            }
        }
    }
    private func sampleRows(_ item:Remark,key:PreviewKey,filter:LocalCommentFilter) -> [CommentPreview] {
        guard previewVisible else { return [] }
        let source = privateComments ? item.previews : (previews[key]?.rows ?? item.previews)
        return confirmed.supplements(source,for:item.id).filter {
            (subject.type != 1 || VideoCommentPolicy.Preview.belongs($0.content,to:subject,root:item.id)) &&
            filter.classified($0.content,under:item.id) && !filter.blocks($0.content)
        }
    }
    private func sampleCurrent(_ reply:CommentPreview?,item:Remark,key:PreviewKey,filter:LocalCommentFilter) -> Bool {
        guard canAct,!working,!picture,!searchingComments,!showRules,target == nil,openedThread == nil,
              !library.showLogin,!library.privacy.locked,filter.rules == LocalCommentRules.read(commentRules),
              !confirmed.deleted(item.id),let live = page.items.first(where:{ $0.id == item.id }),
              live.content == item.content,previewKey(live) == key else { return false }
        let input = detectionInput(displayedRows,rules:filter.rules)
        let latest = displayFilter(filter.rules,input:input)
        guard latest.classified(live.content),!latest.blocks(live.content),
              latest.projection?.decision(live.content) == filter.projection?.decision(item.content) else { return false }
        guard let reply else { return true }
        return latest.projection?.decision(reply.content) == filter.projection?.decision(reply.content) &&
            sampleRows(live,key:key,filter:latest).contains { $0.id == reply.id && $0.content == reply.content }
    }
    @ViewBuilder private func sample(_ item:Remark,filter:LocalCommentFilter) -> some View {
        let key = previewKey(item)
        let rows = sampleRows(item,key:key,filter:filter)
        let demand = previewVisible && !privateComments && !picture && !library.privacy.locked &&
            !library.showLogin && !blocksDetailReturn && item.previews.count < key.count ? key : nil
        Group {
            if videoActions,videoPage != nil,portrait == nil {
                VideoReplySample(subject:subject,parent:item,replies:rows,limit:previewLimit,creator:commentCreator,filter:filter,
                    likes:previewLikes && !privateComments,
                    state:{ reply in
                        let host = changesOwner
                        return (host?.pendingReaction(reply.id) ?? confirmed.reaction(reply),
                                working || host?.reacting(reply.id) == true || host?.removingReply(reply.id) == true)
                    },
                    like:{ reply,before in
                        Task { await reactToPreview(reply,before:before,parent:item,key:key,filter:filter) }
                    },
                    current:{ sampleCurrent($0,item:item,key:key,filter:filter) },
                    open:{ reply in
                        let route = reply.flatMap { VideoCommentPolicy.Preview.route($0,in:item,subject:subject) }
                        openThread(item,route:privateComments ? nil : route)
                    })
                    .id(key)
            } else {
                replies(item) {
                    VStack(alignment:.leading,spacing:6) {
                        ForEach(Array(rows.prefix(key.count))) { snippet in
                            if let label = filter.projection?.decision(snippet.content).label {
                                Text(label + " · 在楼中楼查看").lineLimit(1).foregroundStyle(.secondary)
                            } else {
                                let name = Text(verbatim:snippet.content.name + "  ").font(.footnote)
                                Text("\(name)\(Text(verbatim:snippet.content.body))")
                                    .videoReadingText(enabled:subject.type == 1).lineLimit(2).foregroundStyle(.primary)
                            }
                        }
                        Text("查看 \(max(item.replies,item.snippets.count)) 条回复 ›").foregroundStyle(.tint)
                    }.font(.footnote).frame(maxWidth:.infinity,alignment:.leading)
                        .padding(10).background(.quaternary,in:.rect(cornerRadius:10))
                }.buttonStyle(.plain)
                .accessibilityIdentifier("comment-replies-\(item.id)")
                .accessibilityValue("预览 \(min(key.count,rows.count)) 条")
            }
        }
        .modifier(CommentSampleVisibility(key:demand,load:{ await loadPreview(item,key:$0) }))
    }
    @ViewBuilder private func visibilityAction(_ item:Remark) -> some View {
        if videoActions,!privateComments,library.account?.id == item.mid,
           let key = CommentVisibilityPolicy.Target(subject:subject,reply:item.id,parent:root?.id,
               scope:library.historyScope,author:item.mid) {
            Button("查看评论可见性",systemImage:"eye") {
                guard canAct,!working,!picture,!privateComments,!confirmed.deleted(item.id),
                      key.scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return }
                editing = false
                visibilityTarget = key
            }.accessibilityIdentifier("comment-visibility-"+item.id)
        }
    }
    private func replyRowContent(_ item:Remark,filter:LocalCommentFilter,replyTo:String?,tree:Bool,
                                 choice:Binding<BpxRowChoice?>?) -> some View {
        let pending = changesOwner?.pendingReaction(item.id)
        let reacted = pending ?? confirmed.reaction(CommentPreview(confirmed:item))
        let busy = changesOwner?.reacting(item.id) == true || changesOwner?.removingReply(item.id) == true
        let deletion = Removal(item:item,list:listKey,cursor:ObjectIdentifier(page),
                               source:changesOwner.map { ObjectIdentifier($0) },
                               presentation:removalPresentation,privacy:privateComments)
        let dialog = canStyleReplies && item.id != root?.id ? VideoConversationPolicy.Key(floor:floor,anchor:item) : nil
        let open: (() -> Void)? = dialog.map { key in { openConversation(item,key:key) } }
        let profile = Media.author(item.mid,item.name,item.face)
        return HStack(alignment: .top, spacing: 10) {
            if let profile {
                NavigationLink(value: profile) {
                    Cover(item.face, symbol: "person.fill").frame(width: 36, height: 36).clipShape(Circle())
                }
                .anchorPreference(key:ReplyAvatarPosition.self,value:.bounds) { tree ? $0 : nil }
            } else if tree {
                Image(systemName:"person.crop.circle.fill")
                    .resizable().frame(width:36,height:36).foregroundStyle(.secondary).accessibilityHidden(true)
                    .anchorPreference(key:ReplyAvatarPosition.self,value:.bounds) { $0 }
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(item.name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        visibilityAction(item)
                        replyExports(item,compact:false)
                        if let choice {
                            BpxRowMenu(options:.comment(id:item.id,author:item.name,content:item.text),selection:choice)
                        }
                        blockActions(item)
                    } label: {
                        Image(systemName:"ellipsis").frame(width:30,height:24)
                    }.accessibilityLabel("评论操作")
                }
                if videoActions { CommentMetadataLine(item:item) }
                if let replyTo {
                    Text(verbatim:replyTo).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                message(item,allowReply:true)
                PictureStrip(images:item.pictures,replyAspect:item.singleAspect)
                if !videoActions { Text(item.date).font(.caption).foregroundStyle(.secondary) }
                CommentReactionBar(id:item.id,reaction:reacted,busy:busy,replyDisabled:inputDisabled,
                    owned:item.mid == library.account?.id,like:{ Task { await changeReaction(item,positive:true) } },
                    dislike:{ Task { await changeReaction(item,positive:false) } },reply:{ beginReply(item) },
                    remove:{ if currentRemoval(deletion) { removing = deletion } },
                    label:videoActions ? item.footerLabel : nil,conversation:open,
                    conversationDisabled:working || picture,borrow:profile != nil && !tree)
                    .disabled(working || (dialogVisit != nil && page.busy))
                if root == nil && (item.replies > 0 || !item.snippets.isEmpty) {
                    sample(item,filter:filter)
                }
            }
        }.contextMenu {
            if item.canReply && !inputDisabled {
                Button("回复",systemImage:"arrowshape.turn.up.left") { beginReply(item) }
            }
            Button("复制正文",systemImage:"doc.on.doc") {
                if canAct,!confirmed.deleted(item.id) { UIPasteboard.general.string = item.text }
            }
            visibilityAction(item)
            replyExports(item,compact:true)
            if let choice {
                BpxRowMenu(options:.comment(id:item.id,author:item.name,content:item.text),selection:choice)
            }
            blockActions(item)
        }
        .modifier(ReplyDissolveRow(owned:videoActions && item.mid == library.account?.id,
                                   run:removalEffect(item.id)))
    }
    @ViewBuilder private func replies<Label:View>(_ item:Remark,@ViewBuilder label:() -> Label) -> some View {
        if seek != nil { Button { openThread(item) } label: { label() } }
        else { NavigationLink { thread(item) } label: { label() } }
    }
    private func thread(_ item: Remark) -> some View {
        ScrollView { Discussion(subject: subject, root: item) }
            .navigationTitle("评论详情").navigationBarTitleDisplayMode(.inline)
            .avoidAudioBar()
    }
    private func load(_ reset: Bool) async {
        // Explicit pagination, retry and refresh are user navigation.
        // Neither should replay an entry jump from a previous page.
        stopLocating(keepExcerpt:(!reset || page.error != nil) && (location.canResume || location.run != nil))
        await appendOrRefresh(reset)
    }
    private func appendOrRefresh(_ reset:Bool) async {
        if !reset,threading,!blocksDetailReturn,canAct,!page.busy,page.more != nil,
           let replyViewport,!replyViewport.moving.wrappedValue,
           let first = replyViewport.leading.wrappedValue,first != ReplyTop.head,
           page.items.contains(where:{ $0.id == first }) {
            let anchor = ReplyThreadPolicy.PageAnchor(id:first,frame:replyViewport.frames.visible[first],
                                                       scroll:replyViewport.frames.scroll)
            pageReading = PageReading(anchor:anchor,count:page.items.count,motion:replyViewport.motion.wrappedValue,
                                      list:listKey,cursor:ObjectIdentifier(page))
        }
        let saved = pageReading
        await readPage(reset)
        if let saved,pageReading == saved,saved.cursor == ObjectIdentifier(page),
           page.error != nil || page.items.count <= saved.count { pageReading = nil }
    }
    private func readPage(_ reset:Bool,first:MobileCommentPolicy.ThreadStart? = nil,
                          directed:VideoCommentPolicy.Entry.Run? = nil) async {
        if let root,confirmed.deleted(root.id) { return }
        if let dialogVisit { await loadConversation(dialogVisit,reset:reset); return }
        let key = listKey
        let cursor = page
        let children = max(root?.replies ?? 0,root?.previews.count ?? 0)
        func active() -> Bool {
            if let directed,privateComments || !canLocate(directed) { return false }
            return key == listKey && cursor === page && canAct &&
                key.root.map({ confirmed.deleted($0) }) != true &&
                (key.subject.type != 1 || key.scope.accepts(library.historyScope,loggedIn:library.account?.id))
        }
        if let videoPage {
            await videoPage.fetch(reset,children:children,stillCurrent:active)
        } else {
            if reset,root != nil { threadRefresh &+= 1 }
            let started = confirmed.revision
            let countOwner = replyViewport == nil ? nil : floor
            let balance = root.map { confirmed.replyBalance($0.id) } ?? 0
            if let countOwner,let root {
                let live = changesOwner?.selected.items.first(where:{ $0.id == root.id }) ?? root
                floorCount.enter(countOwner,declared:max(live.replies,live.previews.count),balance:balance)
            }
            await localPaging.fetch(cursor,reset:reset,subject:key.subject,root:key.root,sort:key.sort,
                scope:key.scope,expectedCount:0,knownChildren:children,current:active,
                threadStart:first,directed:directed != nil || highlighted != nil && reset,
                onScreen:{ displayedRows },
                merge:{ rows,restart in
                    if let root = key.root { return confirmed.replies(rows,root:root,includeSends:false) }
                    return confirmed.main(rows,includeSends:restart,started:started)
                }) { data,restart,_ in
                if restart || data.header != nil { childHeader = data.header }
                if root != nil {
                    if let countOwner {
                        floorCount.report(data.total,in:countOwner,reset:restart,started:balance)
                    }
                    if restart { replyTotal = nil }
                    if let total = data.total { replyTotal = max(total,replyTotal ?? 0) }
                }
            }
            if active(),readBlock != nil || childHeader?.disabled == true {
                VideoCommentPreviewCache.shared.invalidate(key.subject)
            }
        }
    }
    // Reserve the task before yielding. Two taps in the same run-loop pass
    // must not replace the cancellation handle of the first upload.
    private func publish(_ button:Posts.SendButton,reply recipient:Remark? = nil,editor:ReplyEditor? = nil) {
        let value = editor?.value ?? composerDraft
        guard button.accepts(value.sendButton(postVisit),pending:value.pending),
              publishing == nil,postTicket == nil,!working,!value.preparingPictures,value.localReceipt == nil,
              !postHeld(recipient),replyScene == .active,!library.privacy.locked,!library.showLogin else { return }
        let scope = library.historyScope
        let token = UUID()
        postTicket = token
        publishing = Task { @MainActor in
            defer {
                if postTicket == token {
                    postTicket = nil
                    publishing = nil
                }
            }
            guard !Task.isCancelled,postTicket == token,replyScene == .active,
                  scope == library.historyScope,value === (editor?.value ?? composerDraft),!value.preparingPictures,
                  button.accepts(value.sendButton(postVisit),pending:value.pending) else { return }
            await post(reply:recipient,editor:editor,token:token)
        }
    }
    private func post(reply recipient:Remark?,editor:ReplyEditor?,token:UUID) async {
        guard !Task.isCancelled,canAct,!working,!library.privacy.locked,target?.id == recipient?.id,
              editor?.item.id == recipient?.id,editor.map({ activeReply($0) }) ?? true,
              !inputDisabled,recipient.map({ confirmed.deleted($0.id) }) != true,
              dialogVisit == nil || recipient != nil else { return }
        guard let me = library.account else {
            if recipient != nil { replyFailure = "请先登录后再回复" }
            else { library.showLogin = true }
            return
        }
        let value = editor?.value ?? composerDraft
        let captured = value.version
        let privacyAtSend = privateComments
        let attachments = value.attachments
        let message = value.text
        guard !value.preparingPictures,!message.trimmed.isEmpty || !attachments.photos.isEmpty else { return }
        let key = listKey
        let current = page
        let thread = root ?? recipient
        let child = root == nil ? nil : recipient
        let sync = thread == nil && value.syncDynamic
        let mentions = CommentMentionPolicy.ids(value.mentions,text:message,message:message.trimmed)
        let visit = postVisit
        let delivery = postKey(recipient)
        guard !videoActions || privacyAtSend || delivery != nil else { return }
        guard key.scope.primary == me.id,portrait?.beginWrite() != false else { return }
        defer { portrait?.endWrite() }
        guard let preparation = publishing,value.beginSend(token,sync:sync,preparing:preparation) else { return }
        if let delivery,!library.videoPosts.begin(delivery,token:token,sync:sync,pictures:captured.photos.count) {
            value.finish(token)
            return
        }
        working = true
        defer {
            if let delivery { library.videoPosts.finish(delivery,token:token) }
            value.finish(token,interruptedDraft:videoActions ? captured : nil)
            working = false
        }
        func active() -> Bool {
            postTicket == token && visit == postVisit && canAct && !inputDisabled &&
                !library.privacy.locked && !library.showLogin && !Task.isCancelled &&
                privacyAtSend == privateComments && (editor.map({ activeReply($0) }) ?? (value === composerDraft)) &&
                recipient.map({ confirmed.deleted($0.id) }) != true && library.account?.id == me.id && listKey == key &&
                current === page && target?.id == recipient?.id
        }
        var submitted = false
        do {
            let imageList = try attachments.snapshot(for:me.id)
            let progress:@MainActor @Sendable (Int) -> Void = { [library] count in
                guard !Task.isCancelled,key.scope == library.historyScope,library.account?.id == me.id,
                      !library.privacy.locked,!library.showLogin,
                      UserDefaults.standard.bool(forKey:"privateMode") == privacyAtSend,
                      value.uploaded(count,token:token) else { return }
                if let delivery { library.videoPosts.uploaded(delivery,token:token,completed:count) }
            }
            let upload = try await Service.shared.prepareComment(imageList,scope:key.scope,privacy:privacyAtSend,
                progress:{ count in await progress(count) })
            guard active(),value.pending == token,captured.completed(by:value.version,loading:attachments.loading),
                  replyScene == .active,UIApplication.shared.applicationState == .active else { return }
            guard value.transfer?.phase.canDispatch == true,
                  imageList.isEmpty || upload.pictures?.isEmpty == false else {
                throw Failure("未收到完整的图片上传凭据，评论尚未提交。草稿已保留。")
            }
            var params = try subject.submission(message,thread:thread,reply:child,pictures:upload.pictures,sync:sync)
            params["at_name_to_mid"] = try CommentPostPolicy.encoded(mentions)
            if let delivery {
                guard delivery == postKey(recipient),replyScene == .active,
                      library.videoPosts.dispatch(delivery,token:token) else { return }
            }
            // Dispatch exactly once. A navigation, lock or cancellation
            // during preparation prevents this step. A later disappearance
            // must still allow the server's one receipt to arrive.
            guard value.dispatch(token) else { return }
            submitted = true
            publishing = nil
            let write = VideoCommentPreviewCache.shared.beginWrite(key.subject)
            defer { VideoCommentPreviewCache.shared.endWrite(write) }
            let receipt = try await Service.shared.postComment(params,scope:key.scope,version:upload.version,privacy:privacyAtSend)
            guard privacyAtSend == privateComments,library.historyScope == key.scope,library.account?.id == me.id else { return }
            if let delivery,library.videoPosts.entry(delivery)?.token != token { return }
            if videoActions,!CommentPostPolicy.matches(receipt.data,id:receipt.id,subject:key.subject,
                user:me.id,root:thread?.id,parent:child?.id ?? thread?.id) {
                throw CommentPostPolicy.Unconfirmed()
            }
            // An ID confirms publication even if the server omitted the row.
            // Do not synthesize a blank card or clear a newer editing session.
            let visible = active() && replyScene == .active
            let cleared = value.complete(captured,token:token,visible:visible)
            if !cleared {
                if let delivery { library.videoPosts.finish(delivery,token:token,result:.confirmed(receipt.id)) }
                else { value.finish(token,result:.confirmed(receipt.id)) }
            }
            if !privacyAtSend,UserDefaults.standard.bool(forKey:"logComments") {
                library.saveReceipt(PostReceipt(id:receipt.id,oid:key.subject.id,type:key.subject.type,
                    root:thread?.id ?? receipt.id,text:params["message"] ?? message,when:Int(Date.now.timeIntervalSince1970)))
            }
            guard visible else { return }
            if cleared {
                if recipient == nil { editing = false }
                else if replySession?.id == editor?.id { replySession = nil }
            }
            if var fresh = CommentPostPolicy.row(receipt.data,id:receipt.id,user:me.id) {
                // The reply service sometimes omits parent. The confirmed
                // composer target is authoritative for this local echo.
                if let thread {
                    VideoConversationPolicy.confirm(&fresh,root:thread.id,child:child)
                }
                let known:Bool
                if let recipient,root == nil {
                    let live = page.items.first(where:{ $0.id == recipient.id }) ?? recipient
                    known = (previews[previewKey(live)] ?? live.previews).contains { $0.id == fresh.id }
                } else { known = displayedRows.contains { $0.id == fresh.id } }
                guard record(.sent(fresh,known:known),under:thread) else { return }
                if let floor {
                    if !page.items.contains(where:{ $0.id == fresh.id }) { sentReplies.include(fresh,for:floor) }
                    dialogChange?(.sent(fresh))
                }
            } else { await load(true) }
        } catch {
            if submitted && (error is CommentPostPolicy.Unconfirmed || error is CancellationError) {
                if let delivery {
                    library.videoPosts.finish(delivery,token:token,result:.unknown)
                } else {
                    // Private browsing keeps even the pending notice local.
                    value.finish(token,result:.unknown)
                }
            } else if active(),!(error is CancellationError) {
                let message:String
                if !submitted,case let .uploading(done,total) = value.transfer?.phase,done < total {
                    let detail = (error as? Failure)?.message ?? "请检查网络或重新选择图片。"
                    message = "第 \(done+1)/\(total) 张图片上传失败，评论尚未提交。草稿已保留。\(detail)"
                } else { message = error.localizedDescription }
                if recipient != nil { replyFailure = message }
                else { failure = message }
            }
        }
    }
    // The preview and full row enter this one writer only after a user tap.
    // Keep the captured page alive for its receipt if the sheet is dismissed.
    private func reactToVideo(_ sample:CommentPreview,under root:String?,positive:Bool,
                              owner:VideoCommentPage,user:Int) async throws -> Bool {
        let scope = library.historyScope
        let privacy = privateComments
        guard !Task.isCancelled,canAct,!picture,!library.privacy.locked,!library.showLogin,
              owner === changesOwner,owner.subject == subject,owner.session == scope,
              scope.primary == user,library.account?.id == user,
              let ticket = owner.beginReaction(sample,root:root,positive:positive) else { return false }
        defer { owner.endReaction(ticket) }
        var fields = subject.fields
        fields["rpid"] = ticket.reply
        fields["action"] = ticket.enable ? "1" : "0"
        let write = VideoCommentPreviewCache.shared.beginWrite(subject)
        defer { VideoCommentPreviewCache.shared.endWrite(write) }
        _ = try await Service.shared.scopedRequest(positive ? .likeReply : .hateReply,fields,scope:scope)
        guard scope == library.historyScope,library.account?.id == user else { return false }
        return owner.confirmReaction(ticket,share:!privacy && !privateComments && !library.privacy.locked)
    }
    private func reactToPreview(_ reply:CommentPreview,before:CommentWritePolicy.Reaction,
                                parent:Remark,key:PreviewKey,filter:LocalCommentFilter) async {
        guard previewLikes,!privateComments,!Task.isCancelled,let owner = videoPage,owner === changesOwner,
              sampleCurrent(reply,item:parent,key:key,filter:filter),confirmed.reaction(reply) == before,
              filter.projection?.decision(reply.content).label == nil,
              VideoCommentPolicy.Preview.route(reply,in:parent,subject:subject) != nil else { return }
        guard let me = library.account else { library.showLogin = true; return }
        working = true
        defer { working = false }
        do {
            _ = try await reactToVideo(reply,under:parent.id,positive:true,owner:owner,user:me.id)
        } catch {
            if !Task.isCancelled,owner === videoPage,owner.session == library.historyScope,
               !library.privacy.locked,!privateComments,key == previewKey(parent) {
                failure = error.localizedDescription
            }
        }
    }
    // Reserve synchronously while the confirmation dialog still belongs to
    // this list. No row, menu or sheet owns the lifetime of the service call.
    private func remove(_ request:Removal,reading:ReplyThreadPolicy.Reading?) {
        let scope = request.list.scope
        let item = request.item
        guard currentRemoval(request),scope.primary == item.mid,item.mid > 0,
              portrait?.beginWrite() != false else { return }
        let parent = ReplyThreadPolicy.parent(of:item,in:root)
        let owner = subject.type == 1 ? changesOwner : nil
        let ticket = owner?.beginRemoval(item,under:parent)
        guard owner == nil || ticket != nil else { portrait?.endWrite(); return }
        let effect = animateRemoval ? ReplyDissolve(reply:item.id) : nil
        let write = VideoCommentPreviewCache.shared.beginWrite(subject)
        let account = library
        working = true
        if let effect { dissolving = (request,effect) }
        Task { @MainActor in
            defer {
                VideoCommentPreviewCache.shared.endWrite(write)
                if let owner,let ticket { owner.endRemoval(ticket) }
                if let effect,dissolving?.effect === effect { dissolving = nil }
                working = false
                portrait?.endWrite()
            }
            if let effect {
                guard await effect.waitForRow() else { return }
            }
            // A closed sheet, resort or removed row only ends the animation.
            // Never send the pending request under another login or lock.
            guard scope.accepts(account.historyScope,loggedIn:account.account?.id),
                  !account.privacy.locked,!account.showLogin,
                  owner?.confirmed.deleted(item.id) != true else { return }
            var params = request.list.subject.fields
            params["rpid"] = item.id
            do {
                if request.list.subject.type == 1 {
                    _ = try await Service.shared.scopedRequest(.deleteReply,params,scope:scope)
                } else {
                    _ = try await Service.shared.owned(.deleteReply,params,user:item.mid)
                }
                guard scope.accepts(account.historyScope,loggedIn:account.account?.id) else { return }
                // Apply the receipt to the original page even after its
                // presenting view has gone. Only a live list may restore UI.
                if let owner,let ticket {
                    guard owner.confirmRemoval(ticket,under:parent) else { return }
                }
                guard canAct,!account.privacy.locked,sameRemovalTarget(request) else { return }
                if ticket == nil,!record(.removed(item.id),under:parent) { return }
                if parent != nil {
                    if let reading { threadReading = reading }
                    sentReplies.acknowledge([item.id],for:floor)
                    if floor != nil { removedInFloor.insert(item.id) }
                    dialogFallback.removeAll { $0.id == item.id }
                    dialogChange?(.deleted(item.id))
                }
                if highlighted?.id == item.id { removedHighlight = true }
                page.items.removeAll { $0.id == item.id }
                if target?.id == item.id { replySession = nil }
            } catch {
                if canAct,!account.privacy.locked,sameRemovalTarget(request) { failure = error.localizedDescription }
            }
        }
    }
    private func changeReaction(_ item:Remark,positive:Bool) async {
        guard !Task.isCancelled,canAct,!library.privacy.locked,!confirmed.deleted(item.id) else { return }
        guard let me = library.account else { library.showLogin = true; return }
        guard !working,portrait?.beginWrite() != false else { return }
        working = true
        defer { working = false; portrait?.endWrite() }
        let scope = library.historyScope
        let current = page
        let key = listKey
        let parent = ReplyThreadPolicy.parent(of:item,in:root)
        let action:Endpoint = positive ? .likeReply : .hateReply
        let source = confirmed.reaction(displayedRows.first(where:{ $0.id == item.id }) ?? item)
        if subject.type == 1,let host = changesOwner {
            do {
                let accepted = try await reactToVideo(CommentPreview(confirmed:source),under:parent?.id,
                                                      positive:positive,owner:host,user:me.id)
                guard accepted,!Task.isCancelled,canAct,!library.privacy.locked,key == listKey,
                      current === page,host === changesOwner,scope == library.historyScope,
                      !confirmed.deleted(item.id) else { return }
                let updated = confirmed.reaction(displayedRows.first(where:{ $0.id == item.id }) ?? source)
                if let index = page.items.firstIndex(where:{ $0.id == item.id }) { page.items[index] = updated }
                if let index = dialogFallback.firstIndex(where:{ $0.id == item.id }) { dialogFallback[index] = updated }
                dialogChange?(.updated(updated))
            } catch {
                if canAct,!Task.isCancelled,key == listKey,scope == library.historyScope,
                   current === page,host === changesOwner,!library.privacy.locked { failure = error.localizedDescription }
            }
            return
        }
        let enable = positive ? !source.liked : !source.disliked
        var params = subject.fields
        params["rpid"] = item.id
        params["action"] = enable ? "1" : "0"
        let write = VideoCommentPreviewCache.shared.beginWrite(subject)
        defer { VideoCommentPreviewCache.shared.endWrite(write) }
        do {
            if let portrait {
                _ = try await Service.shared.scopedRequest(action,params,scope:portrait.page.session)
            } else { _ = try await Service.shared.owned(action,params,user:me.id) }
            guard canAct,!library.privacy.locked,key == listKey,library.account?.id == me.id,
                  scope == library.historyScope,current === page,!Task.isCancelled else { return }
            // The page may have refreshed while the reaction was pending.
            // Change the action on its current row without reverting newer
            // previews, counts or metadata from that refresh.
            var copy = displayedRows.first(where:{ $0.id == item.id }) ?? source
            let wasLiked = copy.liked
            if positive { copy.liked = enable; copy.disliked = false }
            else { copy.disliked = enable; copy.liked = false }
            copy.likes = max(0,copy.likes)
            if copy.liked != wasLiked {
                copy.likes = copy.liked ? min(Int.max-1,copy.likes)+1 : max(0,copy.likes-1)
            }
            guard record(.reaction(copy),under:parent) else { return }
            if let i = page.items.firstIndex(where:{ $0.id == item.id }) { page.items[i] = copy }
            else if highlighted?.id == item.id,replyViewport == nil { page.items.insert(copy,at:0) }
            else if let i = dialogFallback.firstIndex(where:{ $0.id == item.id }) {
                dialogFallback[i] = copy
                if let floor,sentReplies.rows(for:floor,after:[]).contains(where:{ $0.id == item.id }) {
                    sentReplies.include(copy,for:floor)
                }
            } else if let floor,displayedRows.contains(where:{ $0.id == item.id }) { sentReplies.include(copy,for:floor) }
            dialogChange?(.updated(copy))
        } catch {
            if canAct,!Task.isCancelled,key == listKey,scope == library.historyScope,current === page { failure = error.localizedDescription }
        }
    }
}

struct ReplyMessage: View {
    let content:String
    let duration:Int
    let seek:((Double)->Void)?
    var reply:(()->Void)? = nil
    // Give time markers their own URL instead of attaching a tap recognizer
    // to the whole paragraph, which would trigger reply and seek together.
    private func prose(_ text:String) -> AttributedString {
        var value = AttributedString(text)
        if reply != nil {
            value.link = URL(string:"bilipai-reply://compose")
            value.foregroundColor = Color.primary
            value.underlineStyle = nil
        }
        return value
    }
    private var linked:AttributedString {
        var result = AttributedString()
        var from = content.startIndex
        for marker in ReplyMedia.moments(content,limit:duration) {
            result.append(prose(String(content[from..<marker.range.lowerBound])))
            var segment = AttributedString(String(content[marker.range]))
            segment.link = URL(string:"bilipai-time://seek/" + String(marker.seconds))
            result.append(segment)
            from = marker.range.upperBound
        }
        result.append(prose(String(content[from...])))
        return result
    }
    var body: some View {
        if let seek,duration > 0,!ReplyMedia.moments(content,limit:duration).isEmpty {
            Text(linked)
                .environment(\.openURL,OpenURLAction { url in
                    if url.scheme == "bilipai-reply",let reply { reply(); return .handled }
                    guard url.scheme == "bilipai-time",url.host == "seek",
                          let seconds = Int(url.lastPathComponent),(0...duration).contains(seconds) else { return .discarded }
                    seek(Double(seconds))
                    return .handled
                })
        } else if let reply {
            Text(content).contentShape(Rectangle()).onTapGesture(perform:reply)
                .accessibilityAction(named:Text("回复"),reply)
        } else { Text(content).textSelection(.enabled) }
    }
}

#if DEBUG && targetEnvironment(simulator)
// No live subject, sign-in, upload or comment write in this test.
struct DiscussionPreview:View {
    @Environment(Library.self) private var library
    @State private var memory:VideoCommentPage?
    var body:some View {
        ScrollView {
            if let memory {
                Discussion(subject:memory.subject,seek:{ _ in },initial:memory,duration:30)
            }
        }
        .modifier(DiscussionPosition(memory:memory,section:1,mediaKey:"fixture"))
        .navigationTitle("播放页评论")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:library.historyScope) { memory = VideoCommentPage(aid:777,session:library.historyScope) }
    }
}
#endif
