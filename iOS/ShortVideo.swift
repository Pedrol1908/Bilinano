// GPL-3.0 · StoryScreen.kt and PortraitVideoPager.kt.
import SwiftUI
import AVKit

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
    @State private var resolved:[String:Int] = [:]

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
    private var keys:[String] { feed.rows.map(\.key) }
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
    var body:some View {
        ScrollView(.vertical) {
            LazyVStack(spacing:0) {
                ForEach(feed.rows,id:\.key) { row in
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
            guard !scrolling,position.height > 0,!feed.rows.isEmpty else { return }
            settled = position
            let page = position.height / Double(feed.rows.count)
            if abs(position.offset - (position.offset / page).rounded()*page) <= 1 { settle(position) }
        }
        .scrollIndicators(.hidden)
        .background(.black)
        .onScrollPhaseChange { old,now,context in
            #if DEBUG && targetEnvironment(simulator)
            if now == .interacting && old != .interacting { drags += 1 }
            #endif
            scrolling = now != .idle
            if !scrolling {
                let position = PagePosition(context.geometry)
                settled = position
                settle(position)
            }
        }
        .navigationTitle("竖屏视频")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden,for:.tabBar)
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) { options }
        }
        .overlay {
            if feed.rows.isEmpty {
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
            if let settled { settle(settled) }
            else { activate() }
        }
        .task(id:request) {
            guard let ticket = request,let scope,scope == library.historyScope else { return }
            await feed.next(scope:scope)
            guard !Task.isCancelled,ticket == request,scope == library.historyScope else { return }
            request = nil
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
            if !current || !player.firstFrame || player.original?.key != row.key {
                Cover(row.cover).allowsHitTesting(false)
            }
            if current && (player.busy || player.buffering || player.waitingForFrame) {
                ProgressView().tint(.white).frame(maxWidth:.infinity,maxHeight:.infinity)
                    .allowsHitTesting(false)
            }
            VStack(alignment:.leading,spacing:9) {
                if current && !player.inFullScreen { MissingSoundMenu(engine:player) }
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
            if player.original?.key != row.key { activate(explicit:true) }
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
            let index = (feed.rows.firstIndex(where:{ $0.key == row.key }) ?? -1) + 1
            let seconds = player.player.currentTime().seconds
            let ms = seconds.isFinite ? Int(seconds * 1000) : -1
            let state = player.original?.key == row.key ? player.portraitSampleState : "stale"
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
        resolved = [:]
        selected = nil
        scrolling = false
        guard library.ready,visible else {
            scope = nil
            feed.stop(scope:library.historyScope)
            return
        }
        scope = library.historyScope
        feed.start(scope:library.historyScope,seed:seed,onlyVertical:onlyVertical,minRatio:ratio,fixture:fixture)
        if let first = pager.seed(keys:keys) {
            selected = first
            activate()
        } else { request = UUID() }
    }
    private func activate(explicit:Bool = false) {
        guard active,!scrolling,let key = pager.committed,
              let index = feed.rows.firstIndex(where:{ $0.key == key }) else { return }
        let row = feed.rows[index]
        if player.original?.key == key {
            if pager.resume(key:key) == true && player.error == nil && library.activeVideo === player {
                player.play()
            }
        } else {
            guard explicit || (library.mini == nil && library.pictureOwner == nil) else { return }
            let saved = pager.restore(key:key)
            let part = row.cid > 0 ? row.cid : resolved[key]
            player.start(row,library:library,jump:part == nil ? nil : saved?.position,part:part,
                         forcedPlay:explicit ? true : saved?.play)
            #if DEBUG && targetEnvironment(simulator)
            loads += 1
            #endif
            feed.visit(row.id)
        }
        if feed.rows.count-index-1 <= (onlyVertical ? 4 : 1),!feed.exhausted,!feed.busy,
           feed.message == nil,request == nil { request = UUID() }
    }
    private func settle(_ geometry:PagePosition) {
        guard active,!scrolling,!feed.rows.isEmpty,!player.inPictureInPicture,!player.requestingPicture else { return }
        let height = geometry.height / Double(feed.rows.count)
        let offset = geometry.offset
        let old = pager.committed
        if let key = pager.settle(candidate:selected,keys:keys,scrolling:scrolling,offset:Double(offset),height:Double(height)) {
            if let old,player.original?.key == old,player.ready {
                remember(old)
            }
            if selected != key { selected = key }
        }
        activate()
    }
    private func remember(_ key:String) {
        guard player.ready,player.original?.key == key else { return }
        if let current = player.source,current.cid > 0 { resolved[key] = current.cid }
        let play = pager.resume(key:key) ?? player.relatedPlaybackIntent
        pager.remember(key:key,position:player.clock,play:play)
    }
    private func suspend() {
        guard visible,!player.inPictureInPicture,let key = pager.committed,player.original?.key == key else { return }
        pager.suspend(key:key,play:player.relatedPlaybackIntent)
        player.pause()
    }
    private func leave() {
        guard !player.inFullScreen else { return }
        visible = false
        scrolling = false
        request = nil
        if let key = pager.committed,player.original?.key == key,player.ready {
            remember(key)
        }
        player.stop()
        if pendingDetail == nil {
            feed.stop(scope:library.historyScope)
            scope = nil
        }
    }
    private func finish() {
        guard let key = player.original?.key,!player.inFullScreen,!player.inPictureInPicture else { return }
        let mode = CompletionChoice(rawValue:completion) ?? .automatic
        let auto = UserDefaults.standard.bool(forKey:"continueParts")
        switch pager.finish(key:key,keys:keys,scrolling:scrolling,active:active,mode:mode,automatic:auto) {
        case .entry(let index):
            withAnimation(.easeInOut(duration:0.28)) { selected = feed.rows[index].key }
        case .repeatCurrent: player.replayPortrait()
        case .stop,.part: break
        }
    }
    private func open(_ row:Media) {
        guard active,let scope,player.original?.key == row.key else { return }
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
                          item.key == route.item.key,let key = pager.committed else { return }
                    pager.remember(key:key,position:time,play:play)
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
