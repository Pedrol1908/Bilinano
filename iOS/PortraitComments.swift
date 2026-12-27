// GPL-3.0 · PortraitCommentSheet.kt and VideoCommentSheetHost.kt.
import SwiftUI

@MainActor @Observable final class PortraitCommentVisit:Identifiable {
    struct Thread:Identifiable {
        let root:Remark
        let page:VideoCommentPage
        var id:String { root.id }
    }
    let id = UUID()
    let key:String
    let aid:Int
    let page:VideoCommentPage
    private(set) var thread:Thread?
    private(set) var writing = false
    private(set) var uncertain = false
    init?(_ item:Media,scope:HistoryScope) {
        guard item.kind == .video,item.episode == 0,item.aid > 0,!item.bv.isEmpty,item.cid > 0 else { return nil }
        key = item.key
        aid = item.aid
        page = VideoCommentPage(aid:item.aid,session:scope,expectedCount:item.commentCount ?? 0)
    }
    func matches(_ engine:Transport,_ library:Library) -> Bool {
        library.ready && !library.privacy.locked && !library.showLogin &&
            page.session.accepts(library.historyScope,loggedIn:library.account?.id) &&
            library.activeVideo === engine && engine.portraitPager && engine.detailConfirmed &&
            engine.source?.key == key && engine.source?.aid == aid && !engine.offline &&
            !engine.controlsLocked && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.inFullScreen && !engine.storySwitching && engine.storyPrompt == nil
    }
    func show(_ item:Remark) {
        guard !writing,thread == nil,let current = page.selected.items.first(where:{ $0.id == item.id }) else { return }
        thread = Thread(root:current,page:VideoCommentPage(aid:aid,session:page.session,threadID:current.id,knownChildren:current.replies))
    }
    func back() { if !writing { thread = nil } }
    func beginWrite() -> Bool {
        guard !writing,UIApplication.shared.applicationState == .active else { return false }
        writing = true
        return true
    }
    func endWrite() { writing = false }
    func unconfirmed() { uncertain = true }
    // Keep the parent row in place when a child is posted or removed. A new
    // preview generation prevents an older background preview replacing it.
    func updateParent(added:CommentPreview? = nil,deleted:String? = nil) {
        guard let thread,let index = page.selected.items.firstIndex(where:{ $0.id == thread.id }) else { return }
        var item = page.selected.items[index]
        if let added { item.includeReply(added) }
        if let deleted {
            item.previews.removeAll { $0.id == deleted }
            item.replies = max(item.previews.count,max(0,item.replies) - 1)
        }
        page.selected.items[index] = item
        page.previewRevision += 1
    }
}

struct PortraitComments:ViewModifier {
    let engine:Transport
    @Binding var visit:PortraitCommentVisit?
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    @GestureState private var drag = 0.0
    private var motion:Animation? { reduce || steady ? nil : .easeOut(duration:0.22) }
    private var presented:PortraitCommentVisit? {
        guard let visit,visit.matches(engine,library) else { return nil }
        return visit
    }
    private func owns(_ item:PortraitCommentVisit) -> Bool {
        visit === item && item.matches(engine,library)
    }
    private func close(_ item:PortraitCommentVisit,oneLevel:Bool = false) {
        guard visit === item,!item.writing else { return }
        if oneLevel,item.thread != nil { item.back() }
        else { visit = nil }
    }
    private func pan(_ item:PortraitCommentVisit,height:Double) -> some Gesture {
        DragGesture(minimumDistance:8,coordinateSpace:.global)
            .updating($drag) { value,state,transaction in
                guard item.thread == nil,!item.writing else { return }
                transaction.animation = nil
                state = max(0,Double(value.translation.height))
            }
            .onEnded { value in
                guard item.thread == nil,PortraitCommentPolicy.dismiss(
                    offset:Double(value.translation.height),height:height) else { return }
                close(item)
            }
    }
    @AppStorage("showVideoDetailCommentCount") private var showCommentTotal = true
    private func header(_ item:PortraitCommentVisit,height:Double) -> some View {
        let count = showCommentTotal ? item.page.displayCount(aid:item.aid,scope:library.historyScope,
            detail:engine.source?.commentCount) : nil
        let title = count.map { "评论 " + Format.count($0) } ?? "视频评论"
        let heading:String
        if let thread = item.thread {
            let total = VideoCommentPolicy.ThreadPaging.total(
                declared:max(thread.root.replies,thread.root.previews.count),
                remote:thread.page.replyTotal,loaded:thread.page.selected.items.count)
            heading = showCommentTotal && total > 0 ? "回复 · " + Format.count(total) : "评论详情"
        } else { heading = title }
        return HStack(spacing:6) {
            if item.thread != nil {
                Button { close(item,oneLevel:true) } label: {
                    Image(systemName:"chevron.backward").frame(width:44,height:44)
                }.accessibilityLabel("返回评论列表")
            }
            VStack(spacing:6) {
                if item.thread == nil {
                    Capsule().fill(.secondary.opacity(0.5)).frame(width:36,height:4)
                        .accessibilityHidden(true)
                }
                Text(heading)
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.leading,item.thread == nil ? 44 : 0)
            .frame(maxWidth:.infinity,minHeight:48)
            .contentShape(.rect)
            .gesture(pan(item,height:height))
            .accessibilityAddTraits(.isHeader)
            if item.writing { ProgressView() }
            Button { close(item) } label: {
                Image(systemName:"xmark.circle.fill").font(.title3).frame(width:44,height:44)
            }
            .accessibilityLabel("关闭评论")
            .accessibilityIdentifier("portrait-comments-close")
        }
        .padding(.horizontal,6)
        .disabled(item.writing)
    }
    private func refresh(_ item:PortraitCommentVisit,thread:PortraitCommentVisit.Thread?) async {
        guard owns(item),item.thread?.id == thread?.id,!item.writing else { return }
        await (thread?.page ?? item.page).refreshPortrait()
    }
    private func list(_ item:PortraitCommentVisit,thread:PortraitCommentVisit.Thread?) -> some View {
        let page = thread?.page ?? item.page
        let duration = engine.duration.isFinite && engine.duration > 0 && engine.duration < Double(Int.max)
            ? Int(engine.duration) : 0
        let active = { owns(item) && item.thread?.id == thread?.id }
        return ScrollView {
            Discussion(subject:page.subject,root:thread?.root,seek:{ [session = engine.dlna.sessionID] seconds in
                guard active(),phase == .active,engine.ready,!engine.busy,seconds.isFinite,
                      seconds >= 0,seconds <= Double(duration) else { return }
                engine.surfaceSeek(seconds,session:session)
            },initial:page,duration:duration,panel:true,portrait:item,portraitCurrent:active,commentCreator:engine.source?.mid ?? 0,
               parentComments:thread == nil ? nil : item.page)
        }
        .scrollDismissesKeyboard(.interactively)
        .modifier(DiscussionPosition(memory:page,section:1,mediaKey:item.key))
        .modifier(ReplyPagingHost(enabled:thread != nil))
        .refreshable { await refresh(item,thread:thread) }
    }
    private func drawer(_ item:PortraitCommentVisit,layout:PortraitCommentPolicy) -> some View {
        VStack(spacing:0) {
            header(item,height:layout.height)
            if item.uncertain {
                Text("未确认发布结果。请下拉刷新，核对后再重新打开评论区。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            Divider()
            ZStack {
                // Keep the original scroll view, page, composer and sort alive.
                list(item,thread:nil)
                    .opacity(item.thread == nil ? 1 : 0)
                    .allowsHitTesting(item.thread == nil)
                    .accessibilityHidden(item.thread != nil)
                if let thread = item.thread {
                    list(item,thread:thread).id(thread.id)
                        .transition(reduce || steady ? .identity : .move(edge:.trailing))
                }
            }
            .animation(motion,value:item.thread?.id)
            .clipped()
        }
        .frame(maxWidth:.infinity)
        .frame(height:layout.height)
        .background(Color.paper)
        .clipShape(.rect(topLeadingRadius:18,topTrailingRadius:18))
        .contentShape(.rect)
        .offset(y:layout.offset)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close(item,oneLevel:true) }
        .accessibilityIdentifier("portrait-comments")
    }
    func body(content:Content) -> some View {
        let item = presented
        let invalid = item == nil ? visit?.id : nil
        GeometryReader { proxy in
            let size = proxy.size
            let layout = PortraitCommentPolicy(width:size.width,height:size.height,
                aspect:engine.videoPresentationAspect,drag:item == nil ? Double(size.height) : drag,
                zoom:engine.zoomScale,verticalOffset:engine.zoomScale > 1.01 ? engine.zoomPanY : 0)
            ZStack(alignment:.bottom) {
                Color.black
                content.frame(width:size.width,height:size.height)
                    .scaleEffect(layout.scale,anchor:.top)
                    .offset(y:layout.translation)
                    .allowsHitTesting(item == nil)
                    .accessibilityHidden(item != nil)
                if let item {
                    Color.clear.contentShape(.rect)
                        .onTapGesture { close(item,oneLevel:true) }
                        .accessibilityHidden(true)
                    drawer(item,layout:layout)
                        .id(item.id)
                        .opacity(library.privacy.enabled && phase != .active ? 0 : 1)
                        .transition(reduce || steady ? .identity : .move(edge:.bottom))
                }
            }
            .frame(width:size.width,height:size.height)
            .clipped()
            .animation(invalid == nil ? motion : nil,value:item?.id)
            .animation(invalid == nil ? motion : nil,value:drag == 0)
        }
        .onChange(of:invalid,initial:true) {
            if let invalid,visit?.id == invalid { visit = nil }
        }
    }
}
