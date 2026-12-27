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

struct PlayerDrawer:View {
    let engine:Transport
    @Binding var open:Bool
    var chaptersFirst = false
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
        RelatedVisibility.tabs(showRelated,available:engine.canShowDrawer,queue:!queue.isEmpty,
                               external:external,chapters:!engine.chapters.isEmpty)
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
                                Text(["相关推荐",queueTitle,"章节 \(engine.chapters.count)"][tab])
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
                    if current == 2 { chapterList }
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
            selected = chaptersFirst && tabs.contains(2) ? 2 : !related.isEmpty ? 0 : !queue.isEmpty ? 1 : (tabs.last ?? 0)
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
        let active = ChapterBar.current(at:engine.clock,chapters:engine.chapters)?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:6) {
                    ForEach(engine.chapters) { chapter in
                        let playing = chapter.id == active
                        Button {
                            engine.jumpChapter(chapter)
                            open = false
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
                                    Text(chapter.text).font(.subheadline.bold()).lineLimit(2)
                                    Text(Format.clock(Int(chapter.start)) + " – " + Format.clock(Int(chapter.end)))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if playing { Text("正在看").font(.caption.bold()).foregroundStyle(.tint) }
                            }
                            .padding(10).contentShape(Rectangle())
                            .background(playing ? Color.accentColor.opacity(0.17) : .clear,in:.rect(cornerRadius:12))
                        }.id(chapter.id).accessibilityIdentifier("drawer-chapter-\(Int(chapter.start))")
                    }
                }.padding(10)
            }.onAppear { if let active { proxy.scrollTo(active,anchor:.center) } }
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
