// GPL-3.0 · PortraitVideoEngagementSession, PortraitVideoEngagementSeed,
// PortraitVideoPager, TopControlBar and VideoPlayerOverlay.
import SwiftUI

struct PortraitEngagement<Content:View>:View {
    let engine:Transport
    let item:Media
    let enabled:Bool
    @Binding var modal:Bool
    let comment:() -> Void
    let share:() -> Void
    let content:(AnyView,AnyView,AnyView) -> Content

    init(engine:Transport,item:Media,enabled:Bool,modal:Binding<Bool>,
         comment:@escaping () -> Void,share:@escaping () -> Void,
         @ViewBuilder content:@escaping (AnyView,AnyView,AnyView) -> Content) {
        self.engine = engine
        self.item = item
        self.enabled = enabled
        self._modal = modal
        self.comment = comment
        self.share = share
        self.content = content
    }

    // The upstream relation belongs to a BV+aid. A button activation and
    // a confirmation additionally belong to this exact continuous page visit.
    private struct Visit:Equatable {
        let key:String
        let slot:String
        let bv:String
        let aid:Int
        let cid:Int
        let mid:Int
        let revision:UUID
        let scope:HistoryScope
    }
    private struct Request:Equatable {
        let visit:Visit
        let reload:UInt
    }
    private enum PanelKind { case coin,folders,triple,unfollow,quick }
    private struct Panel:Identifiable {
        let id = UUID()
        let visit:Visit
        let target:ActionTarget
        let kind:PanelKind
    }
    private enum Choice { case like,dislike,follow,coin,triple,favorite,folders }
    private enum Change { case like(Bool),dislike(Bool),follow(Bool),favorite(Int) }
    private struct Feedback:Identifiable {
        let id = UUID()
        let text:String
        let folders:Bool
    }

    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("videoDetailShowOwnerFollow") private var showFollow = true
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("favorite_quick_save_default_folder") private var quick = false
    @State private var displayed:Visit?
    @State private var state:VideoResponseState?
    @State private var reload:UInt = 0
    @State private var loading:UUID?
    @State private var partial = false
    @State private var run:Task<Void,Never>?
    @State private var command:UUID?
    @State private var sheet:Panel?
    @State private var ownsModal = false
    @State private var feedback:Feedback?
    @State private var folder:VideoFolders.Entry?
    @State private var folderError:String?

    private var visit:Visit? {
        guard engine.portraitPager,engine.detailConfirmed,engine.ready,!engine.offline,!engine.live,
              !engine.audioOnly,!engine.inPictureInPicture,!engine.requestingPicture,engine.error == nil,
              library.activeVideo === engine,!library.privacy.locked,
              let video = engine.source,video.kind == .video,video.episode == 0,
              !video.bv.isEmpty,video.bv == item.bv,video.aid > 0,video.cid > 0,
              item.aid <= 0 || item.aid == video.aid,item.cid <= 0 || item.cid == video.cid,
              library.historyScope.accepts(library.historyScope,loggedIn:library.account?.id) else { return nil }
        return Visit(key:video.key,slot:item.key,bv:video.bv,aid:video.aid,cid:video.cid,mid:video.mid,
                     revision:engine.subtitles.identity,scope:library.historyScope)
    }
    private var target:ActionTarget? {
        guard let visit,let video = engine.source else { return nil }
        return ActionTarget(video,owner:library.account?.id,limit:engine.episodeGuide.coinLimit,session:visit.scope.session)
    }
    private var reactions:VideoResponseState? {
        guard let visit,displayed == visit,let state,state.target.id == target?.id else { return nil }
        return state
    }
    private var stats:VideoActionStats? {
        reactions?.stats ?? (visit == nil ? nil : engine.source?.actionStats) ?? item.actionStats
    }
    private var ready:Bool {
        enabled && !modal && !ownsModal && phase == .active && visit != nil &&
        !engine.busy && !engine.controlsLocked && !engine.storySwitching &&
        engine.storyPrompt == nil && !library.showLogin && command == nil
    }
    private var canFollow:Bool {
        guard let visit else { return false }
        return showFollow && !privateMode && visit.mid > 0 && visit.mid != library.account?.id
    }
    private var request:Request? {
        guard enabled || ownsModal,phase == .active,let visit,target != nil else { return nil }
        return Request(visit:visit,reload:reload)
    }
    private func say(_ text:String,folders:Bool = false) {
        feedback = Feedback(text:text,folders:folders)
    }
    private func refresh() {
        loading = nil
        displayed = nil
        state = nil
        partial = false
        reload &+= 1
    }
    private func readRelation(_ request:Request?) async {
        guard let request,request == self.request,let target,command == nil else { return }
        guard displayed != request.visit else { return }
        let ticket = UUID()
        loading = ticket
        let work = Task { try await Service.shared.playerRelation(target) }
        let timeout = Task {
            do { try await Task.sleep(for:.seconds(10)) } catch { return }
            work.cancel()
        }
        defer {
            timeout.cancel()
            if loading == ticket { loading = nil }
        }
        do {
            var response = try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{ work.cancel() })
            guard !Task.isCancelled,request == self.request,loading == ticket,command == nil,
                  response.target.id == self.target?.id else { return }
            if response.stats == nil { response.stats = item.actionStats }
            displayed = request.visit
            state = response
            partial = response.liked == nil || response.disliked == nil || response.coins == nil ||
                response.favorite == nil || (canFollow && response.follows == nil)
        } catch {
            guard !Task.isCancelled,request == self.request,loading == ticket else { return }
            partial = true
        }
    }
    private func stopPending() {
        loading = nil
        let uncertain = command != nil
        command = nil
        run?.cancel()
        run = nil
        if uncertain { refresh() }
    }
    private func clear() {
        stopPending()
        sheet = nil
        feedback = nil
        folder = nil
        folderError = nil
        if ownsModal { modal = false; ownsModal = false }
        refresh()
    }

    private func owns(_ panel:Panel) -> Bool {
        ownsModal && modal && sheet?.id == panel.id && visit == panel.visit &&
        target?.id == panel.target.id && phase == .active && !library.showLogin &&
        !engine.controlsLocked && !engine.storySwitching && engine.storyPrompt == nil
    }
    private func present(_ kind:PanelKind,_ visit:Visit,_ target:ActionTarget) {
        guard ready,self.visit == visit,self.target?.id == target.id else { return }
        feedback = nil
        folder = nil
        folderError = nil
        ownsModal = true
        modal = true
        sheet = Panel(visit:visit,target:target,kind:kind)
    }
    private func dismissed() {
        guard ownsModal else { return }
        ownsModal = false
        modal = false
        folder = nil
        folderError = nil
    }
    private func choose(_ action:Choice,for bound:Visit?) {
        guard let bound,bound == visit,ready else { return }
        guard library.account != nil else { library.showLogin = true; return }
        guard let target else { return }
        guard loading == nil else { say("正在加载互动状态"); return }
        func unknown() {
            // A retry only reads status. Never replay a tap after login,
            // a failed mutation or a late relation response.
            say("互动状态待确认，已重新请求。请稍后再操作。")
            refresh()
        }
        guard let current = reactions else { unknown(); return }
        switch action {
        case .like:
            guard let old = current.liked else { unknown(); return }
            change(.like(!old),for:target,visit:bound)
        case .dislike:
            guard let old = current.disliked,current.liked != nil else { unknown(); return }
            change(.dislike(!old),for:target,visit:bound)
        case .follow:
            guard canFollow else { return }
            guard let follows = current.follows else { unknown(); return }
            if follows { present(.unfollow,bound,target) }
            else { change(.follow(true),for:target,visit:bound) }
        case .coin:
            guard let coins = current.coins,(0...target.limit).contains(coins) else { unknown(); return }
            present(.coin,bound,target)
        case .triple:
            guard current.liked != nil,current.coins != nil,current.favorite != nil else { unknown(); return }
            present(.triple,bound,target)
        case .favorite,.folders:
            guard let favorite = current.favorite else { unknown(); return }
            if case .favorite = action,quick,!favorite { present(.quick,bound,target) }
            else { present(.folders,bound,target) }
        }
    }
    private func change(_ change:Change,for target:ActionTarget,visit bound:Visit,from panel:Panel? = nil) {
        guard command == nil,bound == visit,target.id == self.target?.id,
              panel.map({ owns($0) }) ?? ready else { return }
        let ticket = UUID()
        command = ticket
        run = Task { @MainActor in
            func valid() -> Bool {
                !Task.isCancelled && phase == .active && ticket == command && bound == visit &&
                self.target?.id == target.id && !library.privacy.locked && !engine.controlsLocked &&
                (panel.map({ owns($0) }) ?? enabled)
            }
            defer {
                if ticket == command {
                    command = nil
                    run = nil
                    if let panel,panel.id == sheet?.id { sheet = nil }
                }
            }
            guard valid() else { return }
            do {
                // Never invert a status that changed since the rail was drawn.
                let current = try await Service.shared.playerRelation(target)
                guard valid() else { return }
                switch change {
                case .like(let value):
                    guard current.liked == !value,reactions?.liked == !value else {
                        throw Failure("点赞状态已变化，请重新查看。")
                    }
                    try await Service.shared.perform(value ? .like : .unlike,for:target)
                    guard valid() else { return }
                    state?.applyLike(value)
                    say(value ? "已点赞" : "已取消点赞")
                case .dislike(let value):
                    guard current.disliked == !value,reactions?.disliked == !value,
                          current.liked == reactions?.liked,current.liked != nil else {
                        throw Failure("点赞或点踩状态已变化，请重新查看。")
                    }
                    try await Service.shared.perform(.dislike(value),for:target)
                    guard valid() else { return }
                    state?.applyDislike(value)
                    say(value ? "已点踩" : "已取消点踩")
                case .follow(let value):
                    guard canFollow,target.video.mid == bound.mid,target.video.mid != target.owner,
                          current.follows == !value,reactions?.follows == !value else {
                        throw Failure("关注状态已变化，请重新查看。")
                    }
                    try await Service.shared.followVideoOwner(target,scope:bound.scope,follow:value)
                    guard valid() else { return }
                    state?.follows = value
                    library.invalidateCreator(bound.mid,scope:bound.scope,following:value)
                    say(value ? "已关注" : "已取消关注")
                case .favorite(let id):
                    guard current.favorite == false,reactions?.favorite == false,quick else {
                        throw Failure("收藏状态已变化，请重新选择。")
                    }
                    let latest = try await Service.shared.videoFolders(target)
                    guard valid() else { return }
                    guard latest.original.isEmpty,latest.entries.first?.id == id,
                          latest.entries.first?.name == folder?.name else {
                        throw Failure("默认收藏夹已变化，请重新选择。")
                    }
                    try await Service.shared.perform(.favorite(id),for:target)
                    guard valid() else { return }
                    state?.applyFavorite(true)
                    say("已加入默认收藏夹",folders:true)
                }
            } catch {
                guard valid() else { return }
                say((error as? Failure)?.localizedDescription ?? "操作结果待确认，请查看实际状态。")
                refresh()
            }
        }
    }

    private func fetchDefault(_ panel:Panel) async {
        guard owns(panel) else { return }
        do {
            let result = try await Service.shared.videoFolders(panel.target)
            guard !Task.isCancelled,owns(panel) else { return }
            guard result.original.isEmpty,let first = result.entries.first else {
                folderError = "无法确定默认收藏夹，请长按收藏按钮选择收藏夹。"
                return
            }
            folder = first
        } catch {
            if !Task.isCancelled,owns(panel) { folderError = "未能获取默认收藏夹，请稍后重试。" }
        }
    }
    private func confirm(_ panel:Panel) -> some View {
        NavigationStack {
            Form {
                Text(verbatim:panel.target.video.title).lineLimit(3)
                switch panel.kind {
                case .unfollow:
                    Button("取消关注「\(panel.target.video.name.or("UP 主"))」",role:.destructive) {
                        change(.follow(false),for:panel.target,visit:panel.visit,from:panel)
                    }.disabled(!canFollow || reactions?.follows != true)
                case .quick:
                    if let folder {
                        Button("确认收藏到「\(folder.name)」") {
                            change(.favorite(folder.id),for:panel.target,visit:panel.visit,from:panel)
                        }
                    } else if let folderError { Text(verbatim:folderError) }
                    else { ProgressView("获取默认收藏夹") }
                default: EmptyView()
                }
                if command != nil { ProgressView("正在提交") }
            }
            .navigationTitle("确认操作").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { sheet = nil }.disabled(command != nil) }
            .disabled(command != nil || !owns(panel))
        }
        .interactiveDismissDisabled(command != nil)
        .presentationDetents([.medium])
        .task(id:panel.id) { if case .quick = panel.kind { await fetchDefault(panel) } }
    }
    @ViewBuilder private func presentSheet(_ panel:Panel) -> some View {
        PrivacyGate {
            let request = panel.target
            if visit == panel.visit {
                switch panel.kind {
                case .coin:
                    CoinSheet(request:request,engine:engine,likeStatusKnown:reactions?.liked != nil,
                              permitsAction:{ owns(panel) }) { total,added,liked in
                        guard owns(panel) else { return }
                        state?.applyCoin(added:added,personalTotal:total,alsoLike:liked)
                    }
                case .folders:
                    VideoFolderSheet(target:request,engine:engine,permitsAction:{ owns(panel) }) { saved in
                        guard owns(panel) else { return }
                        state?.applyFavorite(saved)
                        say(saved ? "已收藏" : "已取消收藏")
                    }
                case .triple:
                    VideoTripleSheet(target:request,engine:engine,totals:stats,
                                     permitsAction:{ owns(panel) }) { result,uncertain in
                        guard owns(panel),result.target.id == request.id else { return }
                        state = result
                        if uncertain { refresh() }
                    }
                case .unfollow,.quick: confirm(panel)
                }
            } else { Button("返回播放") { sheet = nil } }
        }
    }

    @ViewBuilder private var follow:some View {
        if canFollow {
            let bound = visit
            let following = reactions?.follows
            let known = following != nil || library.account == nil
            Button {
                choose(.follow,for:bound)
            } label: {
                if known {
                    Text(following == true ? "已关注" : "关注")
                        .font(.caption.weight(.semibold)).lineLimit(1)
                        .padding(.horizontal,9).frame(height:28)
                        .background(following == true ? Color.white.opacity(0.2) : Color.accentColor,in:.capsule)
                } else {
                    Image(systemName:loading == nil ? "arrow.clockwise" : "ellipsis")
                        .font(.caption.weight(.bold)).frame(width:36,height:32)
                }
            }
            .accessibilityLabel(known ? (following == true ? "取消关注" : "关注 UP 主") : "重新加载关注状态")
            .accessibilityIdentifier("portrait-follow").disabled(!ready || loading != nil)
        }
    }
    @ViewBuilder private var dislike:some View {
        if let bound = visit {
            let active = reactions?.disliked == true
            Button {
                choose(.dislike,for:bound)
            } label: {
                Label(active ? "取消点踩" : "点踩",systemImage:active ? "hand.thumbsdown.fill" : "hand.thumbsdown")
            }.disabled(!ready || loading != nil)
        }
    }
    @ViewBuilder private var engagementSettings:some View {
        if let bound = visit {
            Toggle("轻触收藏到默认收藏夹",isOn:$quick)
            if partial {
                Button("重新加载互动状态",systemImage:"arrow.clockwise") {
                    if ready,bound == visit { refresh() }
                }.disabled(!ready || loading != nil)
            }
        }
    }
    private func metric(_ count:VideoActionCount?) -> String {
        guard let value = count?.intValue,value >= 0 else { return "" }
        return Format.stat(value)
    }
    @State private var charging = false
    private func face(_ symbol:String,count:String,active:Bool = false) -> some View {
        VStack(spacing:3) {
            Image(systemName:symbol).font(.system(size:27,weight:.semibold))
                .frame(height:36).foregroundStyle(active ? Color.accentColor : Color.white)
                .overlay {
                    if ["hand.thumbsup.fill","bitcoinsign.circle.fill","star.fill"].contains(symbol) {
                        VideoChargeRing(active:charging).frame(width:40,height:40)
                    }
                }
            Text(verbatim:count).font(.system(size:11,weight:.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75).frame(width:60,height:16)
        }.frame(width:64,height:68).contentShape(Rectangle())
            .shadow(color:.black.opacity(0.55),radius:2,y:1)
    }
    private func button(_ title:String,_ symbol:String,_ count:String,active:Bool = false,
                        action:@escaping () -> Void) -> some View {
        Button(action:action) { face(symbol,count:count,active:active) }
            .accessibilityLabel(Text(title)).accessibilityValue(Text(verbatim:count))
            .accessibilityAddTraits(active ? .isSelected : [])
    }
    private func favorite(_ bound:Visit) -> some View {
        let count = metric(stats?.favorite)
        let selected = reactions?.favorite == true
        let gesture = LongPressGesture(minimumDuration:0.5,maximumDistance:16)
            .exclusively(before:TapGesture())
            .onEnded { action in
                switch action {
                case .first: choose(.folders,for:bound)
                case .second: choose(.favorite,for:bound)
                }
            }
        return face("star.fill",count:count,active:selected)
            .gesture(gesture)
            .accessibilityElement(children:.ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel("收藏").accessibilityValue(Text(verbatim:count))
            .accessibilityHint("长按选择收藏夹")
            .accessibilityAction { choose(.favorite,for:bound) }
            .accessibilityAction(named:Text("管理收藏夹")) { choose(.folders,for:bound) }
            .accessibilityIdentifier("portrait-favorite")
    }
    private func rail(_ bound:Visit) -> some View {
        let count = metric(stats?.like)
        let selected = reactions?.liked == true
        return ScrollView(.vertical) {
            VStack(spacing:8) {
                ZStack {
                    face("hand.thumbsup.fill",count:count,active:selected)
                        .accessibilityHidden(true).allowsHitTesting(false)
                    VideoLikeControl(enabled:ready && loading == nil,selected:selected,count:count,
                        tap:{ choose(.like,for:bound) },triple:{ choose(.triple,for:bound) },charging:$charging)
                        .id(bound.revision.uuidString + bound.scope.session.uuidString + bound.key)
                        .frame(width:64,height:68)
                }
                button("评论","bubble.left.fill",metric(stats?.reply)) {
                    if bound == visit,ready { comment() }
                }.accessibilityIdentifier("portrait-comment")
                button("投币","bitcoinsign.circle.fill",metric(stats?.coin),active:(reactions?.coins ?? 0) > 0) {
                    choose(.coin,for:bound)
                }.accessibilityIdentifier("portrait-coin")
                favorite(bound)
                button("分享","arrowshape.turn.up.right.fill",metric(stats?.share)) {
                    if bound == visit,ready { share() }
                }.accessibilityIdentifier("portrait-share")
            }.buttonStyle(.plain).disabled(!ready)
        }
        .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
        .frame(width:64).frame(maxHeight:372,alignment:.bottom)
        .padding(.trailing,8).padding(.top,8).padding(.bottom,128)
        .opacity(ready || (enabled && command != nil && !modal) ? 1 : 0)
        .accessibilityHidden(!ready).allowsHitTesting(ready)
    }
    @ViewBuilder private var notice:some View {
        if ready,let feedback {
            let bound = visit
            HStack(spacing:8) {
                Text(verbatim:feedback.text).font(.footnote).lineLimit(3)
                if feedback.folders {
                    Button("更改") { choose(.folders,for:bound) }.font(.footnote.bold())
                }
            }
            .foregroundStyle(.white).padding(.vertical,9).padding(.horizontal,14)
            .background(.black.opacity(0.8),in:.rect(cornerRadius:14))
            .padding(.horizontal,16).padding(.top,12)
            .task(id:feedback.id) {
                do { try await Task.sleep(for:.seconds(3)) } catch { return }
                if self.feedback?.id == feedback.id { self.feedback = nil }
            }
        }
    }
    var body:some View {
        ZStack(alignment:.bottomTrailing) {
            content(AnyView(follow),AnyView(dislike),AnyView(engagementSettings))
            if let visit { rail(visit).id(visit.revision) }
        }
        .overlay(alignment:.top) { notice }
        .sheet(item:$sheet,onDismiss:dismissed) { panel in presentSheet(panel) }
        .task(id:request) { await readRelation(request) }
        .onChange(of:visit) { clear() }
        .onChange(of:enabled) { if !enabled && !ownsModal { stopPending(); feedback = nil } }
        .onChange(of:phase) { if phase != .active { clear() } }
        .onChange(of:library.lastCreatorChange?.id) {
            if let visit,library.lastCreatorChange?.mid == visit.mid {
                if let sheet,case .unfollow = sheet.kind { self.sheet = nil }
                refresh()
            }
        }
        .onDisappear { clear() }
    }
}
