// GPL-3.0 · StoryScreen.kt and PortraitVideoPager.kt.
import SwiftUI
import AVKit

private struct PortraitEpisodePicker:View {
    let series:PortraitSeries
    @Environment(Library.self) private var library
    private var reverse:Bool { library.descending(series.season.collectionID) }
    let choose:(Media) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        let groups = series.groups(query,reverse:reverse)
        NavigationStack {
            List {
                ForEach(groups) { group in
                    Section(group.name) {
                        ForEach(group.rows) { row in
                            let current = row.item.key == series.identity
                            Button {
                                choose(series.video(row))
                                dismiss()
                            } label: {
                                HStack(spacing:12) {
                                    Text(row.number).font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(row.title).lineLimit(2)
                                        if !row.access.isEmpty { Text(row.access).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    if current { Image(systemName:"speaker.wave.2.fill").foregroundStyle(.tint) }
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(current || !series.includes(row.item))
                            .accessibilityIdentifier("portrait-episode-" + row.id)
                        }
                    }
                }
            }
            .overlay { if groups.isEmpty { ContentUnavailableView.search(text:query) } }
            .navigationTitle(series.episodes.isEmpty ? "分 P" : series.season.title.or("选集"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text:$query,prompt:"搜索标题、分 P 或 BV 号")
            .toolbar {
                if series.episodes.count > 1,series.season.collectionID > 0 {
                    ToolbarItem(placement:.topBarLeading) {
                        Button(reverse ? "恢复正序" : "倒序显示") {
                            library.reverseCollection(series.season.collectionID)
                        }
                    }
                }
                ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium,.large])
    }
}

struct StoryFeed: View {
    var seed:Media?
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("storyOnlyVertical") private var onlyVertical = false
    @AppStorage("storyVerticalRatio") private var ratio = 1.0
    @AppStorage("completionChoice") private var completion = 0
    @State private var feed = StoryFeedSession()
    @State private var scope:HistoryScope?
    @State private var pager = PortraitSwitchPolicy()
    @State private var selected:String?
    @State private var scrolling = false
    @State private var player = Transport()
    @State private var visible = false
    @State private var request:UUID?
    @State private var settled:PagePosition?
    @State private var shownDetail:UUID?
    @State private var deck = PortraitDeck()
    @State private var focus:Focus?
    @State private var choosing = false
    @State private var choice:Choice?
    @State private var detailSeries:PortraitSeries?
    @State private var returnedKey:String?
    @AppStorage("collectionSwipeSwitchEnabled") private var expandCollections = true
    @AppStorage("continueParts") private var continueParts = false
    @AppStorage("continueList") private var continueList = false
    private struct Choice {
        let source:String
        let target:Media
    }
    private struct Focus {
        let id = UUID()
        let key:String
        var manual = false
    }
    private var currentSlot:Media? {
        guard let key = pager.committed else { return nil }
        return deck.rows.first { $0.key == key }
    }
    private func owns(_ key:String) -> Bool {
        if player.original?.key == key { return true }
        guard let row = deck.rows.first(where:{ $0.key == key }) else { return false }
        return deck.owns(player.original,slot:row)
    }
    private var series:PortraitSeries? {
        guard active,player.ready,!player.busy,player.error == nil,!player.offline,
              !library.privacy.locked,library.activeVideo === player,
              let slot = currentSlot,deck.owns(player.original,slot:slot),
              let source = player.source,source.bv == slot.bv,
              slot.cid == 0 || slot.cid == source.cid else { return nil }
        return PortraitSeries(source:source,guide:player.episodeGuide,inherited:deck.inherited)
    }
    private var seriesKey:String? {
        guard player.ready,!player.busy,!player.offline,player.error == nil else { return nil }
        return player.source?.key
    }

    private struct PagePosition:Equatable {
        let height:Double
        let offset:Double
        init(_ geometry:ScrollGeometry) {
            height = Double(geometry.contentSize.height)
            offset = Double(geometry.contentOffset.y + geometry.contentInsets.top)
        }
    }
    @State private var detail:Destination?
    @State private var pendingDetail:UUID?
    @State private var refreshID = UUID()
    #if DEBUG && targetEnvironment(simulator)
    @State private var loads = 0
    @State private var drags = 0
    @State private var sampleRevision = 0
    #endif

    private struct Destination:Hashable {
        let id = UUID()
        let item:Media
        let position:Int?
        let play:Bool
        let scope:HistoryScope
    }
    private var active:Bool {
        visible && library.ready && phase == .active && detail == nil && shownDetail == nil && scope == library.historyScope
    }
    private var keys:[String] { deck.rows.map(\.key) }
    private var fixture:[Media]? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--story-check") {
            return [2,3].map { id in
                var video = SampleTransfer.sample
                video.aid = id
                video.bv = "BV000000000\(id)"
                video.cid = id
                video.portrait = true
                video.duration = 30
                video.title = "竖屏播放测试 · 第 \(id - 1) 页"
                video.name = "BiliPai"
                return video
            }
        }
        #endif
        return nil
    }
    private var scrollingPages:some View {
        ScrollView(.vertical) {
            LazyVStack(spacing:0) {
                ForEach(deck.rows,id:\.key) { row in
                    page(row,current:row.key == pager.committed && scope == library.historyScope)
                        .containerRelativeFrame(.vertical)
                        .id(row.key)
                }
            }.scrollTargetLayout()
        }
        .scrollPosition(id:$selected,anchor:.center)
        .scrollTargetBehavior(.paging)
        .scrollDisabled(player.inPictureInPicture || player.requestingPicture)
        .onScrollGeometryChange(for:PagePosition.self) { PagePosition($0) } action: { _,position in
            // A programmatic page change may complete without a phase transition.
            guard !scrolling,position.height > 0,!deck.rows.isEmpty else { return }
            settled = position
            let page = position.height / Double(deck.rows.count)
            if abs(position.offset - (position.offset / page).rounded()*page) <= 1 { settle(position) }
        }
        .scrollIndicators(.hidden)
        .background(.black)
        .onScrollPhaseChange { old,now,context in
            #if DEBUG && targetEnvironment(simulator)
            if now == .interacting && old != .interacting { drags += 1 }
            #endif
            if now == .interacting { cancelFocus() }
            scrolling = now != .idle
            if !scrolling {
                let position = PagePosition(context.geometry)
                settled = position
                settle(position)
            }
        }
    }
    var body:some View {
        ScrollViewReader { reader in
            scrollingPages.task(id:focus?.id) { await align(reader) }
        }
        .onChange(of:seriesKey) { enrich() }
        .onChange(of:expandCollections) { if expandCollections { enrich() } }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked { choosing = false; choice = nil; cancelFocus() }
            else { enrich() }
        }
        .sheet(isPresented:$choosing,onDismiss:chooseEpisode) {
            if let current = series {
                PortraitEpisodePicker(series:current) { item in
                    choice = Choice(source:current.identity,target:item)
                }
            } else {
                Button("返回播放") { choosing = false }
            }
        }
        .navigationTitle("竖屏视频")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden,for:.tabBar)
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) { options }
        }
        .overlay {
            if deck.rows.isEmpty {
                if feed.busy || request != nil && feed.message == nil { ProgressView().tint(.white) }
                else {
                    Empty(feed.message ?? "暂无竖屏视频") { request = UUID() }.foregroundStyle(.white)
                }
            }
        }
        .navigationDestination(item:$detail) { route in
            destination(route)
        }
        .onAppear {
            visible = true
            if scope != library.historyScope { prepare() }
            else { refreshID = UUID() }
        }
        .onDisappear { leave() }
        .onChange(of:phase) {
            if phase == .active { refreshID = UUID() }
            else { suspend() }
        }
        .onChange(of:library.ready) { if library.ready { prepare() } }
        .onChange(of:library.historyScope) {
            shownDetail = nil
            detail = nil
            pendingDetail = nil
            prepare()
        }
        .onChange(of:onlyVertical) { prepare() }
        .onChange(of:ratio) { if onlyVertical { prepare() } }
        .onChange(of:player.portraitEnd) { if player.portraitEnd != nil { finish() } }
        .onChange(of:detail) { if detail == nil { refreshID = UUID() } }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            guard fixture != nil else { return }
            // Paused tracks do not advance the UI clock. Sample the AVPlayer
            // callbacks directly after asynchronous audio alignment as well.
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(180))
                if !Task.isCancelled { sampleRevision &+= 1 }
            }
        }
        #endif
        .task(id:refreshID) {
            // Navigation can reveal the parent before dismantling a child.
            // Never take playback from an explicit mini player or PiP session.
            await Task.yield()
            guard !Task.isCancelled,active else { return }
            pendingDetail = nil
            detailSeries = nil
            if let target = returnedKey {
                returnedKey = nil
                if target != pager.committed,keys.contains(target) {
                    focus = Focus(key:target)
                    return
                }
            }
            if let settled { settle(settled) }
            else { activate() }
        }
        .task(id:request) {
            guard let ticket = request,let scope,scope == library.historyScope else { return }
            await feed.next(scope:scope)
            guard !Task.isCancelled,ticket == request,scope == library.historyScope else { return }
            request = nil
            deck.append(feed.rows)
            if let first = pager.seed(keys:keys) {
                selected = first
                activate()
            }
        }
    }
    private var options:some View {
        Menu {
            Toggle("只看竖屏视频",isOn:$onlyVertical)
            if onlyVertical {
                Picker("最低高宽比",selection:$ratio) {
                    ForEach(8...15,id:\.self) { amount in
                        Text(String(format:"%.1f",Double(amount)/10)).tag(Double(amount)/10)
                    }
                }
            }
            Toggle("滑动浏览分 P 和合集",isOn:$expandCollections)
            if completion == CompletionChoice.automatic.rawValue {
                Toggle("自动播放下一 P",isOn:$continueParts)
                Toggle("自动播放合集下一集",isOn:$continueList)
            }
            Picker("播完后",selection:$completion) {
                ForEach(CompletionChoice.allCases,id:\.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
        } label: {
            Label("竖屏播放设置",systemImage:"slider.horizontal.3")
        }
    }
    private func page(_ row:Media,current:Bool) -> some View {
        ZStack(alignment:.bottomLeading) {
            Color.black
            if current {
                NativePlayer(engine:player,landscape:false)
            }
            if !current || !player.firstFrame || !deck.owns(player.original,slot:row) {
                Cover(row.cover).allowsHitTesting(false)
            }
            if current && (player.busy || player.buffering || player.waitingForFrame) {
                ProgressView().tint(.white).frame(maxWidth:.infinity,maxHeight:.infinity)
                    .allowsHitTesting(false)
            }
            if current,active,!scrolling,!choosing,focus == nil,deck.owns(player.original,slot:row) {
                WeakPlaybackBanner(engine:player)
            }
            VStack(alignment:.leading,spacing:9) {
                if current && !player.inFullScreen {
                    MissingSoundMenu(engine:player)
                    if let currentSeries = series,currentSeries.available {
                        Button {
                            choice = nil
                            choosing = true
                        } label: {
                            Label(currentSeries.episodes.isEmpty ? "选集 · \(currentSeries.parts.count) P" :
                                  "选集 · " + currentSeries.season.title.or("合集"),systemImage:"rectangle.stack")
                                .font(.subheadline.weight(.semibold)).lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .disabled(scrolling || focus != nil || player.inPictureInPicture || player.requestingPicture)
                        .accessibilityIdentifier("portrait-episodes")
                    }
                }
                if !row.name.isEmpty { Text(row.name).font(.headline).lineLimit(1) }
                Text(row.title).lineLimit(2)
                if current {
                    if let error = player.error {
                        Text(error).font(.caption)
                        HStack {
                            Button("重新播放") { player.retry() }
                            if player.canTryMP4 { Button("兼容播放") { player.switchToMP4() } }
                            if player.compatible { Button("恢复原线路") { player.returnFromMP4() } }
                        }.buttonStyle(.bordered)
                    }
                    if let message = feed.message {
                        Button { request = UUID() } label: {
                            Label(message + " · 重新加载",systemImage:"arrow.clockwise")
                                .font(.caption).lineLimit(2)
                        }.disabled(feed.busy)
                    }
                }
                HStack(spacing:16) {
                    if current {
                        playButton(row)
                        Button("详情和评论") { open(row) }.buttonStyle(.borderedProminent)
                            .disabled(scrolling)
                    }
                    Spacer()
                    if current && feed.busy { ProgressView().tint(.white) }
                    Menu {
                        if current {
                            if player.compatible { Button("恢复原线路") { player.returnFromMP4() } }
                            else {
                                TrackControls(engine:player)
                                if player.canTryMP4 { Button("兼容播放 · 公开 MP4") { player.switchToMP4() } }
                            }
                        }
                        VideoMenu(item:row)
                    } label: {
                        Image(systemName:"ellipsis.circle").font(.title2).frame(width:44,height:44)
                    }.accessibilityLabel("更多操作")
                }
            }
            .padding()
            .foregroundStyle(.white)
            .background(LinearGradient(colors:[.clear,.black.opacity(0.82)],startPoint:.top,endPoint:.bottom))
            .padding(.bottom,50)
        }
    }
    private func playButton(_ row:Media) -> some View {
        let moving = player.playing || player.buffering
        return Button {
            guard active,!scrolling,pager.committed == row.key else { return }
            if !deck.owns(player.original,slot:row) { activate(explicit:true) }
            else if moving { player.pause() }
            else { player.play() }
        } label: {
            Image(systemName:moving ? "pause.fill" : "play.fill")
                .font(.title3).frame(width:44,height:44).background(.ultraThinMaterial,in:Circle())
        }
        .accessibilityIdentifier("story-play")
        .accessibilityLabel(moving ? "暂停" : "播放")
        .accessibilityValue(playbackValue(row))
    }
    private func playbackValue(_ row:Media) -> String {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--story-check") {
            _ = sampleRevision
            let index = (deck.rows.firstIndex(where:{ $0.key == row.key }) ?? -1) + 1
            let seconds = player.player.currentTime().seconds
            let ms = seconds.isFinite ? Int(seconds * 1000) : -1
            let state = deck.owns(player.original,slot:row) ? player.portraitSampleState : "stale"
            return "row=\(index) load=\(loads) phase=\(scrolling || !active ? "busy" : "idle") state=\(state) pos=\(ms) drags=\(drags)"
        }
        #endif
        return "\(Int(player.clock)) 秒"
    }
    private func prepare() {
        player.stop()
        player.portraitPager = true
        request = nil
        pager = PortraitSwitchPolicy()
        settled = nil
        deck = PortraitDeck()
        focus = nil
        choosing = false
        choice = nil
        returnedKey = nil
        detailSeries = nil
        selected = nil
        scrolling = false
        guard library.ready,visible else {
            scope = nil
            feed.stop(scope:library.historyScope)
            return
        }
        scope = library.historyScope
        feed.start(scope:library.historyScope,seed:seed,onlyVertical:onlyVertical,minRatio:ratio,fixture:fixture)
        deck.append(feed.rows)
        if let first = pager.seed(keys:keys) {
            selected = first
            activate()
        } else { request = UUID() }
    }
    private func activate(explicit:Bool = false) {
        guard active,!scrolling,focus == nil,let key = pager.committed,
              let index = deck.rows.firstIndex(where:{ $0.key == key }) else { return }
        let row = deck.rows[index]
        if deck.owns(player.original,slot:row) {
            if pager.resume(key:key) == true && player.error == nil && library.activeVideo === player {
                player.play()
            }
        } else {
            guard explicit || (library.mini == nil && library.pictureOwner == nil) else { return }
            let saved = pager.restore(key:key)
            let part = deck.cid(row)
            player.start(row,library:library,jump:saved?.position,part:part,
                         forcedPlay:explicit ? true : saved?.play)
            #if DEBUG && targetEnvironment(simulator)
            loads += 1
            #endif
            feed.visit(row.id)
        }
        if deck.rows.count-index-1 <= (onlyVertical ? 4 : 1),!feed.exhausted,!feed.busy,
           feed.message == nil,request == nil { request = UUID() }
    }
    private func settle(_ geometry:PagePosition) {
        guard active,!scrolling,!deck.rows.isEmpty,!player.inPictureInPicture,!player.requestingPicture else { return }
        let height = geometry.height / Double(deck.rows.count)
        guard height.isFinite,height > 1 else { return }
        let old = pager.committed
        let target = focus
        if let target {
            guard let i = keys.firstIndex(of:target.key),abs(geometry.offset - Double(i)*height) <= 1 else { return }
            focus = nil
        }
        if let key = pager.settle(candidate:target?.key ?? selected,keys:keys,scrolling:scrolling,
                                  offset:geometry.offset,height:height) {
            if let old,owns(old),player.ready { remember(old) }
            if selected != key { selected = key }
        }
        activate(explicit:target?.manual == true)
        enrich()
    }
    private func remember(_ key:String) {
        guard player.ready,owns(key) else { return }
        if let current = player.source,let slot = deck.rows.first(where:{ $0.key == key }) {
            deck.confirm(current,slot:slot)
        }
        let play = pager.resume(key:key) ?? player.relatedPlaybackIntent
        pager.remember(key:key,position:player.clock,play:play)
    }
    private func suspend() {
        cancelFocus()
        guard visible,!player.inPictureInPicture,let key = pager.committed,owns(key) else { return }
        pager.suspend(key:key,play:player.relatedPlaybackIntent)
        player.pause()
    }
    private func leave() {
        guard !player.inFullScreen else { return }
        visible = false
        scrolling = false
        request = nil
        cancelFocus()
        if let key = pager.committed,owns(key),player.ready {
            remember(key)
        }
        player.stop()
        if pendingDetail == nil {
            feed.stop(scope:library.historyScope)
            scope = nil
        }
    }
    private func enrich() {
        guard !scrolling,focus == nil,!choosing,!player.inPictureInPicture,!player.requestingPicture,
              let slot = currentSlot,let current = series else { return }
        let before = deck.expand(current,at:slot,enabled:expandCollections,reverse:library.descending(current.season.collectionID))
        if before > 0 {
            // Inserting previous episodes shifts the page index, not its owner.
            // Reject old geometry until the same BV/CID is centered again.
            settled = nil
            focus = Focus(key:slot.key)
        }
    }
    private func chooseEpisode() {
        defer { choice = nil }
        guard let choice,let current = series,current.identity == choice.source,
              !scrolling,focus == nil,!player.inFullScreen,!player.inPictureInPicture,!player.requestingPicture else { return }
        navigate(choice.target,series:current,completed:false)
    }
    private func navigate(_ target:Media,series current:PortraitSeries,completed:Bool) {
        guard active,!scrolling,focus == nil,let slot = currentSlot,owns(slot.key),
              player.source?.key == current.identity else { return }
        deck.confirm(current.source,slot:slot)
        guard let key = deck.select(target,from:slot.key,series:current),
              pager.handoff(from:slot.key,to:key,keys:keys,completed:completed) else { return }
        focus = Focus(key:key,manual:!completed)
    }
    private func cancelFocus() {
        focus = nil
        pager.cancelHandoff()
    }
    private func align(_ proxy:ScrollViewProxy) async {
        guard let ticket = focus else { return }
        for _ in 0..<3 {
            await Task.yield()
            guard !Task.isCancelled,active,!scrolling,focus?.id == ticket.id else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selected = ticket.key
                proxy.scrollTo(ticket.key,anchor:.center)
            }
            do { try await Task.sleep(for:.milliseconds(140)) } catch { return }
            guard focus?.id == ticket.id else { return }
            if let settled { settle(settled) }
        }
        // A cancelled programmatic scroll cannot hold the next swipe hostage.
        guard !Task.isCancelled,focus?.id == ticket.id else { return }
        cancelFocus()
        if let settled { settle(settled) }
    }
    private func finish() {
        guard let key = pager.committed,owns(key),!player.inFullScreen,!player.inPictureInPicture,
              !player.requestingPicture,!scrolling,!choosing,focus == nil,active,library.activeVideo === player else { return }
        let mode = CompletionChoice(rawValue:completion) ?? .automatic
        if let current = series,current.available {
            switch current.end(mode:mode,autoParts:continueParts,autoList:continueList) {
            case .target(let target):navigate(target,series:current,completed:true);return
            case .stop:return
            case .replay:player.replayPortrait();return
            case .feed:break
            }
        }
        switch pager.finish(key:key,keys:keys,scrolling:scrolling,active:active,mode:mode,automatic:continueParts) {
        case .entry(let index):focus = Focus(key:deck.rows[index].key)
        case .repeatCurrent:player.replayPortrait()
        case .stop,.part:break
        }
    }
    private func open(_ row:Media) {
        guard active,!scrolling,focus == nil,let scope,owns(row.key) else { return }
        detailSeries = series
        let video = player.source ?? row
        let route = Destination(item:video,position:player.ready ? Int(max(0,player.clock)) : nil,
                                play:player.relatedPlaybackIntent,scope:scope)
        remember(row.key)
        pendingDetail = route.id
        player.stop()
        detail = route
    }
    @ViewBuilder private func destination(_ route:Destination) -> some View {
        if route.scope == library.historyScope {
            PrivacyGate(required:library.stored.contains(where:{ $0.id == route.item.key })) {
                DetailPlayer(item:route.item,jump:route.position,firstPlay:route.play,portraitReturn:{ item,time,play in
                    guard pendingDetail == route.id,scope == route.scope,library.historyScope == route.scope,
                          let key = pager.committed else { return }
                    if item.key == route.item.key {
                        pager.remember(key:key,position:time,play:play)
                    } else if let origin = detailSeries,origin.identity == route.item.key,
                              let destination = deck.select(item,from:key,series:origin) {
                        pager.remember(key:destination,position:time,play:play)
                        returnedKey = destination
                    }
                })
            }
            .onAppear { shownDetail = route.id }
            .onDisappear {
                guard shownDetail == route.id else { return }
                shownDetail = nil
                refreshID = UUID()
            }
        }
    }
}
