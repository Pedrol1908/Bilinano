// GPL-3.0 · BiliPai EpisodeSelectionSheet, CollectionRow and VideoInfoSection.
import SwiftUI

struct CollectionButton:View {
    let engine:Transport
    let compact:Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var feedback = false
    var body:some View {
        if phase == .active,!privateMode,let target = engine.collectionTarget {
            let state = library.subscriptions.value(target)
            let busy = library.subscriptions.pending[target.storageKey] != nil
            let hint = library.subscriptionHint(target)
            let label = state.map { $0 ? "取消订阅合集" : "订阅合集" } ?? "查询合集订阅状态"
            let icon = state.map { $0 ? "bell.fill" : "bell" } ?? "arrow.clockwise"
            Button {
                guard !busy else { return }
                Task { @MainActor in
                    guard phase == .active,!privateMode,engine.collectionTarget == target,
                          library.subscriptions.value(target) == state else { return }
                    if await library.updateSubscription(target,expected:state),
                       engine.collectionTarget == target,!privateMode { feedback.toggle() }
                }
            } label: {
                if busy { ProgressView().frame(minWidth:44,minHeight:44) }
                else if compact {
                    VStack(spacing:1) {
                        Image(systemName:icon)
                        Text(state.map { $0 ? "已订阅" : "订阅" } ?? "查询").font(.caption2)
                    }.fixedSize().frame(minWidth:44,minHeight:44)
                } else {
                    VStack(alignment:.leading,spacing:2) {
                        Label(label,systemImage:icon)
                        if state == nil,let hint {
                            Text(hint ? "上次查询已订阅" : "上次查询未订阅").font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(minHeight:44)
                }
            }
            .buttonStyle(.borderless).disabled(busy)
            .accessibilityLabel(Text(busy ? "正在更新合集状态" : label))
            .accessibilityHint(Text(state == nil ? "仅查询，不更改订阅" : "更新当前哔哩哔哩账号的合集订阅"))
            .accessibilityIdentifier(compact ? "collection-subscribe-row" : "collection-subscribe-panel")
            .sensoryFeedback(.selection,trigger:feedback)
        }
    }
}

struct EpisodePanel:View {
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var query = ""
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var temporaryRecent = false
    private var nested:Bool { collection && engine.regularEpisodes && !engine.episodeGuide.published.isEmpty }
    private var recent:Bool {
        nested && (engine.episodeGuide.collectionID > 0 ? engine.recentSeason : temporaryRecent)
    }
    private var order:EpisodeGuide.Order { recent ? .recent : reversed ? .descending : .ascending }
    private func selectOrder(_ value:EpisodeGuide.Order) {
        if nested,engine.episodeGuide.collectionID > 0 { engine.setSeasonOrder(value); return }
        if nested { temporaryRecent = value == .recent }
        guard value != .recent,reversed != (value == .descending) else { return }
        if rearrangesSeason { engine.reverseSeason() }
        else { reverseDisplay.toggle() }
    }
    @State private var reverseDisplay = false
    private var rearrangesSeason:Bool {
        collection && (engine.episodeGuide.published.count > 1 || (nested && engine.episodeGuide.collectionID > 0))
    }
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
        let filtered = guide.visible(collection:collection,query:query,reversed:reversed,recent:recent,current:active)
        let edges = EpisodeGuide.boundaries(filtered,nested:nested)
        let anchor = nested ? active?.anchor : active?.id
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    if guide.hasParts && guide.hasCollection {
                        Picker("目录",selection:$collection) {
                            Text("当前分 P").tag(false)
                            Text("合集").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    if collection,query.isEmpty {
                        CollectionButton(engine:engine,compact:false)
                    }
                    if collection && !guide.intro.isEmpty && query.isEmpty {
                        DisclosureGroup("合集简介") { Text(guide.intro).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    if filtered.isEmpty { Empty("找不到匹配的内容","magnifyingglass") }
                    ForEach(filtered) { group in
                        let cards = group.cards(nested:nested)
                        Section("\(group.name) · \(cards.count)") {
                            ForEach(cards) { card in
                                episodeCard(card,active:active).id(card.id)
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
                    ToolbarItem(placement:.topBarTrailing) {
                        if nested {
                            Menu {
                                Picker("合集顺序",selection:Binding(get:{ order },set:selectOrder)) {
                                    ForEach(EpisodeGuide.Order.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                                }
                            } label: { Text(order.rawValue) }
                            .disabled(library.privacy.locked)
                            .accessibilityIdentifier("episode-order")
                        } else {
                            Button { selectOrder(reversed ? .ascending : .descending) } label: {
                                Label(reversed ? "恢复正序" : "倒序显示",systemImage:reversed ? "arrow.up" : "arrow.down")
                            }
                        }
                    }
                    ToolbarItemGroup(placement:.bottomBar) {
                        if engine.regularEpisodes {
                            Button { jump(edges?.first,.top,scroll) } label: {
                                Label("跳到首集",systemImage:"arrow.up.to.line")
                            }.disabled(edges == nil).accessibilityIdentifier("episode-first")
                            Spacer()
                        }
                        Button {
                            query = ""
                            Task { @MainActor in
                                await Task.yield()
                                jump(anchor,.center,scroll)
                            }
                        } label: { Label("定位当前",systemImage:"scope") }.disabled(anchor == nil)
                        if engine.regularEpisodes {
                            Spacer()
                            Button { jump(edges?.last,.bottom,scroll) } label: {
                                Label("跳到末集",systemImage:"arrow.down.to.line")
                            }.disabled(edges == nil).accessibilityIdentifier("episode-last")
                        }
                    }
                }
                .task(id:"\(collection)-\(order.rawValue)-\(anchor ?? "")") {
                    guard query.isEmpty,let anchor else { return }
                    await Task.yield()
                    if !Task.isCancelled { scroll.scrollTo(anchor,anchor:.center) }
                }
            }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
    }
    private func jump(_ id:String?,_ anchor:UnitPoint,_ scroll:ScrollViewProxy) {
        guard let id else { return }
        withAnimation(reducedMotion ? nil : .easeInOut(duration:0.24)) { scroll.scrollTo(id,anchor:anchor) }
    }
    @ViewBuilder private func queueActions(_ row:EpisodeGuide.Row) -> some View {
        if engine.canShowDrawer,let source = engine.source,VideoUpNext.valid(row.item,current:source) {
            let revision = engine.upcoming.revision
            Button("下一条播放",systemImage:"text.line.first.and.arrowtriangle.forward") {
                enqueue(row,first:true,revision:revision)
            }
            Button("加入待播队列",systemImage:"text.append") {
                enqueue(row,first:false,revision:revision)
            }
        }
    }
    private func episodeCard(_ card:EpisodeGuide.Card,active:EpisodeGuide.Row?) -> some View {
        let first = card.first
        let multiple = card.rows.count > 1
        let selected = card.contains(active)
        return VStack(alignment:.leading,spacing:6) {
            Button {
                if !selected { play(first) }
                close()
            } label: {
                EpisodeLine(row:first,active:selected,progress:multiple ? nil : progress(first),grouped:multiple)
            }.buttonStyle(.plain)
                .accessibilityIdentifier("episode-\(multiple ? card.id : first.id)")
                .contextMenu { queueActions(first) }
            if multiple { partStrip(card,active:active) }
        }
    }
    private func partStrip(_ card:EpisodeGuide.Card,active:EpisodeGuide.Row?) -> some View {
        ScrollViewReader { horizontal in
            ScrollView(.horizontal) {
                LazyHStack(spacing:8) {
                    ForEach(card.rows) { row in
                        let selected = row.id == active?.id
                        Button {
                            if !selected { play(row) }
                            close()
                        } label: {
                            VStack(alignment:.leading,spacing:2) {
                                Text(row.partTitle).lineLimit(1)
                                if let value = progress(row) { ProgressView(value:value) }
                            }.frame(minHeight:45).frame(maxWidth:220)
                        }.buttonStyle(.bordered).tint(selected ? Color.accentColor : Color.secondary)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("episode-\(row.id)")
                            .contextMenu { queueActions(row) }.id(row.id)
                    }
                }
            }.scrollIndicators(.hidden)
            .task(id:active?.id) {
                guard card.contains(active),let active else { return }
                await Task.yield()
                if !Task.isCancelled { horizontal.scrollTo(active.id,anchor:.center) }
            }
        }
    }
    private func progress(_ row:EpisodeGuide.Row) -> Double? {
        guard !privateMode,!library.privacy.locked,
              let match = library.history.first(where:{ $0.key == row.item.key }),
              match.progress > 0, match.duration > 0 else { return nil }
        return min(1,Double(match.progress)/Double(match.duration))
    }
    private func enqueue(_ row:EpisodeGuide.Row,first:Bool,revision:UUID) {
        var item = row.item
        if row.part || row.parentID != nil { item.title = row.number + " · " + row.title }
        engine.putInDrawer(item,first:first,revision:revision)
    }
    private func play(_ row:EpisodeGuide.Row) {
        guard engine.source != nil,engine.ready,engine.storyPrompt == nil,!engine.storySwitching else { return }
        if engine.audioOnly {
            guard !library.temporaryListening else { return }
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
    let grouped:Bool
    var body:some View {
        let cover = grouped ? row.item.cover.or(row.cover) : row.cover
        let duration = grouped ? row.outerDuration : row.item.duration
        HStack(spacing:10) {
            if !cover.isEmpty {
                Cover(cover).frame(width:88,height:52).clipShape(.rect(cornerRadius:7))
            }
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:5) {
                    if active { Image(systemName:"waveform").accessibilityLabel("正在播放") }
                    Text(grouped ? String(row.episodeIndex+1) : row.number).monospacedDigit()
                    if !row.access.isEmpty { Text(row.access).foregroundStyle(.orange) }
                    Spacer(minLength:2)
                    if duration > 0 { Text(Format.clock(duration)).monospacedDigit() }
                }.font(.caption.weight(.medium)).foregroundStyle(active ? Color.accentColor : Color.secondary)
                Text(grouped ? row.item.title : row.title).lineLimit(2).font(.subheadline.weight(active ? .semibold : .regular))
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

// VideoInfoSection uses a wrapping stats row and separate chips. Measure
// each label at its preferred size, then cap a single long label to the pane.
private struct VideoMetaRows:Layout {
    var gap:CGFloat = 6
    private func arrange(_ views:Subviews,width:CGFloat?) -> (size:CGSize,frames:[CGRect]) {
        let limit = max(1,width ?? .infinity)
        var frames = [CGRect]()
        var x:CGFloat = 0,y:CGFloat = 0,high:CGFloat = 0,wide:CGFloat = 0
        for view in views {
            var size = view.sizeThatFits(.unspecified)
            if size.width > limit { size = view.sizeThatFits(ProposedViewSize(width:limit,height:nil)) }
            if x > 0,x + size.width > limit { x = 0; y += high + gap; high = 0 }
            frames.append(CGRect(origin:CGPoint(x:x,y:y),size:size))
            wide = max(wide,x + size.width)
            high = max(high,size.height)
            x += size.width + gap
        }
        return (CGSize(width:wide,height:y+high),frames)
    }
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
        arrange(subviews,width:proposal.width).size
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        for (view,frame) in zip(subviews,arrange(subviews,width:bounds.width).frames) {
            view.place(at:CGPoint(x:bounds.minX+frame.minX,y:bounds.minY+frame.minY),
                       anchor:.topLeading,proposal:ProposedViewSize(frame.size))
        }
    }
}

private struct VideoPublicationBadges:View {
    let info:VideoPublication
    let badges:[String]
    @AppStorage("video_argue_msg_shown") private var showDeclarations = true

    private func chip(_ text:String,symbol:String) -> some View {
        Label(text,systemImage:symbol)
            .padding(.horizontal,9).padding(.vertical,6)
            .background(Color.accentColor.opacity(0.11),in:.rect(cornerRadius:10))
            .frame(minHeight:38).contentShape(Rectangle())
    }
    @ViewBuilder private func honor(_ entry:VideoHonor) -> some View {
        switch entry.destination {
        case .web(let url):
            Link(destination:url) { chip(entry.text,symbol:"medal") }
        default:
            NavigationLink {
                switch entry.destination {
                case .precious: BrowsePage(source:.precious)
                case .weekly(let number):
                    if let number { BrowsePage(source:.weekly(number)) }
                    else { Weekly().toolbar(.visible,for:.navigationBar) }
                case .ranking: BrowsePage(source:.rank(0,"全站"))
                case .popular: BrowsePage(source:.popularVideos)
                case .web: EmptyView()
                }
            } label: { chip(entry.text,symbol:"medal") }
        }
    }
    var body:some View {
        if !info.partition.isEmpty || !info.honors.isEmpty || !badges.isEmpty {
            VideoMetaRows {
                if let id = info.area {
                    NavigationLink { BrowsePage(source:.area(id,info.partition)) } label: {
                        chip(info.partition,symbol:"square.grid.2x2")
                    }.accessibilityIdentifier("video-partition-\(id)")
                } else if !info.partition.isEmpty { Text(info.partition) }
                ForEach(info.honors,id:\.self) { entry in honor(entry) }
                ForEach(badges,id:\.self) { text in
                    Text(text).padding(.horizontal,9).padding(.vertical,6)
                        .background(.quaternary,in:.rect(cornerRadius:10)).frame(minHeight:38)
                }
            }.font(.caption.weight(.medium)).foregroundStyle(.tint)
        }
        if showDeclarations,!info.declarations.isEmpty {
            VStack(alignment:.leading,spacing:3) {
                ForEach(info.declarations,id:\.self) { line in
                    Label(line,systemImage:"info.circle").fixedSize(horizontal:false,vertical:true)
                }
            }.font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("video-declarations")
        }
    }
}

struct CreatorTeam:View {
    let guide:EpisodeGuide
    let publication:VideoPublication?
    var body:some View {
        if let publication {
            VideoPublicationBadges(info:publication,badges:guide.badges)
        } else if !guide.badges.isEmpty {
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
    let publication:VideoPublication?
    @Environment(\.scenePhase) private var phase
    @AppStorage("showOnlineCount") private var enabled = false
    @State private var visible = false
    @State private var observed:WatchingNow?
    @State private var text = ""
    private var request:WatchingNow? {
        WatchingNow(item,enabled:enabled,active:visible && phase == .active && !engine.inFullScreen,
                    ready:engine.ready,offline:engine.offline)
    }
    @ViewBuilder private var counters:some View {
        Label(Format.count(item.views),systemImage:"play.circle")
        Label(Format.count(item.danmaku),systemImage:"text.bubble")
        if let time = publication?.time {
            if time.highlighted {
                Text(time.label).fontWeight(.medium).padding(.horizontal,8).padding(.vertical,4)
                    .background(.quaternary,in:.rect(cornerRadius:7))
            } else { Text(time.label) }
        } else if publication == nil,item.date > 0 { Text(Format.age(item.date)) }
        if let request,observed == request,!text.isEmpty { Text(text).foregroundStyle(.tint) }
    }
    var body:some View {
        Group {
            if publication != nil { VideoMetaRows(gap:8) { counters } }
            else { HStack(spacing:12) { counters } }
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
