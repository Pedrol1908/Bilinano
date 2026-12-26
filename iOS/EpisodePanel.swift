// GPL-3.0 · BiliPai EpisodeSelectionSheet, CollectionRow and VideoInfoSection.
import SwiftUI

struct EpisodePanel:View {
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var query = ""
    @State private var reverseDisplay = false
    private var rearrangesSeason:Bool { collection && engine.episodeGuide.published.count > 1 }
    private var reversed:Bool { rearrangesSeason ? engine.reversedSeason : reverseDisplay }
    @State private var collection:Bool
    @AppStorage("privateMode") private var privateMode = false
    init(engine:Transport,collection:Bool = false) {
        self.engine = engine
        _collection = State(initialValue:collection || !engine.episodeGuide.hasParts)
    }
    var body:some View {
        let guide = engine.episodeGuide
        let active = engine.source.flatMap { guide.current($0,collection:collection) }
        let filtered = guide.visible(collection:collection,query:query,reversed:reversed)
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    if guide.hasParts && guide.hasCollection {
                        Picker("目录",selection:$collection) {
                            Text("当前分 P").tag(false)
                            Text("合集").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    if collection && !guide.intro.isEmpty && query.isEmpty {
                        DisclosureGroup("合集简介") { Text(guide.intro).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    if filtered.isEmpty { Empty("找不到匹配的内容","magnifyingglass") }
                    ForEach(filtered) { group in
                        Section("\(group.name) · \(group.rows.count)") {
                            ForEach(group.rows) { row in
                                Button {
                                    if active?.id != row.id { play(row) }
                                    close()
                                } label: {
                                    EpisodeLine(row:row,active:active?.id == row.id,progress:progress(row))
                                }.buttonStyle(.plain).id(row.id)
                                    .accessibilityIdentifier("episode-\(row.id)")
                                    .contextMenu {
                                        if engine.canShowDrawer,let source = engine.source,
                                           VideoUpNext.valid(row.item,current:source) {
                                            let revision = engine.upcoming.revision
                                            Button("下一条播放",systemImage:"text.line.first.and.arrowtriangle.forward") {
                                                enqueue(row,first:true,revision:revision)
                                            }
                                            Button("加入待播队列",systemImage:"text.append") {
                                                enqueue(row,first:false,revision:revision)
                                            }
                                        }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .searchable(text:$query,prompt:"搜索标题、集数或 BV 号")
                .navigationTitle(collection ? guide.title : "选集")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("关闭") { close() } }
                    ToolbarItemGroup(placement:.topBarTrailing) {
                        Button {
                            query = ""
                            if let active {
                                Task { @MainActor in
                                    await Task.yield()
                                    withAnimation { scroll.scrollTo(active.id,anchor:.center) }
                                }
                            }
                        } label: { Label("定位当前",systemImage:"scope") }.disabled(active == nil)
                        Button {
                            if rearrangesSeason { engine.reverseSeason() }
                            else { reverseDisplay.toggle() }
                        } label: {
                            Label(reversed ? "恢复正序" : "倒序显示",systemImage:reversed ? "arrow.up" : "arrow.down")
                        }
                    }
                }
                .task(id:"\(collection)-\(reversed)") {
                    guard query.isEmpty,let active else { return }
                    await Task.yield()
                    if !Task.isCancelled { scroll.scrollTo(active.id,anchor:.center) }
                }
            }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
    }
    private func progress(_ row:EpisodeGuide.Row) -> Double? {
        guard !privateMode,!library.privacy.locked,
              let match = library.history.first(where:{ $0.key == row.item.key }),
              match.progress > 0, match.duration > 0 else { return nil }
        return min(1,Double(match.progress)/Double(match.duration))
    }
    private func enqueue(_ row:EpisodeGuide.Row,first:Bool,revision:UUID) {
        var item = row.item
        if row.part { item.title = row.number + " · " + row.title }
        engine.putInDrawer(item,first:first,revision:revision)
    }
    private func play(_ row:EpisodeGuide.Row) {
        guard engine.source != nil,engine.ready,engine.storyPrompt == nil,!engine.storySwitching else { return }
        if engine.audioOnly {
            guard !library.listeningLater else { return }
            library.enqueue(row.item,play:true)
        } else {
            engine.selectEpisode(row)
        }
    }
}

private struct EpisodeLine:View {
    let row:EpisodeGuide.Row
    let active:Bool
    let progress:Double?
    var body:some View {
        HStack(spacing:10) {
            if !row.cover.isEmpty {
                Cover(row.cover).frame(width:88,height:52).clipShape(.rect(cornerRadius:7))
            }
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:5) {
                    if active { Image(systemName:"waveform").accessibilityLabel("正在播放") }
                    Text(row.number).monospacedDigit()
                    if !row.access.isEmpty { Text(row.access).foregroundStyle(.orange) }
                    Spacer(minLength:2)
                    if row.item.duration > 0 { Text(Format.clock(row.item.duration)).monospacedDigit() }
                }.font(.caption.weight(.medium)).foregroundStyle(active ? Color.accentColor : Color.secondary)
                Text(row.title).lineLimit(2).font(.subheadline.weight(active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                if row.views != nil || row.bullets != nil || row.item.date > 0 && !row.part {
                    HStack(spacing:9) {
                        if let views = row.views { Label(Format.count(views),systemImage:"play.circle") }
                        if let bullets = row.bullets { Label(Format.count(bullets),systemImage:"text.bubble") }
                        if row.item.date > 0 { Text(Format.age(row.item.date)) }
                    }.lineLimit(1).font(.caption2).foregroundStyle(.secondary)
                }
                if let progress { ProgressView(value:progress).accessibilityLabel("观看进度") }
            }
        }.padding(.vertical,3).contentShape(Rectangle())
    }
}

struct CreatorTeam:View {
    let guide:EpisodeGuide
    var body:some View {
        if !guide.badges.isEmpty {
            Text(guide.badges.joined(separator:" · ")).font(.caption.weight(.medium)).foregroundStyle(.tint)
        }
        if !guide.team.isEmpty {
            DisclosureGroup("创作团队 · \(guide.team.count) 人") {
                ForEach(guide.team) { member in
                    NavigationLink(value:member.author) {
                        HStack {
                            Cover(member.author.cover,symbol:"person.fill").frame(width:32,height:32).clipShape(Circle())
                            Text(member.author.name).lineLimit(1)
                            Spacer()
                            Text(member.role).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.font(.subheadline)
        }
    }
}

struct PlaybackCounts:View {
    let item:Media
    let engine:Transport
    @Environment(\.scenePhase) private var phase
    @AppStorage("showOnlineCount") private var enabled = false
    @State private var visible = false
    @State private var observed:WatchingNow?
    @State private var text = ""
    private var request:WatchingNow? {
        WatchingNow(item,enabled:enabled,active:visible && phase == .active && !engine.inFullScreen,
                    ready:engine.ready,offline:engine.offline)
    }
    var body:some View {
        HStack(spacing:12) {
            Label(Format.count(item.views),systemImage:"play.circle")
            Label(Format.count(item.danmaku),systemImage:"text.bubble")
            if item.date > 0 { Text(Format.age(item.date)) }
            if let request,observed == request,!text.isEmpty { Text(text).foregroundStyle(.tint) }
        }.font(.caption).foregroundStyle(.secondary)
            .onScrollVisibilityChange(threshold:0.1) { visible = $0 }
            .task(id:request) {
                guard let key = request else { return }
                if observed != key { observed = key; text = "" }
                while !Task.isCancelled {
                    do {
                        let data = try await Service.shared.request(.getOnlineCount,["bvid":key.bv,"cid":String(key.cid)])
                        guard !Task.isCancelled,observed == key,key == request else { return }
                        if let label = WatchingNow.label(data) { text = label }
                    } catch is CancellationError { return }
                    catch let issue as Failure where [401,412,429,451,-352,-412].contains(issue.code) { return }
                    catch { /* Keep the last known value for this part. */ }
                    do { try await Task.sleep(for:.seconds(30)) } catch { return }
                }
            }
    }
}
