// GPL-3.0 · BiliPai EpisodeSelectionSheet, CollectionRow and VideoInfoSection.
import SwiftUI

// PagesSelector.PlayingEqualizerIcon and CollectionRow. Only the active
// indicator redraws, and only while it is visible and playback is advancing.
private struct EpisodePlaybackBars:View {
    let engine:Transport
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("reduceMotion") private var steady = false
    @State private var visible = false
    var body:some View {
        let playing = engine.surfacePlaying && !engine.surfaceBuffering
        let running = playing && visible && phase == .active && !reduced && !steady
        TimelineView(.animation(minimumInterval:1.0/24.0,paused:!running)) { tick in
            let t = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:0.9)
            let wave = t / 0.9 * 2 * Double.pi
            let idle = [0.45,0.90,0.60]
            HStack(spacing:2) {
                ForEach(0..<3,id:\.self) { i in
                    let height = running ? 0.64 + 0.36 * sin(wave + Double(i) * 2.1) : idle[i]
                    Capsule().frame(width:2.6,height:CGFloat(12 * height))
                }
            }.frame(width:13,height:12)
        }
        .foregroundStyle(.tint)
        .onScrollVisibilityChange(threshold:0.1) { visible = $0 }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(engine.surfaceBuffering ? "缓冲中" : playing ? "正在播放" : "已暂停")
    }
}

// VideoContentSection and TabletVideoLayout use separate full-width rows.
// Keep the hit-test exclusion on the horizontal scroller alone so the
// surrounding vertical feed and the collection row stay draggable.
struct DetailEpisodeSelector:View {
    let engine:Transport
    let entry:Media
    let open:(Bool) -> Void
    @Binding var partBounds:CGRect
    private var enabled:Bool {
        engine.source?.key == entry.key && engine.ready && !engine.storySwitching && engine.storyPrompt == nil
    }
    var body:some View {
        let guide = engine.episodeGuide
        if guide.hasCollection {
            HStack(spacing:6) {
                Button { if enabled { open(true) } } label: {
                    HStack(spacing:6) {
                        Image(systemName:"rectangle.stack")
                        Text(guide.title).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength:0)
                        if let position = guide.collectionPosition(entry) {
                            EpisodePlaybackBars(engine:engine)
                            Text(position).font(.caption.monospacedDigit()).fixedSize()
                        }
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal,10).frame(minHeight:48)
                    .background(.quaternary,in:.rect(cornerRadius:8)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("查看合集")
                .accessibilityIdentifier("detail-open-collection")
                CollectionButton(engine:engine,compact:true)
            }.font(.subheadline).disabled(!enabled)
        }
        if guide.hasParts,let parts = guide.groups.first(where:{ $0.id == -1 })?.rows,parts.count > 1 {
            DetailPartPreview(engine:engine,entry:entry,parts:parts,open:{ if enabled { open(false) } },
                              bounds:$partBounds,enabled:enabled)
        }
    }
}

private struct LoadingPartActions:View {
    let engine:Transport
    let progress:VideoPartSwitchPolicy.Progress
    var body:some View {
        HStack(spacing:8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(progress.title).lineLimit(2).accessibilityIdentifier("pai-part-stage")
            Spacer(minLength:4)
            Button("取消") { engine.cancelPartRequest(progress.id) }
                .buttonStyle(.borderless).accessibilityIdentifier("pai-part-cancel")
                .accessibilityLabel("取消切换到 P\(progress.number)")
        }.font(.footnote).accessibilityElement(children:.contain)
    }
}

private struct FailedPartActions:View {
    let engine:Transport
    let ticket:VideoPartSwitchPolicy.Retry
    var body:some View {
        HStack(spacing:8) {
            Text(ticket.title + (ticket.afterOpening ? " 未能播放" : " 载入失败"))
                .lineLimit(2).layoutPriority(1)
            Spacer(minLength:0)
            Button("重试") { engine.retryPart(ticket) }
                .accessibilityLabel("重试 " + ticket.title)
                .accessibilityIdentifier("pai-part-retry")
            Button { engine.dismissPartRetry(ticket) } label: {
                Image(systemName:"xmark").frame(minWidth:40,minHeight:44)
            }.accessibilityLabel("关闭分 P 提示")
        }.font(.footnote).buttonStyle(.borderless).accessibilityElement(children:.contain)
    }
}

private struct PartStatusIcon:View {
    let mark:EpisodeGuide.PartStatus.Mark
    var body:some View {
        Image(systemName:mark == .loading ? "hourglass" : "exclamationmark.circle")
            .foregroundStyle(mark == .loading ? Color.accentColor : Color.orange)
            .accessibilityLabel(Text(mark.rawValue))
    }
}

private struct DetailPartPreview:View {
    typealias Preview = EpisodeSheetPolicy.Preview
    let engine:Transport
    let entry:Media
    let parts:[EpisodeGuide.Row]
    let open:() -> Void
    @Binding var bounds:CGRect
    let enabled:Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("reduceMotion") private var steady = false
    @AppStorage(OfficialVibration.master) private var haptics = true
    @State private var pulse = false
    @State private var previous:EpisodeSheetPolicy.PreviewPosition?
    private func label(_ row:EpisodeGuide.Row) -> String { row.number + " · " + row.title }

    private var heading:some View {
        let current = parts.first { $0.item.key == entry.key }
        return HStack(spacing:8) {
            Text("视频选集").font(.subheadline.weight(.semibold)).fixedSize()
            if let current {
                Text(label(current)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityLabel("当前 " + label(current))
            }
            Spacer(minLength:0)
            Button(action:open) {
                HStack(spacing:3) {
                    Text("共\(parts.count)P")
                    Image(systemName:"chevron.right")
                }.font(.caption.weight(.medium)).fixedSize().padding(.horizontal,9).padding(.vertical,5)
                    .background(Color.accentColor.opacity(0.1),in:.capsule)
                    .frame(minHeight:44).contentShape(Rectangle())
            }
            .disabled(!enabled).accessibilityLabel("展开选集，共 \(parts.count) P")
            .accessibilityIdentifier("detail-open-parts")
        }
    }
    @ViewBuilder private var pending:some View {
        if enabled,let progress = engine.pendingPartProgress {
            LoadingPartActions(engine:engine,progress:progress)
        } else if enabled,let ticket = engine.partRetry {
            FailedPartActions(engine:engine,ticket:ticket)
        }
    }
    private func card(_ row:EpisodeGuide.Row,status:EpisodeGuide.PartStatus?) -> some View {
        let selected = row.item.key == entry.key
        let mark = status?.marker(for:row.item)
        let loading = mark == .loading
        let request = engine.pendingPartToken
        return Button {
            guard enabled,engine.source?.key == entry.key,engine.ready,!engine.storySwitching,
                  engine.storyPrompt == nil,row.item.id == entry.id else { return }
            if selected { engine.cancelPartRequest(request) }
            else if !loading {
                if haptics { pulse.toggle() }
                engine.selectEpisode(row)
            }
        } label: {
            HStack(spacing:6) {
                if selected { EpisodePlaybackBars(engine:engine) }
                else if let mark { PartStatusIcon(mark:mark) }
                Text(label(row)).font(.footnote).lineLimit(1)
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal,8).frame(width:Preview.width,alignment:.leading).frame(minHeight:35)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.1),
                        in:.rect(cornerRadius:6))
            .frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled || (loading && !selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("detail-part-\(row.item.cid)")
    }
    var body:some View {
        let position = EpisodeSheetPolicy.PreviewPosition(source:entry.id,ids:parts.map(\.item.cid),
            current:entry.cid,viewport:bounds.width)
        let status = enabled ? EpisodeGuide.PartStatus(source:entry,pending:engine.pendingPartCID,
            failed:engine.partRetry?.target) : nil
        VStack(spacing:2) {
            heading
            pending
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing:Preview.spacing) {
                        ForEach(parts) { row in card(row,status:status).id(row.item.cid) }
                    }
                }
                .scrollIndicators(.hidden)
                .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { bounds = $0 }
                .task(id:position) {
                    guard let cid = position.target else { return }
                    await Task.yield()
                    guard !Task.isCancelled,engine.source?.key == entry.key else { return }
                    let move = position.animates(from:previous,reduced:reduced || steady)
                    previous = position
                    let anchor = UnitPoint(x:Preview.anchor(viewport:position.viewport),y:0.5)
                    withAnimation(move ? .easeInOut(duration:0.24) : nil) {
                        proxy.scrollTo(cid,anchor:anchor)
                    }
                }
                .onDisappear { bounds = .zero; previous = nil }
            }
        }
        .sensoryFeedback(.impact(weight:.light),trigger:pulse)
    }
}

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

// PlayerEpisodeSelectionHost. A full-screen side panel reserves space in
// the existing playback layout. Neither direction replaces the AVPlayer.
struct CachedEpisodePanel:View {
    let engine:Transport
    let active:()->Bool
    let close:()->Void
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var message:String?
    var body:some View {
        let visit = engine.cachedListVisit
        VStack(spacing:6) {
            HStack {
                Label("缓存播放列表",systemImage:"arrow.down.circle").font(.headline)
                Spacer()
                Button("关闭",systemImage:"xmark.circle.fill",action:close)
                    .labelStyle(.iconOnly).frame(minWidth:44,minHeight:44)
            }.padding(.horizontal)
            if let visit {
                OfflinePlaylistPanel(current:visit.copy,rows:library.stored,select:{ selection in
                    guard phase == .active,active() else { return }
                    if engine.selectCached(selection,visit:visit) { close() }
                    else { message = "缓存或播放状态已变化，请重新选择。" }
                },remove:{ selection in
                    guard phase == .active,active() else { return }
                    if !engine.removeCached(selection,visit:visit) {
                        message = "该缓存正在使用、已变更或暂时无法删除。"
                    }
                }).id(visit.id)
            }
        }
        .onChange(of:visit?.id) { _,_ in close() }
        .onChange(of:library.historyScope) { close() }
        .problem($message)
    }
}

struct EpisodePanelOverlay:View {
    let engine:Transport
    let collection:Bool
    let panel:EpisodeSheetPolicy.Frame
    let reduced:Bool
    let close:() -> Void
    @GestureState private var drag:CGFloat = 0
    var body:some View {
        ZStack(alignment:panel.side ? .trailing : .bottom) {
            Color.black.opacity(0.19).contentShape(Rectangle()).onTapGesture { close() }
                .accessibilityHidden(true)
            VStack(spacing:0) {
                if !panel.side {
                    Capsule().fill(.secondary.opacity(0.55)).frame(width:38,height:5)
                        .frame(maxWidth:.infinity,minHeight:22).contentShape(Rectangle())
                        .gesture(dismissGesture).accessibilityHidden(true)
                }
                if engine.offline {
                    CachedEpisodePanel(engine:engine,active:{ engine.cachedListVisit != nil },close:close)
                } else {
                    EpisodePanel(engine:engine,collection:collection,panelDismiss:close)
                }
            }
            .frame(width:panel.width,height:panel.height)
            .background(.regularMaterial)
            .clipShape(.rect(cornerRadius:panel.side ? 0 : 18))
            .overlay(alignment:.leading) {
                if panel.side {
                    Capsule().fill(.secondary.opacity(0.45)).frame(width:4,height:40)
                        .frame(width:18).frame(maxHeight:.infinity).contentShape(Rectangle())
                        .gesture(dismissGesture).accessibilityHidden(true)
                }
            }
            .offset(x:panel.side && !reduced ? drag : 0,y:!panel.side && !reduced ? drag : 0)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { close() }
            .transition(reduced ? .identity : .move(edge:panel.side ? .trailing : .bottom).combined(with:.opacity))
        }
        .onChange(of:engine.source?.key) { close() }
        .onChange(of:engine.inPictureInPicture) { if engine.inPictureInPicture { close() } }
        .onChange(of:engine.hasEpisodePanel) { if !engine.hasEpisodePanel { close() } }
    }
    private var dismissGesture:some Gesture {
        DragGesture(minimumDistance:8,coordinateSpace:.global)
            .updating($drag) { value,delta,_ in
                delta = max(0,panel.side ? value.translation.width : value.translation.height)
            }
            .onEnded { value in
                let amount = panel.side ? value.translation.width : value.translation.height
                let predicted = panel.side ? value.predictedEndTranslation.width : value.predictedEndTranslation.height
                let size = panel.side ? panel.width : panel.height
                if amount > 0 && (amount >= min(96,size * 0.3) || predicted >= size * 0.55) { close() }
            }
    }
}

struct EpisodePanel:View {
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    private let panelDismiss:(() -> Void)?
    private func close() {
        if let panelDismiss { panelDismiss() }
        else { dismiss() }
    }
    @State private var sectionID:Int?
    @State private var flippedSections:Set<Int> = []
    @State private var query = ""
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @AppStorage("reduceMotion") private var steady = false
    @AppStorage(OfficialVibration.master) private var haptics = true
    @State private var previousList:EpisodeSheetPolicy.ListPosition?
    @State private var locateRequest = UUID()
    @State private var sortShift:CGFloat = 0
    @State private var pulse = false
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
        else if !collection { partsDescending.toggle() }
        else { reverseDisplay.toggle() }
    }
    @State private var partsDescending = false
    @State private var reverseDisplay = false
    private var rearrangesSeason:Bool {
        collection && (engine.episodeGuide.published.count > 1 || (nested && engine.episodeGuide.collectionID > 0))
    }
    private var reversed:Bool {
        if !collection { return partsDescending }
        return rearrangesSeason ? engine.reversedSeason : reverseDisplay
    }
    @State private var collection:Bool
    @AppStorage("privateMode") private var privateMode = false
    init(engine:Transport,collection:Bool = false,panelDismiss:(() -> Void)? = nil) {
        self.engine = engine
        self.panelDismiss = panelDismiss
        _collection = State(initialValue:collection || !engine.episodeGuide.hasParts)
    }
    var body:some View {
        let guide = engine.audioOnly ? library.listenGuide(engine.episodeGuide,preserving:engine.source?.bv) : engine.episodeGuide
        let focus = engine.source.map { guide.focus($0,collection:collection) }
        let active = focus?.current
        let location = focus?.location
        let progress = engine.pendingPartProgress
        let retry = engine.partRetry
        let status = EpisodeGuide.PartStatus(source:engine.source,pending:engine.pendingPartCID,failed:retry?.target)
        let groups = guide.groups.filter { $0.id >= 0 }
        let section = EpisodeSheetPolicy.section(groups,chosen:sectionID,current:location)
        let browsing = nested && query.trimmed.isEmpty
        let matches = guide.visible(collection:collection,query:query,reversed:reversed,recent:recent,current:location)
        let filtered = browsing ? matches.filter { $0.id == section } : matches
        let flipped = browsing && section.map { flippedSections.contains($0) } == true
        let edges = EpisodeGuide.boundaries(filtered,nested:nested)
        let anchor = nested ? location?.anchor : location?.id
        let showingCurrent = filtered.contains { group in group.rows.contains { $0.id == location?.id } }
        let target = showingCurrent ? anchor : (flipped ? edges?.last : edges?.first)
        let position = EpisodeSheetPolicy.ListPosition(collection:collection,section:section,order:order,
            flipped:flipped,search:!query.trimmed.isEmpty,target:target)
        NavigationStack {
            ScrollViewReader { scroll in
                VStack(spacing:0) {
                if guide.hasParts && guide.hasCollection {
                    Picker("目录",selection:$collection) {
                        Text("当前分 P").tag(false)
                        Text("合集").tag(true)
                    }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical,4)
                }
                if browsing,groups.count > 1 {
                    sectionTabs(groups,selected:section)
                }
                // The initial scroll normally centers the current episode.
                // Keep the request controls reachable even when that puts
                // the first row far off screen or a search filters it out.
                if let progress {
                    LoadingPartActions(engine:engine,progress:progress)
                        .padding(.horizontal).frame(minHeight:44)
                    Divider()
                } else if let retry {
                    FailedPartActions(engine:engine,ticket:retry)
                        .padding(.horizontal).frame(minHeight:44)
                    Divider()
                }
                List {
                    if collection,query.isEmpty {
                        HStack {
                            CollectionButton(engine:engine,compact:false)
                            Spacer()
                            if let url = guide.collectionShare,!engine.offline {
                                ShareLink(item:url,subject:Text(guide.title),message:Text(guide.title)) {
                                    Label("分享合集",systemImage:"square.and.arrow.up")
                                }.buttonStyle(.borderless).accessibilityIdentifier("episode-share-season")
                            }
                        }
                    }
                    if collection && !guide.intro.isEmpty && query.isEmpty {
                        DisclosureGroup("合集简介") { Text(guide.intro).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    if filtered.isEmpty { Empty("找不到匹配的内容","magnifyingglass") }
                    ForEach(filtered) { group in
                        let original = group.cards(nested:nested)
                        let cards = flipped ? Array(original.reversed()) : original
                        Section("\(group.name) · \(cards.count)") {
                            ForEach(cards) { card in
                                episodeCard(card,active:active,status:status).id(card.id)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .offset(y:sortShift)
                .opacity(1 - Double(abs(sortShift)) / 12 * 0.14)
                }
                .searchable(text:$query,prompt:"搜索标题、集数或 BV 号")
                .navigationTitle(collection ? guide.title : "选集")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("关闭") { close() } }
                    ToolbarItem(placement:.topBarTrailing) {
                        if nested {
                            Menu {
                                Picker("合集顺序",selection:Binding(get:{ order },set:{ value in
                                    if let section { flippedSections.remove(section) }
                                    selectOrder(value)
                                })) {
                                    ForEach(EpisodeGuide.Order.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                                }
                                if browsing,let section {
                                    Button(flipped ? "恢复本分区显示顺序" : "仅反转本分区显示顺序",systemImage:"arrow.up.arrow.down") {
                                        if flipped { flippedSections.remove(section) }
                                        else { flippedSections.insert(section) }
                                    }
                                }
                            } label: { Text(order.rawValue + (flipped ? " ↕" : "")) }
                            .disabled(library.privacy.locked)
                            .accessibilityIdentifier("episode-order")
                        } else {
                            if !collection,engine.canReverseParts {
                                Button {
                                    let before = engine.reversedParts
                                    engine.flipParts()
                                    if haptics,before != engine.reversedParts { pulse.toggle() }
                                } label: {
                                    Label(engine.reversedParts ? "改为正序播放" : "改为倒序播放",
                                          systemImage:engine.reversedParts ? "arrow.up.circle.fill" : "arrow.down.circle")
                                }
                                .accessibilityValue(engine.reversedParts ? "当前倒序播放" : "当前正序播放")
                                .accessibilityIdentifier("episode-part-play-order")
                            }
                            Button { selectOrder(reversed ? .ascending : .descending) } label: {
                                Label(reversed ? "正序显示" : "倒序显示",
                                      systemImage:reversed ? "line.3.horizontal.decrease" : "arrow.up.arrow.down")
                            }
                            .accessibilityValue(reversed ? "当前倒序显示" : "当前正序显示")
                            .accessibilityIdentifier("episode-display-order")
                        }
                    }
                    ToolbarItemGroup(placement:.bottomBar) {
                        if engine.regularEpisodes {
                            Button { jump(flipped ? edges?.last : edges?.first,.top,scroll) } label: {
                                Label("跳到首集",systemImage:"arrow.up.to.line")
                            }.disabled(edges == nil).accessibilityIdentifier("episode-first")
                            Spacer()
                        }
                        Button {
                            // Changing section or clearing search already
                            // queues the cancellable list-position task.
                            let here = query.trimmed.isEmpty && showingCurrent
                            query = ""
                            sectionID = nil
                            locateRequest = UUID()
                            if here { jump(anchor,.center,scroll) }
                        } label: {
                            Label(active == nil && anchor != nil ? "定位同一视频" : "定位当前",systemImage:"scope")
                        }.disabled(anchor == nil)
                            .accessibilityIdentifier("episode-locate-current")
                        if engine.regularEpisodes {
                            Spacer()
                            Button { jump(flipped ? edges?.first : edges?.last,.bottom,scroll) } label: {
                                Label("跳到末集",systemImage:"arrow.down.to.line")
                            }.disabled(edges == nil).accessibilityIdentifier("episode-last")
                        }
                    }
                }
                .sensoryFeedback(.impact(weight:.light),trigger:pulse)
                .task(id:position) {
                    let shift = position.sortDirection(from:previousList,reduced:reducedMotion || steady)
                    previousList = position
                    sortShift = (shift ?? 0) * 12
                    guard !position.search,let target else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if shift != nil,haptics { pulse.toggle() }
                    withAnimation(shift == nil ? nil : .easeOut(duration:0.24)) {
                        sortShift = 0
                        scroll.scrollTo(target,anchor:showingCurrent ? .center : .top)
                    }
                }
            }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
    }
    private func sectionTabs(_ groups:[EpisodeGuide.Group],selected:Int?) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    ForEach(groups) { group in
                        let active = group.id == selected
                        Button {
                            if !active { sectionID = group.id }
                        } label: {
                            Text(group.name).lineLimit(1).font(.subheadline.weight(active ? .semibold : .regular))
                                .padding(.horizontal,12).frame(minHeight:34)
                                .background(active ? Color.accentColor.opacity(0.16) : Color.clear,in:.capsule)
                                .frame(minHeight:44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(active ? Color.accentColor : Color.secondary)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("episode-section-\(group.id)").id(group.id)
                    }
                }.padding(.horizontal,12)
            }.scrollIndicators(.hidden)
            .task(id:selected) {
                guard let selected else { return }
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(selected,anchor:.center) }
            }
        }
    }
    private func jump(_ id:String?,_ anchor:UnitPoint,_ scroll:ScrollViewProxy) {
        guard let id else { return }
        withAnimation(reducedMotion || steady ? nil : .easeInOut(duration:0.24)) { scroll.scrollTo(id,anchor:anchor) }
    }
    @ViewBuilder private func queueActions(_ row:EpisodeGuide.Row) -> some View {
        if engine.audioOnly { ListenBlacklistMenuAction(item:row.item) }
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
    private func episodeCard(_ card:EpisodeGuide.Card,active:EpisodeGuide.Row?,
                             status:EpisodeGuide.PartStatus?) -> some View {
        let first = card.first
        let multiple = card.rows.count > 1
        let selected = card.contains(active)
        let mark = status?.marker(for:first.item)
        let request = engine.pendingPartToken
        return VStack(alignment:.leading,spacing:6) {
            Button {
                guard !selected else { engine.cancelPartRequest(request); return }
                guard mark != .loading else { return }
                if haptics { pulse.toggle() }
                play(first)
                close()
            } label: {
                EpisodeLine(row:first,active:selected,progress:multiple ? nil : progress(first),grouped:multiple,
                            regular:engine.regularEpisodes,online:!engine.offline,
                            lookup:nested && !engine.offline && !privateMode,mark:multiple ? nil : mark)
            }.buttonStyle(.plain).disabled(!selected && mark == .loading)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("episode-\(multiple ? card.id : first.id)")
                .contextMenu { queueActions(first) }
            if multiple { partStrip(card,active:active,status:status) }
        }
    }
    private func partStrip(_ card:EpisodeGuide.Card,active:EpisodeGuide.Row?,
                           status:EpisodeGuide.PartStatus?) -> some View {
        ScrollViewReader { horizontal in
            ScrollView(.horizontal) {
                LazyHStack(spacing:8) {
                    ForEach(card.rows) { row in
                        let selected = row.id == active?.id
                        let mark = status?.marker(for:row.item)
                        let request = engine.pendingPartToken
                        Button {
                            guard !selected else { engine.cancelPartRequest(request); return }
                            guard mark != .loading else { return }
                            if haptics { pulse.toggle() }
                            play(row)
                            close()
                        } label: {
                            VStack(alignment:.leading,spacing:2) {
                                HStack(spacing:4) {
                                    if let mark { PartStatusIcon(mark:mark) }
                                    Text(row.partTitle).lineLimit(1)
                                }
                                if let value = progress(row) { ProgressView(value:value) }
                            }.frame(minHeight:45).frame(maxWidth:220)
                        }.buttonStyle(.bordered).tint(selected ? Color.accentColor : Color.secondary)
                            .disabled(!selected && mark == .loading)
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
            .onChange(of:locateRequest) {
                if card.contains(active) { jump(active?.id,.center,horizontal) }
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
            guard !library.temporaryListening,!library.listenBlocked(row.item) || row.item.bv == engine.source?.bv else { return }
            library.enqueue(row.item,play:true)
        } else {
            engine.selectEpisode(row)
        }
    }
}

// CollectionAccessBadge never infers permission from the season or
// changes playback authorization. Only visible, unlabeled rows query.
private struct EpisodeAccessBadge:View {
    let row:EpisodeGuide.Row
    let lookup:Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    @State private var exclusive:Key?
    private struct Key:Hashable {
        let bv:String
        let aid:Int
        let scope:HistoryScope
    }
    private var key:Key? {
        guard lookup,row.access.isEmpty,!row.part,row.item.episode == 0,!row.item.bv.isEmpty,
              phase == .active,!library.privacy.locked,!library.showLogin,
              library.historyScope.primary == (library.account?.id ?? 0) else { return nil }
        return Key(bv:row.item.bv,aid:row.item.aid,scope:library.historyScope)
    }
    var body:some View {
        let request = visible ? key : nil
        let label = key != nil && exclusive == key ? "充电专属" : row.access
        ZStack(alignment:.topLeading) {
            Color.clear.frame(width:2,height:2).accessibilityHidden(true)
            if !label.isEmpty {
                Text(label).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(.white).padding(.horizontal,5).padding(.vertical,2)
                    .background(.black.opacity(0.72),in:.rect(cornerRadius:4))
            }
        }
        .onScrollVisibilityChange(threshold:0.1) { visible = $0 }
        .task(id:request) {
            guard let request,exclusive != request else { return }
            do {
                try await Task.sleep(for:.milliseconds(120))
                guard visible,key == request else { return }
                let charged = try await Service.shared.collectionBadge(request.bv,aid:request.aid,scope:request.scope)
                guard !Task.isCancelled,visible,key == request else { return }
                exclusive = charged ? request : nil
            } catch { /* Preserve the row's own label on failure. */ }
        }
    }
}

private struct EpisodeLine:View {
    let row:EpisodeGuide.Row
    let active:Bool
    let progress:Double?
    let grouped:Bool
    let regular:Bool
    let online:Bool
    let lookup:Bool
    let mark:EpisodeGuide.PartStatus.Mark?
    var body:some View {
        let source = grouped ? row.item.cover.or(row.cover) : row.cover
        let cover = regular && online ? source.or(row.item.cover) : source
        let duration = grouped && row.outerDuration > 0 ? row.outerDuration : row.item.duration
        let date = regular ? EpisodeSheetPolicy.published(row.publishedAt) : nil
        HStack(spacing:10) {
            if !cover.isEmpty {
                Cover(cover).frame(width:regular ? 112 : 88,height:regular ? 70 : 52)
                    .overlay(alignment:.topTrailing) { EpisodeAccessBadge(row:row,lookup:lookup).padding(3) }
                    .overlay(alignment:.bottomTrailing) {
                        if regular,duration > 0 {
                            Text(Format.clock(duration)).font(.caption2.monospacedDigit())
                                .foregroundStyle(.white).padding(.horizontal,4).padding(.vertical,2)
                                .background(.black.opacity(0.65),in:.rect(cornerRadius:4)).padding(3)
                        }
                    }
                    .clipShape(.rect(cornerRadius:7))
            }
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:5) {
                    if active { Image(systemName:"waveform").accessibilityLabel("正在播放") }
                    else if let mark { PartStatusIcon(mark:mark) }
                    Text(grouped ? String(row.episodeIndex+1) : row.number).monospacedDigit()
                    if cover.isEmpty { EpisodeAccessBadge(row:row,lookup:lookup) }
                    Spacer(minLength:2)
                    if (!regular || cover.isEmpty),duration > 0 { Text(Format.clock(duration)).monospacedDigit() }
                }.font(.caption.weight(.medium)).foregroundStyle(active ? Color.accentColor : Color.secondary)
                Text(grouped ? row.item.title : row.title).lineLimit(2).font(.subheadline.weight(active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                if let date { Text(date).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                if row.views != nil || row.bullets != nil || !regular && row.item.date > 0 && !row.part {
                    HStack(spacing:9) {
                        if let views = row.views { Label(Format.count(views),systemImage:"play.circle") }
                        if let bullets = row.bullets { Label(Format.count(bullets),systemImage:"text.bubble") }
                        if !regular,row.item.date > 0 { Text("发布于 " + RelatedVideoCardPolicy.published(row.item.date)) }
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
    }
}

struct WatchingVisibility:ViewModifier {
    let engine:Transport
    let request:WatchingSession.Visit?
    @State private var owner = UUID()
    @State private var visible = false
    func body(content:Content) -> some View {
        content.onAppear {
            visible = true
            engine.setAudience(owner,visit:request)
        }.onChange(of:request) {
            if visible { engine.setAudience(owner,visit:request) }
        }.onDisappear {
            visible = false
            engine.setAudience(owner,visit:nil)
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
    private var request:WatchingSession.Visit? {
        engine.audienceVisit(item,active:visible && enabled && phase == .active && !engine.inFullScreen && !engine.portraitPager)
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
        if let text = engine.audienceText(request) {
            Label(text,systemImage:"person.2").foregroundStyle(.tint)
        }
    }
    var body:some View {
        Group {
            if publication != nil { VideoMetaRows(gap:8) { counters } }
            else { HStack(spacing:12) { counters } }
        }.font(.caption).foregroundStyle(.secondary)
            .onScrollVisibilityChange(threshold:0.1) { visible = $0 }
            .modifier(WatchingVisibility(engine:engine,request:request))
    }
}
