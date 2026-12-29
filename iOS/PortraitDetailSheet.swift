// GPL-3.0 · PortraitDetailSheet, PortraitCollectionPolicy and VideoOwnerLiveBadge.
import SwiftUI

struct PortraitDetailVisit:Identifiable {
    let id = UUID()
    let slot:String
    let source:Media
    let scope:HistoryScope
    let revision:UUID
    let series:PortraitSeries?
    let published:VideoPublishTime?
    let description:String
    let feed:[Media]
    enum Route {
        case episode(Media),video(Media,fromLater:Bool),author([Media]),full
    }
    @MainActor init?(slot:String,engine:Transport,scope:HistoryScope,series:PortraitSeries?,feed:[Media]) {
        guard let item = engine.source,item.kind == .video,item.episode == 0,
              item.cid > 0,item.aid > 0,CacheJob.validBV(item.bv) else { return nil }
        self.slot = slot
        self.scope = scope
        self.source = item
        self.feed = feed
        self.series = series?.identity == item.key ? series : nil
        self.revision = engine.subtitles.identity
        let guide = engine.episodeGuide
        published = guide.publication(for:item,online:!engine.offline)?.time ??
            VideoPublishTime(stamp:item.date,partition:item.pluginFields?["tname"] ?? "",title:item.title)
        description = item.details.trimmed.or(String(guide.descriptionText.characters).trimmed).or("暂无简介")
    }
    @MainActor func matches(_ engine:Transport,library:Library) -> Bool {
        guard engine.portraitPager,engine.ready,engine.detailConfirmed,!engine.busy,engine.error == nil,
              !engine.offline,!engine.live,!engine.audioOnly,!engine.inFullScreen,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.controlsLocked,
              !engine.storySwitching,engine.storyPrompt == nil,engine.subtitles.identity == revision,
              let item = engine.source,item.key == source.key,item.aid == source.aid,item.mid == source.mid,
              library.ready,library.activeVideo === engine,!library.privacy.locked,!library.showLogin else { return false }
        return scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
}

struct PortraitDetailSheet:View {
    let visit:PortraitDetailVisit
    let engine:Transport
    let current:() -> Bool
    let choose:(PortraitDetailVisit.Route) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("danmaku") private var bullets = true
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("homeHiddenMids") private var hiddenAuthors = ""
    @AppStorage("homeHiddenBvids") private var hiddenVideos = ""
    @AppStorage("homeHiddenKeywords") private var keywords = ""
    @State private var confirmAuthor = false
    @State private var later:[Media]?
    @State private var loading = false
    @State private var laterFailed = false
    @State private var retry = 0
    @State private var tags:[String] = []
    @State private var tagFailure = false
    @State private var tagRetry = 0
    @State private var broadcast:CreatorBroadcast.Display?
    private var item:Media { visit.source }
    private var valid:Bool { current() && visit.matches(engine,library:library) }
    private var available:Bool { valid && phase == .active }
    private var personal:Bool { available && visit.scope.primary > 0 && !privateMode }
    private var blocked:Bool { item.mid > 0 && HomeNotInterested.mids(hiddenAuthors).contains(item.mid) }
    private var owner:String { RelatedVideoCardPolicy.owner(item) }
    private struct LaterKey:Equatable {
        let revision:UUID
        let retry:Int
    }
    private var laterKey:LaterKey? {
        personal ? .init(revision:library.laterRevision,retry:retry) : nil
    }
    private var broadcastKey:CreatorBroadcast.Visit? {
        CreatorBroadcast.Visit(item,scope:visit.scope,online:available,permitted:!privateMode)
    }
    private struct TagKey:Equatable {
        let request:DetailTagRequest
        let retry:Int
    }
    private var tagKey:TagKey? {
        guard let request = DetailTagRequest(item,scope:visit.scope,online:available) else { return nil }
        return TagKey(request:request,retry:tagRetry)
    }
    private var list:PortraitDetailPolicy.ListContent {
        PortraitDetailPolicy.list(current:item.bv,later:personal ? (later ?? library.later) : [],
            feed:visit.feed,hidden:hiddenVideos,authors:hiddenAuthors,keywords:keywords)
    }
    private func loadLater(_ key:LaterKey?) async {
        later = nil
        laterFailed = false
        loading = false
        guard let key,key == laterKey,!Task.isCancelled else { return }
        loading = true
        let data = try? await Service.shared.scopedRequest(.getWatchLaterList,[:],scope:visit.scope)
        guard !Task.isCancelled,key == laterKey else { return }
        later = data.flatMap { PortraitDetailPolicy.watchLater($0) }
        laterFailed = later == nil
        loading = false
    }
    private func loadTags(_ key:TagKey?) async {
        guard let key,tagKey == key,!Task.isCancelled else { return }
        let request = key.request
        tagFailure = false
        let data = try? await Service.shared.scopedRequest(.getVideoTags,request.fields,scope:request.session)
        guard key == tagKey,!Task.isCancelled else { return }
        guard let data,data.isList else { tagFailure = true; return }
        tags = PortraitDetailPolicy.tags(data.list)
    }
    private func loadBroadcast(_ key:CreatorBroadcast.Visit?) async {
        broadcast = nil
        guard let key,key == broadcastKey,!Task.isCancelled,
              let result = try? await Service.shared.creatorBroadcast(key.owner),
              !Task.isCancelled,key == broadcastKey else { return }
        broadcast = .init(visit:key,status:result)
    }
    private var authorLine:some View {
        HStack(spacing:10) {
            Button {
                if available,item.mid > 0 { choose(.author(list.items)) }
            } label: {
                Cover(item.avatar,symbol:"person.fill").frame(width:38,height:38).clipShape(Circle())
            }.disabled(item.mid <= 0).accessibilityLabel("预览 "+owner)
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Button { if available,item.mid > 0 { confirmAuthor = true } } label: {
                        Text(verbatim:owner).font(.subheadline.bold()).lineLimit(1)
                            .foregroundStyle(blocked ? Color.secondary : Color.accentColor)
                    }.disabled(item.mid <= 0)
                     .accessibilityHint(blocked ? "取消在本机屏蔽" : "在本机屏蔽")
                    if let room = broadcast?.room(for:broadcastKey,author:owner),let url = room.link {
                        Link(destination:url) { Label("直播中",systemImage:"waveform").font(.caption.bold()) }
                    }
                }
                Text("\(Format.count(max(0,item.views))) 播放 · \(Format.count(max(0,item.danmaku))) 弹幕")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(blocked ? "取消屏蔽「\(owner)」？" : "屏蔽「\(owner)」？",
                            isPresented:$confirmAuthor,titleVisibility:.visible) {
            Button(blocked ? "取消屏蔽" : "屏蔽该 UP 主",role:blocked ? nil : .destructive) {
                guard available,item.mid > 0 else { return }
                hiddenAuthors = PortraitDetailPolicy.authors(hiddenAuthors,mid:item.mid,blocked:!blocked)
            }
            Button("取消",role:.cancel) {}
        } message: {
            Text("仅影响本机首页和视频推荐，当前播放不会中断。")
        }
    }
    @ViewBuilder private var introduction:some View {
        Text(verbatim:item.title.trimmed.or(item.bv)).font(.title3.bold()).textSelection(.enabled)
        if let time = visit.published {
            Text(verbatim:time.label).font(.caption.weight(time.highlighted ? .semibold : .regular))
                .foregroundStyle(.secondary).padding(time.highlighted ? 7 : 0)
                .background(time.highlighted ? Color.secondary.opacity(0.1) : Color.clear,in:.rect(cornerRadius:8))
        }
        authorLine
        Text(verbatim:item.bv).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        Text(verbatim:visit.description).videoReadingText(.introduction).textSelection(.enabled)
        Button("打开详情和评论",systemImage:"arrow.up.forward.square") { if available { choose(.full) } }
            .font(.subheadline)
    }
    @ViewBuilder private func episodes(_ series:PortraitSeries,_ rows:[EpisodeGuide.Row],name:String) -> some View {
        if rows.count > 1 {
            Divider()
            Text(verbatim:"\(name)（\(rows.count)）").font(.headline)
            ForEach(rows) { row in
                let selected = PortraitDetailPolicy.selected(row.item,current:item)
                Button {
                    guard available,!selected,series.includes(row.item) else { return }
                    choose(.episode(series.video(row)))
                } label: {
                    HStack(spacing:10) {
                        Text(verbatim:row.number).font(.caption.monospacedDigit())
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:row.title).font(.subheadline.weight(selected ? .semibold : .regular)).lineLimit(2)
                            if !row.access.isEmpty {
                                Text(verbatim:row.access).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength:6)
                        if selected { Image(systemName:"speaker.wave.2.fill") }
                    }
                    .padding(.horizontal,12).frame(minHeight:48)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    .background((selected ? Color.accentColor : Color.secondary).opacity(selected ? 0.14 : 0.08),
                                in:.rect(cornerRadius:10))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(selected || !series.includes(row.item))
                .accessibilityValue(selected ? "正在播放" : "")
                .accessibilityIdentifier("portrait-intro-episode-"+row.id)
            }
        }
    }
    @ViewBuilder private func recommendations(_ rows:PortraitDetailPolicy.ListContent) -> some View {
        if personal && loading {
            ProgressView("正在读取稍后再看").font(.footnote)
        } else if personal && laterFailed {
            Button("稍后再看加载失败，重试",systemImage:"arrow.clockwise") { retry += 1 }.font(.footnote)
        }
        if !rows.items.isEmpty {
            Divider()
            Text(verbatim:rows.title).font(.headline)
            ForEach(rows.items,id:\.bv) { video in
                Button {
                    guard available,rows.fromLater == list.fromLater,list.items.contains(video) else { return }
                    choose(.video(video,fromLater:rows.fromLater))
                } label: {
                    HStack(spacing:10) {
                        Cover(video.cover).frame(width:96,height:54)
                            .overlay { SponsorFeedBadge(bvid:video.bv,alignment:.topTrailing) }
                            .clipShape(.rect(cornerRadius:8))
                        VStack(alignment:.leading,spacing:5) {
                            Text(verbatim:video.title.trimmed.or(video.bv)).font(.subheadline).lineLimit(2)
                            Text(verbatim:RelatedVideoCardPolicy.owner(video)+" · "+Format.count(max(0,video.views))+" 播放")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength:0)
                    }
                    .multilineTextAlignment(.leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("portrait-intro-video-"+video.bv)
            }
        }
    }
    @ViewBuilder private var tagSection:some View {
        if tagFailure {
            Button("标签加载失败，重试",systemImage:"arrow.clockwise") { tagRetry += 1 }.font(.footnote)
        } else if !tags.isEmpty {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:100),spacing:8)],alignment:.leading,spacing:8) {
                ForEach(tags,id:\.self) { tag in
                    Text(verbatim:"# "+tag).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal,10).padding(.vertical,6)
                        .background(.quaternary,in:Capsule())
                }
            }
        }
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                if valid {
                    LazyVStack(alignment:.leading,spacing:12) {
                        introduction
                        if let series = visit.series {
                            episodes(series,series.parts,name:"分 P")
                            let rows = library.descending(series.season.collectionID) ?
                                Array(series.episodes.reversed()) : series.episodes
                            episodes(series,rows,name:series.season.title.trimmed.or("合集"))
                        }
                        recommendations(list)
                        tagSection
                    }.padding(16)
                }
            }
            .navigationTitle("简介")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    if item.episodeHidesBullets != true {
                        Button(bullets ? "弹幕开" : "弹幕关") {
                            guard available else { return }
                            bullets.toggle()
                            if !bullets { engine.invalidateBulletTouch() }
                        }.accessibilityLabel(bullets ? "关闭弹幕" : "开启弹幕")
                    }
                }
                ToolbarItem(placement:.confirmationAction) { Button("关闭") { dismiss() } }
            }
        }
        .task(id:laterKey) { await loadLater(laterKey) }
        .task(id:tagKey) { await loadTags(tagKey) }
        .task(id:broadcastKey) { await loadBroadcast(broadcastKey) }
        .onChange(of:valid,initial:true) { if !valid { dismiss() } }
        .presentationDetents([.fraction(0.75)])
        .presentationDragIndicator(.visible)
    }
}
