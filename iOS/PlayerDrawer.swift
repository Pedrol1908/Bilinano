// GPL-3.0 · PlayerUpNextAndDrawerOverlays and PlaylistManager
import SwiftUI

struct DrawerActions:View {
    let engine:Transport
    let item:Media
    var body:some View {
        let state = engine.upcoming
        let revision = state.revision
        let rows = state.items
        let index = rows.firstIndex { VideoUpNext.matches($0,item) }
        Menu {
            if state.designated != item.key {
                Button { engine.putInDrawer(item,first:true,revision:revision) } label: {
                    Label("下一条播放",systemImage:"text.line.first.and.arrowtriangle.forward")
                }
            }
            if let index {
                if index > 0 {
                    Button("上移") { engine.editDrawer(revision) { $0.move(index,to:index-1) } }
                }
                if index+1 < rows.count {
                    Button("下移") { engine.editDrawer(revision) { $0.move(index,to:index+1) } }
                }
                Button(role:.destructive) { engine.editDrawer(revision) { $0.remove(rows[index]) } } label: {
                    Label("移出待播队列",systemImage:"minus.circle")
                }
            } else {
                Button { engine.putInDrawer(item,first:false,revision:revision) } label: {
                    Label("加入待播队列",systemImage:"text.append")
                }
            }
        } label: {
            Image(systemName:index == nil ? "ellipsis" : "checkmark.circle.fill")
                .font(.body.weight(.semibold)).frame(width:34,height:42).contentShape(Rectangle())
        }
        .accessibilityLabel(index == nil ? "加入待播队列" : "编辑待播队列")
        .accessibilityIdentifier("drawer-edit-\(item.key)")
    }
}

struct LandscapeUploadVisit:Equatable {
    let source:Media
    let author:Media
    let scope:HistoryScope
    let revision:UUID
    let seat:UUID
    static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.scope == rhs.scope && lhs.seat == rhs.seat && lhs.revision == rhs.revision &&
            lhs.source.key == rhs.source.key && lhs.author.mid == rhs.author.mid
    }
    @MainActor init?(_ engine:Transport,library:Library,seat:UUID) {
        guard let item = engine.source,item.kind == .video,item.episode == 0,item.mid > 0,
              item.cid > 0,!item.name.trimmed.isEmpty,
              let owner = Media.author(item.mid,item.name,item.avatar) else { return nil }
        source = item
        author = owner
        self.seat = seat
        scope = library.historyScope
        revision = engine.subtitles.identity
        guard valid(engine,library:library) else { return nil }
    }
    @MainActor func valid(_ engine:Transport,library:Library) -> Bool {
        engine.inFullScreen && engine.ready && !engine.busy && engine.detailConfirmed &&
            !engine.live && !engine.audioOnly && !engine.offline && !engine.portraitPager &&
            !engine.inPictureInPicture && !engine.requestingPicture && !engine.controlsLocked &&
            !engine.storySwitching && engine.storyPrompt == nil && !engine.dlna.active && !engine.dlna.busy &&
            !engine.usingProjection && engine.error == nil && engine.seat.detail == seat &&
            engine.source?.key == source.key && engine.source?.mid == author.mid &&
            engine.subtitles.identity == revision && library.activeVideo === engine &&
            library.ready && !library.privacy.locked && !library.showLogin &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
}

private struct LandscapeUploadRows:View {
    let visit:LandscapeUploadVisit
    let engine:Transport
    @Binding var feed:UPPreviewPolicy.Uploads
    let choose:(LandscapeUploadVisit,Media) -> Void
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var request:UUID?
    @State private var failed = false
    @State private var nearEnd = false
    private var active:Bool { phase == .active && visit.valid(engine,library:library) }
    private func load(retry:Bool = false) {
        guard active,request == nil,feed.next != nil,retry || !failed else { return }
        failed = false
        request = UUID()
    }
    private func fetch(_ token:UUID) async {
        defer { if request == token { request = nil } }
        guard active,request == token,let page = feed.next,
              let fields = feed.fields(for:visit.author,page:page) else { return }
        do {
            let response = try await Service.shared.scopedRequest(.getSpaceVideos,fields,scope:visit.scope,signed:true)
            guard !Task.isCancelled,request == token,active,feed.next == page else { return }
            failed = !feed.receive(response,author:visit.author,page:page)
        } catch {
            guard !Task.isCancelled,request == token,active else { return }
            failed = true
        }
    }
    private func row(_ item:Media) -> some View {
        let current = item.bv == visit.source.bv
        return Button {
            guard active,feed.canSelect(item,source:visit.source,author:visit.author) else { return }
            choose(visit,item)
        } label: {
            HStack(spacing:10) {
                Cover(item.cover).frame(width:100,height:60).clipShape(.rect(cornerRadius:7))
                    .overlay(alignment:.bottomTrailing) {
                        if item.duration > 0 {
                            Text(Format.clock(item.duration)).font(.caption2.monospacedDigit())
                                .padding(3).background(.black.opacity(0.72),in:.rect(cornerRadius:4)).padding(3)
                        }
                    }
                VStack(alignment:.leading,spacing:6) {
                    Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    HStack(spacing:8) {
                        if current { Label("正在播放",systemImage:"waveform").foregroundStyle(.tint) }
                        else if item.views > 0 { Label(Format.count(item.views),systemImage:"play.rectangle") }
                        if item.date > 0 {
                            Text(UPPreviewPolicy.relative(item.date,now:Int(Date.now.timeIntervalSince1970)))
                        }
                    }.font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.padding(8).contentShape(Rectangle())
                .background(current ? Color.accentColor.opacity(0.17) : .clear,in:.rect(cornerRadius:10))
        }
        .disabled(current || !active || !PortraitDetailPolicy.playable(item))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("player-owner-video-" + item.bv)
    }
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(visit.author.name).font(.subheadline.bold()).lineLimit(1)
                    Spacer()
                    if let total = feed.total { Text("\(total) 个投稿").font(.caption).foregroundStyle(.secondary) }
                }.padding(.horizontal,8)
                ForEach(Array(feed.rows.enumerated()),id:\.element.bv) { index,video in
                    row(video).onAppear { if feed.prefetch(after:index) { load() } }
                }
                Group {
                    if failed {
                        Button(feed.rows.isEmpty ? "投稿加载失败，点击重试" : "更多投稿加载失败，点击重试") {
                            load(retry:true)
                        }.accessibilityIdentifier("player-owner-retry")
                    } else if request != nil { ProgressView("正在加载投稿") }
                    else if feed.next != nil { Button("加载更多投稿") { load() } }
                    else if feed.rows.isEmpty { Text("这位 UP 主还没有投稿") }
                }.font(.footnote).frame(maxWidth:.infinity,minHeight:44)
                    .onAppear { nearEnd = true }
                    .onDisappear { nearEnd = false }
            }.padding(10)
        }
        .onChange(of:active,initial:true) { _,value in
            if !value { request = nil }
            else if feed.rows.isEmpty || nearEnd { load() }
        }
        .task(id:request) { if let request { await fetch(request) } }
        .onDisappear { request = nil }
    }
}

struct PlayerDrawer:View {
    let engine:Transport
    @Binding var open:Bool
    var chaptersFirst = false
    var uploadsFirst = false
    var uploads:LandscapeUploadVisit? = nil
    var chooseUpload:((LandscapeUploadVisit,Media) -> Void)? = nil
    @State private var feed = UPPreviewPolicy.Uploads()
    @State private var selected = 0
    @AppStorage(RelatedVisibility.key) private var showRelated = true
    private var related:[Media] {
        guard showRelated,engine.canShowDrawer,let source = engine.source else { return [] }
        return engine.recommendations.filter { VideoUpNext.valid($0,current:source) }
    }
    @Environment(\.scenePhase) private var phase
    private var external:Bool { engine.externalDrawerSession != nil }
    private var queue:[Media] { external ? engine.playlist : engine.upcoming.items }
    private var queueTitle:String { (external ? engine.externalDrawerTitle : "待播") + " \(queue.count)" }
    private var tabs:[Int] {
        var tabs = RelatedVisibility.tabs(showRelated,available:engine.canShowDrawer,queue:!queue.isEmpty,
                               external:external,chapters:!engine.chapters.isEmpty)
        if uploads != nil,chooseUpload != nil { tabs.append(3) }
        return tabs
    }
    private var current:Int { tabs.contains(selected) ? selected : (tabs.first ?? 2) }
    var body:some View {
        GeometryReader { geo in
            ZStack(alignment:.trailing) {
                Color.black.opacity(0.32).ignoresSafeArea().onTapGesture { open = false }
                VStack(spacing:0) {
                    HStack(spacing:14) {
                        ForEach(tabs,id:\.self) { tab in
                            Button { selected = tab } label: {
                                Text(["相关推荐",queueTitle,"章节 \(engine.chapters.count)","UP 投稿"][tab])
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .font(.subheadline.weight(.semibold)).frame(height:44)
                                    .foregroundStyle(current == tab ? Color.white : .white.opacity(0.55))
                                    .overlay(alignment:.bottom) {
                                        if tab == current { Capsule().fill(.tint).frame(width:24,height:3) }
                                    }
                            }.accessibilityAddTraits(tab == current ? .isSelected : [])
                        }
                        if current == 2 { ChapterPlacementMenu() }
                        Spacer(minLength:0)
                        Button { open = false } label: {
                            Image(systemName:"xmark.circle.fill").font(.title3).frame(width:36,height:44)
                        }.accessibilityLabel("关闭播放面板")
                    }.padding(.horizontal,16)
                    Divider().overlay(.white.opacity(0.14))
                    if current == 3,let uploads,let chooseUpload {
                        LandscapeUploadRows(visit:uploads,engine:engine,feed:$feed,choose:chooseUpload)
                            .id(uploads.revision)
                    } else if current == 2 { chapterList }
                    else if current == 1,let session = engine.externalDrawerSession,let source = engine.source {
                        externalList(engine.playlist,source:source,session:session)
                    } else { videos(current == 1 ? queue : related) }
                }
                .foregroundStyle(.white).buttonStyle(.plain)
                .frame(width:min(392,geo.size.width),height:geo.size.height)
                .background(CaptionRegionProbe(.trailing))
                .background(.black.opacity(0.83))
                .background(.ultraThinMaterial)
                .colorScheme(.dark)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { open = false }
            }
        }.onAppear {
            if uploadsFirst,tabs.contains(3) { selected = 3 }
            else if chaptersFirst,tabs.contains(2) { selected = 2 }
            else { selected = !related.isEmpty ? 0 : !queue.isEmpty ? 1 : (tabs.first ?? 0) }
        }.onChange(of:uploads) { old,_ in
            feed = UPPreviewPolicy.Uploads()
            if old != nil,selected == 3 { open = false }
        }.onChange(of:tabs,initial:true) { _,available in
            if available.isEmpty { open = false }
            else if !available.contains(selected) { selected = available[0] }
        }
    }
    private func externalList(_ rows:[Media],source:Media,session:UUID) -> some View {
        let active = EpisodeGuide.playbackIndex(of:source,in:rows,external:true)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:6) {
                    ForEach(Array(rows.enumerated()),id:\.offset) { index,video in
                        let playing = active == index
                        let available = VideoUpNext.valid(video,current:source)
                        Button {
                            guard phase == .active,engine.source?.key == source.key else { return }
                            if engine.selectExternal(video,at:index,session:session) { open = false }
                        } label: {
                            HStack(spacing:10) {
                                Cover(video.cover).frame(width:92,height:54).clipShape(.rect(cornerRadius:7))
                                VStack(alignment:.leading,spacing:6) {
                                    Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                    if playing {
                                        Label("正在播放",systemImage:"waveform").font(.caption.bold()).foregroundStyle(.tint)
                                    } else if !available {
                                        Text(video.episodeRestriction ?? "无法切换到此项").font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text(video.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }.padding(10).contentShape(Rectangle())
                            .background(playing ? Color.accentColor.opacity(0.17) : .clear,in:.rect(cornerRadius:12))
                        }.id(index).disabled(!available || playing || engine.busy || !engine.ready)
                            .accessibilityAddTraits(playing ? .isSelected : [])
                            .accessibilityIdentifier("drawer-external-\(index)")
                    }
                }.padding(10)
            }.onAppear { if let active { proxy.scrollTo(active,anchor:.center) } }
        }.id(session)
    }
    private var chapterList:some View {
        let origin = engine.chapterListOrigin
        let list = NativeChapterList(engine.chapters,duration:engine.surfaceDuration)
        let active = list.current(engine.surfaceClock)?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:6) {
                    ForEach(list.rows) { row in
                        let chapter = row.chapter
                        let playing = row.id == active
                        Button {
                            guard phase == .active,open,current == 2 else { return }
                            if engine.selectChapter(row,list:list,from:origin) { open = false }
                        } label: {
                            HStack(spacing:12) {
                                if !engine.offline,!chapter.image.isEmpty {
                                    Cover(chapter.image).frame(width:84,height:48).clipShape(.rect(cornerRadius:7))
                                } else {
                                    Image(systemName:playing ? "waveform" : "play.fill")
                                        .foregroundStyle(playing ? Color.accentColor : .secondary)
                                        .frame(width:30,height:40)
                                }
                                VStack(alignment:.leading,spacing:6) {
                                    Text(chapter.text).font(.subheadline.bold()).fixedSize(horizontal:false,vertical:true)
                                    Text(row.range)
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if playing { Text("正在看").font(.caption.bold()).foregroundStyle(.tint) }
                            }
                            .padding(10).contentShape(Rectangle())
                            .background(playing ? Color.accentColor.opacity(0.17) : .clear,in:.rect(cornerRadius:12))
                        }.id(row.id).disabled(origin == nil)
                            .accessibilityLabel(chapter.text).accessibilityValue(row.range)
                            .accessibilityAddTraits(playing ? .isSelected : [])
                            .accessibilityIdentifier("drawer-chapter-\(row.from)")
                    }
                }.padding(10)
            }.onAppear {
                if let target = list.focus(engine.surfaceClock) { proxy.scrollTo(target,anchor:.center) }
            }
        }
    }
    private func queueControls(_ state:VideoUpNext) -> some View {
        let revision = state.revision
        return VStack(alignment:.leading,spacing:10) {
            if let item = state.current {
                let selected = item.key == engine.source?.key
                Button {
                    engine.playFromDrawer(item)
                    open = false
                } label: {
                    Label((selected ? "正在播放 · " : "继续队列 · ") + item.title,
                          systemImage:selected ? "waveform" : "play.fill")
                        .font(.caption.weight(.medium)).lineLimit(2)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }.disabled(selected).accessibilityIdentifier("queue-current-\(item.cid)")
            }
            HStack(spacing:12) {
                Button {
                    engine.editDrawer(revision) { $0.setShuffle(!state.shuffled) }
                } label: {
                    Label("随机",systemImage:"shuffle").foregroundStyle(state.shuffled ? Color.accentColor : Color.secondary)
                }.accessibilityIdentifier("queue-shuffle").accessibilityValue(state.shuffled ? "开" : "关")
                Button {
                    engine.editDrawer(revision) { $0.setLoop(!state.loop) }
                } label: {
                    Label("循环",systemImage:"repeat").foregroundStyle(state.loop ? Color.accentColor : Color.secondary)
                }.accessibilityIdentifier("queue-loop").accessibilityValue(state.loop ? "开" : "关")
                Spacer(minLength:0)
                if state.selected == engine.source?.key,let previous = state.previous {
                    Button {
                        engine.playFromDrawer(previous,previous:true)
                        open = false
                    } label: { Image(systemName:"backward.end.fill").frame(width:32,height:36) }
                        .accessibilityLabel("队列上一条")
                }
                if let item = engine.source,let next = state.queued(after:item,mode:.ordered) {
                    Button {
                        engine.playFromDrawer(next)
                        open = false
                    } label: { Image(systemName:"forward.end.fill").frame(width:32,height:36) }
                        .accessibilityLabel("队列下一条")
                }
            }.font(.subheadline.weight(.medium))
        }
        .padding(10).background(.white.opacity(0.08),in:.rect(cornerRadius:12))
    }
    private func videos(_ rows:[Media]) -> some View {
        let state = engine.upcoming
        return ScrollView {
            LazyVStack(spacing:12) {
                if current == 1 && !rows.isEmpty { queueControls(state) }
                if current == 0 && !rows.isEmpty {
                    Button {
                        engine.appendRecommendations(rows,revision:state.revision)
                        selected = 1
                    } label: {
                        Label("将本页推荐加入待播队列",systemImage:"text.append")
                            .font(.subheadline.weight(.medium)).padding(.vertical,6)
                    }
                }
                if rows.isEmpty {
                    Text(current == 1 ? "可从相关推荐或选集加入待播视频" : "暂无相关推荐")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.top,40)
                }
                ForEach(rows,id:\.key) { video in
                    HStack(spacing:4) {
                        Button {
                            open = false
                            engine.playFromDrawer(video)
                        } label: {
                            HStack(spacing:10) {
                                Cover(video.cover).frame(width:102,height:62).clipShape(.rect(cornerRadius:8))
                                    .overlay { SponsorFeedBadge(bvid:video.bv,offline:engine.offline) }
                                    .overlay(alignment:.bottomTrailing) {
                                        if video.duration > 0 {
                                            Text(Format.clock(video.duration)).font(.caption2.monospacedDigit())
                                                .padding(3).background(.black.opacity(0.68),in:.rect(cornerRadius:4)).padding(3)
                                        }
                                    }
                                VStack(alignment:.leading,spacing:6) {
                                    if current == 1,state.designated == video.key {
                                        Text("下一条播放").font(.caption2.bold()).foregroundStyle(.tint)
                                            .accessibilityIdentifier("queue-next-\(video.cid)")
                                    }
                                    Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                    Text(video.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }.contentShape(Rectangle())
                        }.accessibilityIdentifier("drawer-play-\(video.cid)")
                            .accessibilityValue(state.designated == video.key ? "下一条播放" : "播放")
                        DrawerActions(engine:engine,item:video)
                    }
                }
                if current == 1 && !rows.isEmpty {
                    Button("清空待播队列",role:.destructive) { engine.editDrawer(state.revision) { $0.clear() } }
                        .font(.footnote).padding(.vertical,10)
                }
            }.padding(14)
        }.id(current)
    }
}

#if DEBUG && targetEnvironment(simulator)
// A separate, guest-only file survives termination. The second launch has no
// seed path, so a missing, stale, or unreadable snapshot cannot fabricate a pass.
struct VideoQueuePreview:View {
    @Environment(Library.self) private var library
    @State private var engine = Transport()
    @State private var loaded = false
    @State private var failure = ""
    @State private var open = true
    var body:some View {
        Group {
            if !failure.isEmpty { Text(failure) }
            else if loaded {
                VStack(spacing:4) {
                    Text("进程 \(ProcessInfo.processInfo.processIdentifier)")
                        .font(.caption).accessibilityIdentifier("queue-process")
                    PlayerDrawer(engine:engine,open:$open)
                }
            }
            else { ProgressView() }
        }.task {
            guard !loaded else { return }
            library.select(nil)
            let scope = library.historyScope
            if ProcessInfo.processInfo.arguments.contains("--queue-seed") {
                guard let a1 = Media(Wire(["bvid":"BV0000000010","cid":101,"title":"A · 第一段"])),
                      let a2 = Media(Wire(["bvid":"BV0000000010","cid":102,"title":"A · 第二段"])),
                      let b = Media(Wire(["bvid":"BV0000000011","cid":201,"title":"视频 B"])),
                      let c = Media(Wire(["bvid":"BV0000000012","cid":301,"title":"视频 C"])) else {
                    failure = "队列样本错误"
                    return
                }
                let stale = library.videoQueue.revision
                library.editVideoQueue(scope:scope,revision:stale) { state in
                    state = VideoUpNext()
                    state.put(a2,first:false,current:a1)
                    state.put(b,first:false,current:a1)
                    state.put(c,first:false,current:a1)
                    state.confirm(a2)
                    state.put(a1,first:true,current:a2)
                    state.move(2,to:0)
                    state.remove(c)
                }
                // Both callbacks must be ignored, even if the account id is unchanged.
                library.editVideoQueue(scope:scope,revision:stale) { $0.clear() }
                library.editVideoQueue(scope:HistoryScope(),revision:library.videoQueue.revision) { $0.clear() }
            }
            let state = library.videoQueue
            guard state.current?.cid == 102,state.items.map(\.cid) == [101,201],
                  state.designated == state.items.first?.key else {
                failure = "待播队列顺序、分 P 或指定下一条未恢复"
                return
            }
            engine.inspectQueue(library)
            loaded = true
        }
    }
}
#endif
