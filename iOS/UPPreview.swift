// GPL-3.0 · UpPreviewSheet.kt, PortraitVideoPager.kt, ApiClient.kt
// and UserActionRepository. No profile or video writes on presentation.
import SwiftUI

struct UPPreviewVisit:Identifiable {
    let id = UUID()
    let slot:String
    let source:Media
    let author:Media
    let seeds:[Media]
    let scope:HistoryScope
    let revision:UUID
    @MainActor init?(engine:Transport,slot:String,rows:[Media],scope:HistoryScope) {
        guard let item = engine.source,item.kind == .video,item.episode == 0,item.mid > 0,
              item.cid > 0,item.aid > 0,!item.bv.isEmpty,
              let owner = Media.author(item.mid,item.name.or("UP 主"),item.avatar) else { return nil }
        self.slot = slot
        self.scope = scope
        source = item
        author = owner
        seeds = UPPreviewPolicy.videos(rows,author:owner,excluding:item.bv)
        revision = engine.subtitles.identity
    }
    @MainActor func valid(_ engine:Transport,library:Library) -> Bool {
        engine.portraitPager && engine.ready && engine.detailConfirmed && !engine.offline && !engine.busy &&
            !engine.live && !engine.audioOnly && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.controlsLocked && !engine.inFullScreen && !engine.storySwitching && engine.storyPrompt == nil &&
            engine.error == nil && engine.source?.key == source.key && engine.source?.aid == source.aid &&
            engine.source?.mid == author.mid && revision == engine.subtitles.identity &&
            library.activeVideo === engine && library.ready && !library.privacy.locked && !library.showLogin &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
}

private struct UPPreviewPosts:Sendable {
    let rows:[Media]
    let total:Int?
    init?(_ data:Wire,author:Media) {
        guard data["list"]["vlist"].exists else { return nil }
        let raw = data["list"]["vlist"].list
        rows = UPPreviewPolicy.videos(raw.compactMap { Media($0) },author:author)
        guard raw.isEmpty || !rows.isEmpty else { return nil }
        total = UPPreviewPolicy.count(data["page"]["count"].text)
    }
}

private extension Service {
    func previewPosts(_ owner:Media,scope:HistoryScope) async -> UPPreviewPosts? {
        let fields = ["mid":String(owner.mid),"pn":"1","ps":"12","order":"pubdate"]
        guard !Task.isCancelled,let data = try? await scopedRequest(.getSpaceVideos,fields,scope:scope,signed:true),
              !Task.isCancelled else { return nil }
        return UPPreviewPosts(data,author:owner)
    }
    func previewStat(_ endpoint:Endpoint,mid:Int,field:String,scope:HistoryScope) async -> Int? {
        guard !Task.isCancelled,let data = try? await scopedRequest(endpoint,["mid":String(mid)],scope:scope),
              !Task.isCancelled else { return nil }
        return UPPreviewPolicy.count(data[field].text)
    }
    func previewFollow(_ target:ActionTarget,scope:HistoryScope) async -> Bool? {
        guard !Task.isCancelled,let data = try? await scopedRequest(.getVideoRelation,target.relationFields,scope:scope),
              !Task.isCancelled else { return nil }
        return VideoResponseState(target,data).follows
    }
}

private struct UPPreviewGrid:View {
    let visit:UPPreviewVisit
    let current:() -> Bool
    let dismiss:() -> Void
    let choose:(Media) -> Void
    @Binding var writing:Bool
    @Binding var atTop:Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("videoDetailShowOwnerFollow") private var offerFollow = true
    @State private var posts:UPPreviewPosts?
    @State private var followers:Int?
    @State private var likes:Int?
    @State private var fetching = true
    @State private var refresh = UUID()
    @State private var following:Bool?
    @State private var relationRequest = UUID()
    @State private var loading = false
    @State private var confirmation = false
    @State private var issue:String?
    @State private var update:Task<Void,Never>?
    private var active:Bool { current() && phase == .active }
    private var target:ActionTarget? {
        guard !privateMode,offerFollow,visit.author.mid != library.account?.id else { return nil }
        return ActionTarget(visit.source,owner:library.account?.id,session:visit.scope.session)
    }
    private var rows:[Media] {
        if let posts,!posts.rows.isEmpty { return posts.rows }
        return visit.seeds
    }
    private func fetch(_ id:UUID) async {
        guard current(),refresh == id else { return }
        fetching = true
        let service = Service.shared
        async let videos = service.previewPosts(visit.author,scope:visit.scope)
        async let fans = service.previewStat(.getRelationStat,mid:visit.author.mid,field:"follower",scope:visit.scope)
        async let count = service.previewStat(.getUpStat,mid:visit.author.mid,field:"likes",scope:visit.scope)
        let latest = await videos
        guard !Task.isCancelled,refresh == id,current() else { return }
        posts = latest
        fetching = false
        let stats = await (fans,count)
        guard !Task.isCancelled,refresh == id,current() else { return }
        followers = stats.0
        likes = stats.1
    }
    private func relation(_ id:UUID) async {
        guard current(),relationRequest == id,let target,!writing else { return }
        loading = true
        defer { if relationRequest == id { loading = false } }
        let status = await Service.shared.previewFollow(target,scope:visit.scope)
        guard current(),!Task.isCancelled,relationRequest == id,!writing,self.target?.id == target.id else { return }
        following = status
    }
    private func change(_ desired:Bool) {
        guard active,!loading,!writing,let target,following == !desired else { return }
        writing = true
        let request = relationRequest
        update = Task { @MainActor in
            defer { writing = false; update = nil }
            guard !Task.isCancelled,active,self.target?.id == target.id,request == relationRequest,
                  following == !desired else { return }
            do {
                try await Service.shared.followVideoOwner(target,scope:visit.scope,follow:desired)
                library.invalidateCreator(visit.author.mid,scope:visit.scope,following:desired)
                guard !Task.isCancelled,current(),self.target?.id == target.id else { return }
                following = desired
                refresh = UUID()
            } catch {
                guard !Task.isCancelled,current() else { return }
                following = nil
                issue = "关注结果未确认，请重新查询状态。"
            }
        }
    }
    private func stat(_ title:String,_ value:Int?) -> some View {
        VStack(spacing:3) {
            Text(value.map { Format.count($0) } ?? "—").font(.subheadline.bold())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth:.infinity).lineLimit(1).minimumScaleFactor(0.7)
        .accessibilityElement(children:.combine)
    }
    @ViewBuilder private var follow:some View {
        if !privateMode,offerFollow,visit.author.mid != library.account?.id {
            Button {
                guard active,!writing,!loading else { return }
                guard library.account != nil else { dismiss(); library.showLogin = true; return }
                guard let following else { relationRequest = UUID(); return }
                if following { confirmation = true } else { change(true) }
            } label: {
                Group {
                    if loading || writing { ProgressView() }
                    else if library.account == nil || following == false { Label("关注",systemImage:"plus") }
                    else if following == true { Text("已关注") }
                    else { Text("重新查询") }
                }.frame(maxWidth:.infinity,minHeight:48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(following == false || library.account == nil ? Color.white : Color.primary)
            .background(following == false || library.account == nil ? Color.accentColor : Color.secondary.opacity(0.15),in:.capsule)
            .disabled(loading || writing)
            .accessibilityIdentifier("portrait-author-follow")
        }
    }
    private var header:some View {
        VStack(spacing:12) {
            HStack(spacing:10) {
                Cover(visit.author.avatar,symbol:"person.fill").frame(width:48,height:48).clipShape(Circle())
                Text(verbatim:visit.author.name).font(.headline).lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                Button(action:dismiss) { Image(systemName:"xmark.circle.fill").font(.title2).frame(width:44,height:44) }
                    .accessibilityLabel("关闭 UP 主预览")
            }
            HStack { stat("粉丝",followers); stat("投稿",posts?.total); stat("获赞",likes) }
            HStack(spacing:10) {
                follow
                Button {
                    if active,!writing { choose(visit.author) }
                } label: {
                    Text("进入空间").frame(maxWidth:.infinity,minHeight:48)
                        .overlay { Capsule().stroke(Color.secondary.opacity(0.32)) }
                }.buttonStyle(.plain)
            }.font(.subheadline.weight(.semibold))
            Divider()
        }
    }
    private func card(_ item:Media) -> some View {
        Button {
            guard active,!writing,rows.contains(where:{ $0.key == item.key }) else { return }
            choose(item)
        } label: {
            VStack(alignment:.leading,spacing:5) {
                Rectangle().fill(.quaternary).aspectRatio(16.0/9,contentMode:.fit)
                    .overlay {
                        AsyncImage(url:item.cover.secureURL) { phase in
                            if let image = phase.image { image.resizable().scaledToFit() }
                            else { Image(systemName:"play.rectangle").foregroundStyle(.secondary) }
                        }
                    }
                    .overlay(alignment:.topTrailing) {
                        if item.bv == visit.source.bv {
                            Text("正在播放").font(.caption2.bold()).padding(4)
                                .foregroundStyle(.white).background(.black.opacity(0.65),in:.capsule).padding(5)
                        }
                    }
                    .overlay(alignment:.bottom) {
                        HStack {
                            Label(Format.count(max(0,item.views)),systemImage:"play")
                            Spacer(minLength:2)
                            if item.duration > 0 { Text(Format.clock(item.duration)) }
                        }
                        .font(.caption2.monospacedDigit()).lineLimit(1).foregroundStyle(.white)
                        .padding(6).background(LinearGradient(colors:[.clear,.black.opacity(0.65)],startPoint:.top,endPoint:.bottom))
                    }
                    .clipShape(.rect(cornerRadius:10))
                Text(verbatim:item.title.or(item.bv)).font(.subheadline.weight(.medium)).lineLimit(2,reservesSpace:true)
                if item.date > 0 {
                    Text(UPPreviewPolicy.relative(item.date,now:Int(Date.now.timeIntervalSince1970)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("portrait-author-video-" + item.bv)
    }
    var body:some View {
        let batch = refresh
        let read = relationRequest
        ScrollView {
            VStack(spacing:12) {
                header
                if !rows.isEmpty {
                    LazyVGrid(columns:[GridItem(.flexible(),spacing:10),GridItem(.flexible())],spacing:12) {
                        ForEach(rows,id:\.bv) { item in card(item) }
                    }
                }
                if fetching { ProgressView().padding() }
                else if posts == nil {
                    Button(rows.isEmpty ? "未能加载投稿，点此重试" : "已显示同作者视频，重新加载投稿") { refresh = UUID() }
                        .font(.footnote).padding()
                } else if rows.isEmpty { Text("暂无投稿").foregroundStyle(.secondary).padding() }
            }.padding(.horizontal,12).padding(.bottom,14)
        }
        .disabled(writing)
        .onScrollGeometryChange(for:Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 1 } action: { _,top in
            atTop = top
        }
        .task(id:batch) { await fetch(batch) }
        .task(id:read) { await relation(read) }
        .onChange(of:library.lastCreatorChange?.id) {
            if !writing,library.lastCreatorChange?.mid == visit.author.mid {
                confirmation = false
                following = nil
                relationRequest = UUID()
            }
        }
        .onChange(of:privateMode) {
            confirmation = false
            following = nil
            loading = false
            relationRequest = UUID()
        }
        .onDisappear { update?.cancel(); update = nil }
        .confirmationDialog("取消关注「\(visit.author.name)」？",isPresented:$confirmation,titleVisibility:.visible) {
            Button("取消关注",role:.destructive) { change(false) }
        }
        .problem($issue)
    }
}

struct UPPreviewHost:ViewModifier {
    let engine:Transport
    @Binding var visit:UPPreviewVisit?
    let choose:(UPPreviewVisit,Media) -> Void
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    @State private var writer:UUID?
    @State private var atTop = true
    private struct Drag {
        var tracking:Bool?
        var y = 0.0
    }
    @GestureState private var drag = Drag()
    private var motion:Animation? { reduce || steady ? nil : .easeOut(duration:0.22) }
    private func owns(_ item:UPPreviewVisit) -> Bool {
        visit?.id == item.id && item.valid(engine,library:library)
    }
    private func close(_ item:UPPreviewVisit) {
        guard visit?.id == item.id,writer != item.id else { return }
        visit = nil
    }
    private func gesture(_ item:UPPreviewVisit) -> some Gesture {
        DragGesture(minimumDistance:8,coordinateSpace:.global)
            .updating($drag) { value,state,transaction in
                guard writer != item.id else { return }
                if state.tracking == nil {
                    state.tracking = atTop && value.translation.height > abs(value.translation.width)
                }
                guard state.tracking == true else { return }
                transaction.animation = nil
                state.y = max(0,Double(value.translation.height))
            }
            .onEnded { value in
                guard drag.tracking == true,UPPreviewPolicy.dismiss(offset:Double(value.translation.height),
                    velocity:Double(value.velocity.height)) else { return }
                close(item)
            }
    }
    private func sheet(_ item:UPPreviewVisit,layout:PortraitCommentPolicy) -> some View {
        let writing = Binding<Bool>(get:{ writer == item.id },set:{ value in
            if value,owns(item) { writer = item.id }
            else if writer == item.id { writer = nil }
        })
        return VStack(spacing:0) {
            Capsule().fill(.secondary.opacity(0.35)).frame(width:36,height:4)
                .padding(.vertical,10).frame(maxWidth:.infinity).contentShape(.rect)
                .accessibilityHidden(true)
            UPPreviewGrid(visit:item,current:{ owns(item) },dismiss:{ close(item) },
                choose:{ destination in
                    guard owns(item),phase == .active,writer != item.id else { return }
                    choose(item,destination)
                },writing:writing,atTop:$atTop)
        }
        .frame(maxWidth:600)
        .frame(height:layout.height)
        .background(scheme == .dark ? Color(uiColor:.secondarySystemBackground) : Color.paper)
        .clipShape(.rect(topLeadingRadius:20,topTrailingRadius:20))
        .contentShape(.rect)
        .offset(y:layout.offset)
        .simultaneousGesture(gesture(item))
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close(item) }
        .accessibilityIdentifier("portrait-author-preview")
    }
    func body(content:Content) -> some View {
        let current = visit.flatMap { owns($0) ? $0 : nil }
        let invalid = current == nil ? visit?.id : nil
        GeometryReader { host in
            let size = host.size
            let layout = PortraitCommentPolicy(width:size.width,height:size.height,
                aspect:engine.videoPresentationAspect,drag:current == nil ? Double(size.height) : drag.y,
                zoom:engine.zoomScale,verticalOffset:engine.zoomScale > 1.01 ? engine.zoomPanY : 0,
                author:true)
            ZStack(alignment:.bottom) {
                Color.black
                content.frame(width:size.width,height:size.height)
                    .scaleEffect(layout.scale,anchor:.top)
                    .offset(y:layout.translation)
                    .allowsHitTesting(current == nil)
                    .accessibilityHidden(current != nil)
                if let current {
                    Color.black.opacity((scheme == .dark ? 0.55 : 0.4) * layout.progress)
                        .contentShape(.rect).onTapGesture { close(current) }.accessibilityHidden(true)
                    sheet(current,layout:layout)
                        .id(current.id)
                        .opacity(library.privacy.enabled && phase != .active ? 0 : 1)
                        .transition(reduce || steady ? .identity : .move(edge:.bottom))
                }
            }
            .frame(width:size.width,height:size.height).clipped()
            .animation(invalid == nil ? motion : nil,value:current?.id)
            .animation(invalid == nil ? motion : nil,value:drag.y == 0)
        }
        .onChange(of:visit?.id) { atTop = true }
        .onChange(of:invalid,initial:true) { if let invalid,visit?.id == invalid { visit = nil } }
    }
}
