// GPL-3.0 · StoryScreen.kt and PortraitVideoPager.kt.
import SwiftUI
import AVKit
import Combine

private struct PortraitPlaylistPicker:View {
    let list:PortraitMainPlayerSyncPolicy.External
    let current:String
    let queued:String?
    let choose:(Media) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private var matches:[Int] {
        let text = query.trimmed
        return list.rows.indices.filter { index in
            let row = list.rows[index]
            return text.isEmpty || row.title.localizedCaseInsensitiveContains(text) ||
                row.bv.localizedCaseInsensitiveContains(text) || row.name.localizedCaseInsensitiveContains(text)
        }
    }
    var body:some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(matches,id:\.self) { index in
                    let row = list.rows[index]
                    let selected = row.key == current
                    Button {
                        choose(row)
                        dismiss()
                    } label: {
                        HStack(spacing:12) {
                            Text(String(index+1)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            VStack(alignment:.leading,spacing:4) {
                                Text(verbatim:row.title.or(row.bv)).lineLimit(2)
                                if !row.name.isEmpty { Text(verbatim:row.name).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength:4)
                            if selected { Image(systemName:"speaker.wave.2.fill").foregroundStyle(.tint) }
                            else if queued == row.key {
                                Label("下一条",systemImage:"shuffle").font(.caption).foregroundStyle(.tint)
                            }
                        }.contentShape(Rectangle())
                    }
                    .id(row.key).buttonStyle(.plain).disabled(selected)
                    .accessibilityIdentifier("portrait-queue-row-" + String(index))
                }
                .onAppear { proxy.scrollTo(current,anchor:.center) }
                .overlay { if matches.isEmpty { ContentUnavailableView.search(text:query) } }
            }
            .navigationTitle(list.title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text:$query,prompt:"搜索标题、UP 主或 BV 号")
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }.presentationDetents([.medium,.large])
    }
}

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

private struct PortraitUnlockLayer:View {
    let pulse:Int
    let persistent:Bool
    let reveal:()->Void
    let unlock:()->Void
    @State private var visible = true
    @AppStorage("playerControlsTimeout") private var timeout = 0
    var body:some View {
        ZStack(alignment:.leading) {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform:reveal)
                .accessibilityHidden(true)
            if visible || persistent {
                Button(action:unlock) {
                    Label("解锁",systemImage:"lock.fill").font(.callout.weight(.semibold))
                        .foregroundStyle(.white).padding(.horizontal,14).frame(minHeight:44)
                        .background(.black.opacity(0.75),in:Capsule())
                }.buttonStyle(.plain).padding(.leading,24)
                    .accessibilityIdentifier("portrait-unlock")
            }
        }
        .accessibilityAction(.escape) { reveal() }
        .task(id:pulse) {
            visible = true
            guard let delay = PlayerSurfacePolicy.controlDelay(timeout,defaultSeconds:3) else { return }
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            if !Task.isCancelled { visible = false }
        }
    }
}

private struct PortraitDetailProgress:View {
    let visit:PortraitMainPlayerSyncPolicy.Visit
    let player:Transport
    let current:@MainActor () -> Bool
    @Environment(Library.self) private var library
    private struct Tick:Equatable {
        let key:String
        let item:ObjectIdentifier
        let pair:UUID?
        let seek:UInt
        let position:Double
        let play:Bool
        let firstFrame:Bool
    }
    private var tick:Tick? {
        guard current(),player.portraitPager,library.activeVideo === player,!library.privacy.locked,
              visit.ownsProgress(loan:player.portraitLoan,scope:library.historyScope,user:library.account?.id),
              player.ready,!player.busy,player.error == nil,
              visit.external == nil || player.firstFrame || player.player.timeControlStatus == .playing,
              player.firstFrame || player.clock > 0 || player.player.timeControlStatus == .playing,
              let source = player.source,let item = player.player.currentItem else { return nil }
        return Tick(key:source.key,item:ObjectIdentifier(item),pair:player.logPair,seek:player.seekRevision,
                    position:player.clock,play:player.relatedPlaybackIntent,firstFrame:player.firstFrame)
    }
    var body:some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of:tick,initial:true) { previous,value in
                guard let value,value == tick,let source = player.source,source.key == value.key else { return }
                // Preserve sub-second intentional seeks, including a paused
                // rewind to zero. Ordinary ticks keep the one-second threshold.
                let jumped = previous?.key == value.key && previous?.item == value.item &&
                    previous?.pair == value.pair && previous?.seek != value.seek && value.firstFrame
                visit.observe(source,position:value.position,play:value.play,final:jumped,firstFrame:value.firstFrame,
                              outputPlaying:player.player.timeControlStatus == .playing)
            }
    }
}

// PortraitVideoPager supplements belong to the settled player, not to the
// lazy row. An unresolved feed CID is never used as the request identity.
struct PortraitPageOwner:Equatable,Sendable {
    let scope:HistoryScope
    let visit,loan:UUID?
    let generation:UInt
    let slot,key,bv:String
    let aid,cid:Int
    let captions:UUID
    let item:ObjectIdentifier
    let pair:UUID?
}

private struct PortraitKeyboard:View {
    let page:PortraitPageOwner?
    let action:(PortraitSwitchPolicy.Key,PortraitPageOwner) -> Void
    @AppStorage("keyboardControls") private var enabled = true
    @State private var editing = false
    private func key(_ title:String,_ input:KeyEquivalent,_ command:PortraitSwitchPolicy.Key,
                     owner:PortraitPageOwner) -> some View {
        Button(title) {
            guard enabled,!editing,page == owner else { return }
            action(command,owner)
        }.keyboardShortcut(input,modifiers:[])
    }
    var body:some View {
        ZStack {
            Color.clear
            if enabled,!editing,let page {
                key("上一条",.upArrow,.previous,owner:page)
                key("上一页",.pageUp,.previous,owner:page)
                key("下一条",.downArrow,.next,owner:page)
                key("下一页",.pageDown,.next,owner:page)
                key("播放或暂停",.space,.toggle,owner:page)
                key("切换播放", "k",.toggle,owner:page)
            }
        }
        .frame(width:1,height:1).clipped().opacity(0.001).allowsHitTesting(false).accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for:UITextField.textDidBeginEditingNotification)) { _ in editing = true }
        .onReceive(NotificationCenter.default.publisher(for:UITextField.textDidEndEditingNotification)) { _ in editing = false }
        .onReceive(NotificationCenter.default.publisher(for:UITextView.textDidBeginEditingNotification)) { _ in editing = true }
        .onReceive(NotificationCenter.default.publisher(for:UITextView.textDidEndEditingNotification)) { _ in editing = false }
    }
}

private struct PortraitChapterVisit:Identifiable {
    let id = UUID()
    let page:PortraitPageOwner
    let chapters:[Chapter]
    let output:UUID
}

// ChapterListPanel. Opening or dismissing this list never changes play intent.
private struct PortraitChapterPanel:View {
    let engine:Transport
    let visit:PortraitChapterVisit
    let access:() -> PortraitProgressPolicy.ChapterAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(OfficialVibration.master) private var haptics = true

    private func entry(_ row:NativeChapterList.Row,selected:Bool) -> some View {
        Button {
            guard access() == .ready else { return }
            let list = NativeChapterList(visit.chapters,duration:engine.surfaceDuration)
            guard list.mayJump(row,in:engine.chapters,duration:engine.surfaceDuration) else {
                dismiss()
                return
            }
            if haptics,list.current(engine.surfaceClock)?.id != row.id {
                UIImpactFeedbackGenerator(style:.light).impactOccurred()
            }
            engine.jumpChapter(row.chapter)
            dismiss()
        } label: {
            HStack(spacing:12) {
                if !engine.offline,!typeSize.isAccessibilitySize,!row.chapter.image.isEmpty {
                    Cover(row.chapter.image).frame(width:80,height:45).clipShape(.rect(cornerRadius:7))
                }
                VStack(alignment:.leading,spacing:4) {
                    Text(row.chapter.text).font(.body.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        .fixedSize(horizontal:false,vertical:true)
                    Text(Format.clock(row.from) + " – " + Format.clock(row.to))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                if selected {
                    Image(systemName:"waveform").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                }
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("portrait-chapter-row-\(row.id)")
    }
    var body:some View {
        let state = access()
        let valid = state == .ready
        let list = NativeChapterList(visit.chapters,duration:engine.surfaceDuration)
        let active = list.current(engine.surfaceClock)?.id
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if state != .dismiss {
                        ForEach(list.rows) { row in
                            entry(row,selected:row.id == active).disabled(!valid).id(row.id)
                        }
                    }
                }
                .listStyle(.plain)
                .onAppear {
                    if valid,let target = list.focus(engine.surfaceClock) { proxy.scrollTo(target,anchor:.center) }
                }
                .navigationTitle("视频章节").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } }
                    ToolbarItem(placement:.topBarTrailing) {
                        ChapterPlacementMenu().disabled(!valid)
                            .accessibilityHint("隐藏标记仍可跳转章节。顶部和底部位置用于普通播放页。")
                    }
                    ToolbarItem(placement:.primaryAction) {
                        Button("定位当前章节",systemImage:"scope") {
                            if access() == .ready,let target = list.current(engine.surfaceClock)?.id {
                                proxy.scrollTo(target,anchor:.center)
                            }
                        }.disabled(!valid || active == nil)
                    }
                }
            }
        }
        .presentationDetents([.medium,.large])
        .onChange(of:state,initial:true) { _,value in if value == .dismiss { dismiss() } }
    }
}

struct StoryFeed: View {
    var seed:Media?
    var mainVisit:PortraitMainPlayerSyncPolicy.Visit? = nil
    var finishMainVisit:(() -> Void)? = nil
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("storyOnlyVertical") private var onlyVertical = false
    @AppStorage("storyVerticalRatio") private var ratio = 1.0
    @AppStorage("completionChoice") private var completion = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reduceMotion") private var steadyPager = false
    @State private var feed = StoryFeedSession()
    @State private var feedMode = PortraitRecommendationPolicy.Mode.automatic
    @State private var refreshTail = false
    @State private var forgetContinuation = false
    @State private var waitingTail:PortraitRecommendationPolicy.Tail?
    @State private var recommendations = ShortMenuPolicy.Feed()
    @State private var localFeedback = ShortMenuPolicy()
    @State private var rejectionPage:PortraitPageOwner?
    @State private var hiddenBatch = false
    @State private var feedbackScope:HistoryScope?
    @State private var horizontal = ShortLandscape()
    @State private var scope:HistoryScope?
    @State private var pager = PortraitSwitchPolicy()
    @State private var selected:String?
    @State private var scrolling = false
    // Pager state follows the settled video, never the lifetime or index of a lazy cell.
    @State private var lockedPortrait:PortraitPagerLockPolicy.Owner?
    @State private var portraitLockPulse = 0
    @State private var portraitLockHaptic = 0
    @State private var window:PortraitPreloadPolicy.Position?
    @AppStorage("playerHeat") private var playerHeat = false
    @State private var hiddenHeatPart:PortraitProgressPolicy.HeatPart?
    @State private var displayedHeat:HeatRequest?
    @AppStorage("prefetchVideo") private var prefetchVideo = false
    @AppStorage("portraitMobileMetadata") private var mobileMetadata = false
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("quality") private var preferredQuality = 0
    @AppStorage(PlaybackQualityMode.mobileKey) private var cellularQuality = 0
    @AppStorage(PlaybackQualityMode.autoKey) private var automaticQuality = false
    @AppStorage(PlaybackQualityMode.saverKey) private var qualitySaver = 0
    @AppStorage("defaultAudio") private var preloadAudio = Pai.followLastAudio
    @AppStorage("lastAudio") private var preloadLastAudio = 0
    @AppStorage("firstCodec") private var preloadCodec = VideoCodec.hevc.rawValue
    @AppStorage(PlaybackCDNPreference.key) private var preloadCDN = "auto"
    @AppStorage("secondCodec") private var preloadFallback = VideoCodec.avc.rawValue
    @State private var manipulating = false
    @State private var chromeVisible = true
    @State private var chromeModalID:UUID?
    @State private var portraitComposer = DanmakuComposerPolicy.PortraitSession<PortraitPageOwner>()
    private var chromeModal:Bool { chromeModalID != nil }
    @State private var engagementModal = false
    @State private var comments:PortraitCommentVisit?
    @State private var authorPreview:UPPreviewVisit?
    @State private var sharing:PortraitShareVisit?
    @State private var loginAfterShare:PortraitShareVisit?
    @State private var showEnhancement = false
    @State private var showBulletPreferences = false
    @State private var chapterVisit:PortraitChapterVisit?
    @State private var progressScrub = PortraitProgressPolicy.Scrub()
    private var scrubbing:Bool { progressScrub.active != nil }
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage("pinchZoomSnapAndBadgeEnabled") private var zoomBadge = true
    @State private var player:Transport
    private let borrowed:Bool
    init(seed:Media? = nil,mainVisit:PortraitMainPlayerSyncPolicy.Visit? = nil,
         sharedPlayer:Transport? = nil,finishMainVisit:(() -> Void)? = nil) {
        self.seed = seed
        self.mainVisit = mainVisit
        self.finishMainVisit = finishMainVisit
        let shared = mainVisit?.shared == true ? sharedPlayer : nil
        borrowed = shared != nil
        _player = State(initialValue:shared ?? Transport())
        _shuffled = State(initialValue:mainVisit?.external?.shuffle.enabled == true)
    }
    private var ownsPlayer:Bool {
        guard borrowed else { return true }
        guard let mainVisit,let loan = player.portraitLoan else { return false }
        return loan.owns(mainVisit,scope:library.historyScope,user:library.account?.id,seat:mainVisit.seat) &&
            player.portraitPager && library.activeVideo === player &&
            player.seat.detail == nil && player.seat.floating == nil
    }
    private func ownsSlot(_ slot:Media) -> Bool {
        if !borrowed { return deck.owns(player.original,slot:slot) }
        return ownsPlayer && PortraitMainPlayerSyncPolicy.Loan.ownsSlot(slot,resolved:deck.cid(slot),
            source:player.source,original:player.original)
    }
    @State private var visible = false
    @State private var request:UUID?
    @State private var settled:PagePosition?
    @State private var swipeStart:PortraitSwitchPolicy.Travel?
    @State private var trackingPage = false
    @State private var lastRecenter:PortraitSwitchPolicy.Recenter?
    @State private var pageGeneration:UInt = 0
    @State private var visiblePages:PortraitProgressPolicy.Viewport?
    @State private var heatMemory = PortraitHeatMemory.Store()
    @State private var shownDetail:UUID?
    @State private var deck = PortraitDeck()
    @State private var watchHint = NextWatchPolicy()
    @AppStorage("nextVideoPrompt") private var watchStyle = 2
    @State private var focus:Focus?
    @State private var choosing = false
    @State private var choice:Choice?
    @State private var pickerAction:PortraitMainPlayerSyncPolicy.QueueAction?
    @State private var detailSeries:PortraitSeries?
    @State private var introVisit:PortraitDetailVisit?
    @State private var showIntroduction = false
    @State private var introRoute:PortraitDetailVisit.Route?
    @State private var returnedKey:String?
    @AppStorage("collectionSwipeSwitchEnabled") private var expandCollections = true
    @AppStorage("continueParts") private var continueParts = false
    @AppStorage("continueList") private var continueList = false
    @State private var shuffled:Bool
    private var externalList:PortraitMainPlayerSyncPolicy.External? { mainVisit?.external }
    private var playlistAction:PortraitMainPlayerSyncPolicy.QueueAction? {
        guard externalList != nil,active,!scrolling,!trackingPage,!scrubbing,!manipulating,
              !portraitLocked,!library.showLogin,pendingDetail == nil,focus == nil,
              pager.pendingPresentation == nil,let slot = currentSlot,selected == slot.key,
              ownsSlot(slot),library.activeVideo === player,let source = player.source,
              player.portraitPager,!player.inFullScreen,!player.inPictureInPicture,
              !player.requestingPicture,!player.dlna.active,!player.player.isExternalPlaybackActive else { return nil }
        return mainVisit?.queueAction(slot:slot.key,source:source,playback:player.portraitPlaybackID,
            pause:player.portraitRemotePause,scope:library.historyScope,user:library.account?.id,
            rows:player.playlist,watchLater:player.watchLater)
    }
    private struct Choice {
        let source:String
        let target:Media
    }
    private struct Focus {
        let id = UUID()
        let key:String
        var manual = false
        var previous = false
        var animateAdvance = false
    }
    private var currentSlot:Media? {
        guard let key = pager.committed else { return nil }
        return deck.rows.first { $0.key == key }
    }
    private var progressSource:Media? {
        guard let slot = currentSlot,ownsSlot(slot),let source = player.source,
              deck.accepts(source,slot:slot) else { return nil }
        return source
    }
    private func owns(_ key:String) -> Bool {
        if !borrowed,player.original?.key == key { return true }
        guard let row = deck.rows.first(where:{ $0.key == key }) else { return false }
        return ownsSlot(row)
    }
    private var series:PortraitSeries? { active ? playbackSeries : nil }
    private var playbackSeries:PortraitSeries? {
        guard externalList == nil,player.ready,!player.busy,player.error == nil,!player.offline,
              !library.privacy.locked,library.activeVideo === player,
              let slot = currentSlot,ownsSlot(slot),
              let source = player.source,deck.accepts(source,slot:slot) else { return nil }
        return PortraitSeries(source:source,guide:player.episodeGuide,inherited:deck.inherited)
    }
    private var seriesKey:String? {
        guard player.ready,!player.busy,!player.offline,player.error == nil else { return nil }
        return player.source?.key
    }

    private typealias PagePosition = PortraitSwitchPolicy.Layout
    @State private var detail:Destination?
    @State private var pendingDetail:UUID?
    @State private var detailDeparture:PortraitMainPlayerSyncPolicy.Departure?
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
        var fromBas = false
        var cursor:PortraitMainPlayerSyncPolicy.Cursor? = nil
        var origin:PortraitSwitchPolicy.DetailOrigin? = nil
    }
    private var currentStory:Bool {
        visible && library.ready && detail == nil && shownDetail == nil &&
            scope == library.historyScope && ownsPlayer && mainVisit?.finished != true && !library.privacy.locked
    }
    private var active:Bool {
        PortraitSwitchPolicy.allowsPlayback(current:currentStory,resumed:phase == .active,background:false)
    }
    private var keepsPortraitAudio:Bool {
        guard currentStory,pendingDetail == nil,mainVisit?.finished != true,
              !library.privacy.locked,!library.showLogin,library.mini == nil,library.pictureOwner == nil,
              library.activeVideo === player,player.portraitPager,player.ownsVideoEnhancement,
              let slot = currentSlot,ownsSlot(slot),let source = player.source,
              source.bv == slot.bv,deck.cid(slot).map({ $0 == source.cid }) ?? true,
              pager.pendingPresentation == nil || player.permitsPortraitBackgroundTarget(source) else { return false }
        return PortraitSwitchPolicy.allowsPlayback(current:currentStory,resumed:false,
            background:player.sessionExit(.read()).background)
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
        let layoutKeys = keys
        let generation = pageGeneration
        return ScrollView(.vertical) {
            LazyVStack(spacing:0) {
                ForEach(deck.rows,id:\.key) { row in
                    page(row,current:row.key == pager.committed && scope == library.historyScope && ownsPlayer)
                        .containerRelativeFrame(.vertical)
                        .id(row.key)
                }
            }.scrollTargetLayout()
        }
        .scrollPosition(id:$selected,anchor:.center)
        .scrollTargetBehavior(.paging)
        .scrollDisabled(!portraitUserScroll)
        .onScrollTargetVisibilityChange(idType:String.self,threshold:0.001) { slots in
            guard generation == pageGeneration else { return }
            let next = PortraitProgressPolicy.Viewport(generation:generation,slots:Set(slots))
            if visiblePages != next { visiblePages = next }
        }
        .onScrollGeometryChange(for:PagePosition.self) {
            PagePosition(generation:generation,height:Double($0.contentSize.height),
                         offset:Double($0.contentOffset.y + $0.contentInsets.top),keys:layoutKeys,
                         width:Double($0.containerSize.width))
        } action: { _,position in
            guard position.canObserve(keys,generation:pageGeneration) else { return }
            trackResize(position)
            if scrolling { slideWindow(position) }
            // A programmatic page change may complete without a phase transition.
            guard !scrolling else { return }
            settled = position
            if position.centered != nil,!trackingPage { settle(position) }
        }
        .scrollIndicators(.hidden)
        .background(.black)
        .onScrollPhaseChange { old,now,context in
            guard generation == pageGeneration else { return }
            let position = PagePosition(generation:generation,height:Double(context.geometry.contentSize.height),
                offset:Double(context.geometry.contentOffset.y + context.geometry.contentInsets.top),keys:layoutKeys,
                width:Double(context.geometry.containerSize.width))
            #if DEBUG && targetEnvironment(simulator)
            if now == .interacting && old != .interacting { drags += 1 }
            #endif
            trackingPage = now == .tracking
            if now == .interacting {
                waitingTail = nil
                rejectionPage = nil
                focus = nil
                pager.userBeganScrolling()
                lastRecenter = nil
                if !scrolling || swipeStart == nil {
                    swipeStart = PortraitSwitchPolicy.Travel(position,owner:pager.committed,keys:layoutKeys)
                }
            } else if now == .animating,!scrolling,focus == nil,pager.pendingPresentation == nil {
                // An accessibility page action can animate without a touch.
                // Keep the last viewport so a resize cannot act as that action.
                swipeStart = PortraitSwitchPolicy.Travel(settled,owner:pager.committed,keys:layoutKeys)
            }
            trackResize(position)
            // Touch tracking alone must not cancel taps, horizontal seeks,
            // pinch or long press. Touching an existing fling is not a settle.
            if now != .tracking { scrolling = now != .idle }
            if scrolling {
                settled = nil
                slideWindow(position)
            }
            else if now == .idle { window = nil }
            if now == .idle,!manipulating,!scrubbing,position.canObserve(keys,generation:pageGeneration) {
                settled = position
                settle(position)
            }
        }
    }
    var body:some View {
        portraitPages
        .overlay(alignment:.topLeading) { exitHorizontal }
        .modifier(ShortLandscapeLayout(mode:horizontal))
        .onChange(of:boundPage?.landscapeOwner) { _,current in
            if horizontal.owner != current { horizontal.exit() }
        }
        .background {
            if let mainVisit {
                let owner = pager.committed
                let generation = pageGeneration
                PortraitDetailProgress(visit:mainVisit,player:player) {
                    owner != nil && owner == pager.committed && generation == pageGeneration &&
                        pendingDetail == nil && (active || (mainVisit.external != nil && keepsPortraitAudio)) &&
                        !library.privacy.locked && library.activeVideo === player &&
                        mainVisit.scope == library.historyScope && progressSource != nil
                }
            }
        }
        .onChange(of:windowIntent,initial:true) { refreshPortraitWindow() }
        .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange)) { _ in refreshPortraitWindow() }
        .onChange(of:player.portraitTap) { togglePortraitControls() }
        .onChange(of:player.controlsPulse) { if !player.portraitClean { chromeVisible = true } }
        .onChange(of:voiceOver) { if voiceOver { chromeVisible = true; player.portraitClean = false } }
        .onChange(of:player.error) { if player.error != nil { chromeVisible = true; player.portraitClean = false } }
        .onChange(of:pager.committed) { resetPortraitInput() }
        .sheet(isPresented:$showEnhancement) { PrivacyGate { PlayerEnhancementPanel(engine:player) } }
        .sheet(item:$chapterVisit) { visit in
            PrivacyGate {
                PortraitChapterPanel(engine:player,visit:visit) {
                    chapterVisit?.id == visit.id ? chapterAccess(visit) : .dismiss
                }
            }
        }
        .sheet(isPresented:$showBulletPreferences) {
            PrivacyGate {
                NavigationStack {
                    BulletPreferences(engine:player)
                        .toolbar {
                            ToolbarItem(placement:.confirmationAction) {
                                Button("完成") { showBulletPreferences = false }
                            }
                        }
                }
            }
        }
        .sheet(item:Binding(get:{ player.selectedBullet },set:{ player.selectedBullet = $0 })) { selection in
            PrivacyGate { BulletMenu(selection:selection,engine:player) }
                .onDisappear { player.bulletHits.release(selection.id) }
        }
        .onChange(of:seriesKey) { enrich() }
        .onChange(of:expandCollections) { if expandCollections { enrich() } }
        .onChange(of:library.privacy.locked) {
            if library.privacy.locked {
                portraitComposer = .init()
                choosing = false; choice = nil; cancelFocus(); resetPortraitInput()
            }
            else { refreshID = UUID(); enrich() }
        }
        .onChange(of:privateMode) {
            portraitComposer = .init()
            heatMemory = PortraitHeatMemory.Store()
            rejectionPage = nil
            feedbackScope = nil
            localFeedback = ShortMenuPolicy.read(library.historyScope)
            changeRecommendations(privacy:true)
        }
        .sheet(isPresented:$showIntroduction,onDismiss:finishIntroduction) {
            if let visit = introVisit {
                PortraitDetailSheet(visit:visit,engine:player,current:{
                    introVisit?.id == visit.id && pager.committed == visit.slot && owns(visit.slot) &&
                        visible && !scrolling && detail == nil && shownDetail == nil && pendingDetail == nil &&
                        scope == visit.scope && focus == nil
                },choose:{ route in
                    guard showIntroduction,active,introVisit?.id == visit.id,introRoute == nil,
                          pager.committed == visit.slot,owns(visit.slot),visit.matches(player,library:library) else { return }
                    introRoute = route
                    showIntroduction = false
                }).id(visit.id)
            } else { Button("返回播放") { showIntroduction = false } }
        }
        .sheet(isPresented:Binding(get:{ feedbackScope != nil },set:{ if !$0 { feedbackScope = nil } })) {
            PrivacyGate {
                if let expected = feedbackScope,expected == library.historyScope,!privateMode {
                    ShortMenuHistory(value:localFeedback,restore:{ bv in
                        guard active,!privateMode,feedbackScope == expected,expected == library.historyScope else { return }
                        var feedback = ShortMenuPolicy.read(expected)
                        feedback.restore(bv)
                        if feedback.write(expected,current:library.historyScope,user:library.account?.id) {
                            localFeedback = feedback
                        }
                    })
                }
            }
        }
        .sheet(isPresented:$choosing,onDismiss:chooseEpisode) {
            if let list = externalList,let action = pickerAction,action == playlistAction {
                let slot = action.slot
                PrivacyGate {
                    let queued = shuffled ? list.adjacent(from:slot,next:true,
                        wrap:completion == CompletionChoice.loop.rawValue)?.key : nil
                    PortraitPlaylistPicker(list:list,current:slot,queued:queued) { row in
                        guard choosing,pickerAction == action,playlistAction == action else { return }
                        choice = Choice(source:slot,target:row)
                    }
                }
            } else if let current = series {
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
        .toolbar(horizontal.expanded ? .hidden : .automatic,for:.navigationBar)
        .navigationBarBackButtonHidden(portraitLocked || horizontal.expanded)
        .toolbar {
            if !horizontal.expanded && portraitLocked {
                ToolbarItem(placement:.topBarLeading) {
                    Button(action:revealPortraitLock) {
                        Label("提示屏幕已锁定",systemImage:"chevron.backward")
                    }.keyboardShortcut(.escape,modifiers:[])
                }
                ToolbarItem(placement:.topBarTrailing) {
                    Button(action:unlockPortrait) {
                        Label("解锁屏幕",systemImage:"lock.open.fill")
                    }.accessibilityIdentifier("portrait-toolbar-unlock")
                }
            } else if !horizontal.expanded {
                if mainVisit != nil {
                    ToolbarItem(placement:.topBarLeading) {
                        Button { finishInDetail() } label: {
                            Label("返回播放页",systemImage:"chevron.backward")
                        }.keyboardShortcut(.escape,modifiers:[])
                            .accessibilityIdentifier("portrait-return-detail")
                    }
                }
                ToolbarItem(placement:.topBarTrailing) { options }
            }
        }
        .overlay {
            if deck.rows.isEmpty {
                if feed.busy || request != nil && feed.message == nil { ProgressView().tint(.white) }
                else {
                    Empty(feed.message ?? "暂无竖屏视频") { request = UUID() }.foregroundStyle(.white)
                }
            }
        }
        .background { basHost }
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
            if phase == .active {
                synchronizePortraitPage()
                refreshID = UUID()
            } else { suspend() }
            publishPortraitCommands()
        }
        .onChange(of:library.ready) { if library.ready { prepare() } }
        .onChange(of:library.historyScope) {
            portraitComposer = .init()
            shownDetail = nil
            detail = nil
            pendingDetail = nil
            prepare()
        }
        .onChange(of:onlyVertical) { changeRecommendations() }
        .onChange(of:ratio) { if onlyVertical { changeRecommendations() } }
        .onChange(of:canRefreshTail) { if canRefreshTail { replaceTail() } }
        .onReceive(player.portraitCommand) { command in receivePortraitCommand(command) }
        .onChange(of:portraitCommandBlocked) { publishPortraitCommands() }
        .onChange(of:completion) { waitingTail = nil; publishPortraitCommands() }
        .onReceive(player.portraitDidEnd) { event in
            if phase != .active || UIApplication.shared.applicationState == .background {
                receivePortraitEnd(event)
            }
        }
        .onChange(of:player.portraitEnd) {
            guard let event = player.portraitEnd else { deferredBasEnd = nil; return }
            receivePortraitEnd(event)
        }
        .onChange(of:ownsPlayer) {
            guard borrowed,!ownsPlayer,let mainVisit,!mainVisit.finished else { return }
            mainVisit.finish()
            player.discardPortrait(mainVisit)
            finishMainVisit?()
        }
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
            if let returning = pendingDetail {
                // Let a just-dismissed child detach before deciding whether
                // another window now owns playback. Never stop that owner.
                for _ in 0..<24 {
                    guard let other = library.activeVideo,other !== player,
                          library.mini == nil,library.pictureOwner == nil else { break }
                    do { try await Task.sleep(for:.milliseconds(30)) } catch { return }
                    guard !Task.isCancelled,active,pendingDetail == returning else { return }
                }
            }
            pendingDetail = nil
            detailSeries = nil
            if pager.pendingPresentation != nil {
                synchronizePortraitPage()
                return
            }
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
            guard externalList == nil,let ticket = request,let scope,scope == library.historyScope else { return }
            hiddenBatch = false
            // An entirely dismissed page should neither stall the pager nor
            // trigger unbounded fetching. Never retry a failed API response.
            for _ in 0..<3 {
                let count = recommendations.received
                let anchor = progressSource ?? currentSlot
                await feed.next(scope:scope,current:anchor,existing:deck.rows,mode:feedMode,
                    detail:mainVisit != nil,blocked:Set(localFeedback.dislikedBvids),
                    personal:scope.primary > 0 && !privateMode)
                guard !Task.isCancelled,ticket == request,scope == library.historyScope,!refreshTail else { return }
                localFeedback = ShortMenuPolicy.read(scope)
                let appended = recommendations.append(feed.rows,feedback:localFeedback,seed:nil)
                hiddenBatch = !appended && feed.rows.count > count && feed.message == nil
                if !hiddenBatch || feed.exhausted || feed.busy { break }
            }
            request = nil
            deck.append(recommendations.rows)
            if let first = pager.seed(keys:keys) {
                selected = first
                activate()
            }
            if let page = rejectionPage {
                rejectionPage = nil
                advanceRejected(page)
            }
            if let tail = waitingTail {
                waitingTail = nil
                if tail.current(request:ticket,event:player.portraitEnd,slot:pager.committed,
                                generation:pageGeneration,pause:player.portraitRemotePause,
                                seek:player.seekRevision,mode:completion),keys.last != tail.slot,
                   active,!trackingPage,let page = boundPage,page.key == tail.key {
                    finish()
                }
            }
        }
    }
    private func lockPortrait(_ owner:PortraitPagerLockPolicy.Owner?) {
        guard let owner,owner == portraitLockOwner,canLockPortrait else { return }
        if let source = player.source,let slot = currentSlot { deck.confirm(source,slot:slot) }
        player.releaseSpeed(force:true)
        player.dragPreview = nil
        player.invalidateBulletTouch()
        window = nil
        lockedPortrait = owner
        portraitLockHaptic &+= 1
        revealPortraitLock()
    }
    private func toggleClean() {
        guard acceptsPortrait,!scrubbing,!manipulating,!voiceOver else { return }
        player.portraitClean.toggle()
        chromeVisible = !player.portraitClean
        if player.portraitClean { player.invalidateBulletTouch() }
    }
    private var options:some View {
        Menu {
            let owner = portraitLockOwner
            let page = presentedPage
            Button {
                guard let page,page == presentedPage else { return }
                lockPortrait(owner)
            } label: {
                Label("锁定屏幕",systemImage:"lock.fill")
            }.disabled(!canLockPortrait || page == nil).accessibilityIdentifier("portrait-lock")
            Button(player.portraitClean ? "退出清屏" : "清屏播放") {
                guard let page,page == presentedPage else { return }
                toggleClean()
            }.disabled(!acceptsPortrait || voiceOver || page == nil)
            if active,ownsPlayer,let slot = currentSlot,ownsSlot(slot) {
                SessionBackgroundControls(engine:player)
            }
            chapterMenuEntry("portrait-chapters")
            if !privateMode,!localFeedback.dislikedBvids.isEmpty {
                let expected = library.historyScope
                Button("管理不感兴趣的视频 · \(localFeedback.dislikedBvids.count)",systemImage:"eye.slash") {
                    guard acceptsPortrait,!privateMode,expected == library.historyScope else { return }
                    localFeedback = ShortMenuPolicy.read(expected)
                    feedbackScope = expected
                }
            }
            if externalList == nil {
                if fixture == nil {
                    Menu {
                        Picker("后续推荐来源",selection:Binding(get:{ feedMode },set:{ mode in
                            guard acceptsPortrait,let page,page == presentedPage,
                                  !scrubbing,!manipulating,mode != feedMode else { return }
                            feedMode = mode
                            changeRecommendations()
                        })) {
                            ForEach(PortraitRecommendationPolicy.Mode.allCases,id:\.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        Button("换一批未看视频",systemImage:"arrow.clockwise") {
                            guard acceptsPortrait,let page,page == presentedPage else { return }
                            changeRecommendations()
                        }
                    } label: { Label("后续推荐 · " + feed.sourceLabel,systemImage:"rectangle.stack") }
                    .disabled(page == nil || !acceptsPortrait || manipulating || scrubbing)
                    .accessibilityIdentifier("portrait-recommendation-source")
                    .accessibilityHint("仅替换尚未浏览的视频。当前播放位置和暂停状态保持不变。")
                }
                Toggle("只看竖屏视频",isOn:$onlyVertical)
                if onlyVertical {
                    Picker("最低高宽比",selection:$ratio) {
                        ForEach(8...15,id:\.self) { amount in
                            Text(String(format:"%.1f",Double(amount)/10)).tag(Double(amount)/10)
                        }
                    }
                }
                Toggle("滑动浏览分 P 和合集",isOn:$expandCollections)
            }
            if let list = externalList,list.rows.count > 1,let action = playlistAction {
                Toggle(isOn:Binding(get:{ shuffled },set:{ value in
                    guard acceptsPortrait,action == playlistAction,player.ready,
                          !player.busy,player.error == nil,player.firstFrame else { return }
                    captureForDetail()
                    guard mainVisit?.setShuffle(value,action:action,current:playlistAction) == true else { return }
                    shuffled = list.shuffle.enabled
                    publishPortraitCommands()
                })) { Label("竖屏列表随机播放",systemImage:"shuffle") }
                .disabled(!acceptsPortrait || !player.ready || player.busy || player.error != nil || !player.firstFrame)
                .accessibilityIdentifier("portrait-queue-shuffle")
                .accessibilityHint("上下滑动仍按列表原顺序浏览，上一条返回实际播放历史。")
            }
            Button {
                guard acceptsPortrait,!manipulating,!scrubbing else { return }
                showBulletPreferences = true
            } label: { Label("弹幕样式与屏蔽",systemImage:"text.bubble") }
            .disabled(!acceptsPortrait).accessibilityIdentifier("portrait-danmaku-style")
            Toggle("高能进度条",isOn:$playerHeat)
                .accessibilityIdentifier("portrait-progress-heat")
                .accessibilityHint("与普通播放共用设置。没有官方热度时会尝试读取分段弹幕计算密度。")
            Toggle("Wi-Fi 扩展预载至三条",isOn:$prefetchVideo)
            Toggle("允许蜂窝网络预取下一条播放信息",isOn:$mobileMetadata)
                .accessibilityHint("只请求视频资料和播放地址，不在蜂窝网络预缓冲音视频。")
            if completion == CompletionChoice.automatic.rawValue {
                if externalList != nil {
                    Toggle("自动播放列表下一条",isOn:$continueList)
                    Toggle("自动播放同一视频下一 P",isOn:$continueParts)
                } else { Toggle("自动播放下一 P 或合集下一集",isOn:$continueParts) }
            }
            Picker("播完后",selection:$completion) {
                ForEach(CompletionChoice.displayOrder,id:\.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
        } label: {
            Label("竖屏播放设置",systemImage:"slider.horizontal.3")
        }
    }
    private struct WindowIntent:Equatable {
        let scope:HistoryScope
        let source:String
        let rows:[Media]
        let resolved:[String:Int]
        let committed:Int
        let continuing:Bool
        let position:PortraitPreloadPolicy.Position
        let quality,cellularQuality:Int
        let automaticQuality:Bool
        let qualitySaver:Int
        let extended,mobile,ready:Bool
        let audio:Int
        let firstCodec,secondCodec,cdn:String
        let rate:Float
    }
    private var windowIntent:WindowIntent? {
        guard active,fixture == nil,let scope,let row = currentSlot,!portraitBlocked,
              !privateMode,!player.offline,player.error == nil,library.activeVideo === player,
              owns(row.key),let index = deck.rows.firstIndex(where:{ $0.key == row.key }),
              let source = player.source else { return nil }
        let position = window ?? PortraitPreloadPolicy.Position(anchor:index,candidate:nil,early:nil)
        let continuing = externalList != nil && player.original != nil
        let speed = PortraitPreloadPolicy.speed(continuing:continuing,current:player.rate,
            beforeHold:player.heldRate.previous,preferred:RateChoices.preferred())
        return .init(scope:scope,source:source.key,rows:deck.rows,resolved:deck.resolved,committed:index,
                     continuing:continuing,position:position,quality:preferredQuality,
                     cellularQuality:cellularQuality,automaticQuality:automaticQuality,qualitySaver:qualitySaver,
                     extended:prefetchVideo,mobile:mobileMetadata,ready:player.ready && !player.busy && !player.buffering,
                     audio:TrackPreference.requested(preloadAudio,last:preloadLastAudio),
                     firstCodec:preloadCodec,secondCodec:preloadFallback,cdn:preloadCDN,rate:speed)
    }
    private func refreshPortraitWindow() {
        guard ownsPlayer else { return }
        guard let intent = windowIntent else { player.stopPortraitWindow(); return }
        let resolved = intent.rows.map { row in
            var item = row
            if row.cid == 0,let cid = intent.resolved[row.key] { item.cid = cid }
            return item
        }
        player.warmPortrait(rows:resolved,position:intent.position,committed:intent.committed,
                            continuing:intent.continuing)
    }
    private func trackResize(_ position:PagePosition) {
        guard let travel = swipeStart,!travel.interrupted,travel.origin.generation == position.generation,
              !travel.sameSize(position) else { return }
        swipeStart?.observe(position)
        window = nil
    }
    private func slideWindow(_ geometry:PagePosition) {
        guard active,portraitUserScroll,focus == nil,swipeStart?.interrupted != true,
              geometry.matches(keys,generation:pageGeneration),
              let key = pager.committed,let index = keys.firstIndex(of:key),
              let next = PortraitPreloadPolicy.position(offset:geometry.offset,
                  pageHeight:geometry.pageHeight,count:deck.rows.count,
                  committed:index,scrolling:true) else { return }
        if next != window { window = next }
        // PortraitVideoPager 701 keeps both playing tracks until idle. The
        // crossed midpoint is a preload priority, never a playback request.
    }
    @State private var basGate = BasNavigation.Gate()
    @State private var showingBas = false
    @State private var basWeb:BasNavigation.WebVisit?
    @State private var deferredBasEnd:UUID?
    private var basWaiting:Bool {
        basWeb != nil || showingBas || basGate.pending != nil || basGate.approved != nil
    }
    // Keep validation independent from the prompt's own interaction lock.
    // A page crossing, seek, new render snapshot or session change invalidates it.
    private var basOrigin:BasNavigation.Origin? {
        guard active,!scrolling,focus == nil,pendingDetail == nil,!portraitOverlayBusy,
              !manipulating,!scrubbing,!portraitLocked,!player.portraitClean,!player.inFullScreen,
              !player.awaitingPortraitOutput,!PlayerZoom.zoomed(player.zoomScale),
              library.activeVideo === player,let slot = currentSlot,ownsSlot(slot),
              let current = player.source,current.cid > 0,current.interactive != true,
              player.firstFrame,player.ready,!player.busy,player.error == nil,!player.controlsLocked,
              !player.storySwitching,player.story == nil,player.storyPrompt == nil,
              !player.usingProjection,!player.dlna.busy,!player.dlna.active,
              !player.player.isExternalPlaybackActive,let scope,scope == library.historyScope,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              UserDefaults.standard.object(forKey:"dmAdvanced") as? Bool != false,
              UserDefaults.standard.object(forKey:"dmTap") as? Bool != false,
              UserDefaults.standard.object(forKey:"danmaku") as? Bool != false else { return nil }
        return .init(media:current.key,scope:scope,revision:player.bullets.revision,seek:player.seekRevision)
    }
    private func askBas(_ link:BasNavigation) {
        guard !basWaiting,let origin = basOrigin else { return }
        basGate.offer(link,from:origin)
        showingBas = true
    }
    private func clearBas() {
        showingBas = false
        basGate = BasNavigation.Gate()
    }
    private var basHost:some View {
        Color.clear.frame(width:0,height:0).allowsHitTesting(false)
            .alert("打开弹幕指向的站内视频？",isPresented:$showingBas,presenting:basGate.pending) { request in
                Button("取消",role:.cancel) { clearBas() }
                Button("应用内打开") { basGate.accept(request,current:basOrigin) }
                Button("打开哔哩哔哩网页版") {
                    guard let next = basGate.browser(request,current:basOrigin) else { return }
                    player.pause()
                    basWeb = next
                }
            } message: { request in Text(verbatim:request.target.prompt) }
            .sheet(item:$basWeb) { site in
                PrivacyGate {
                    if site.accepts(scope:library.historyScope,media:player.source?.key,locked:library.privacy.locked) {
                        WebPage(url:site.url).ignoresSafeArea()
                    }
                }
            }
            .onChange(of:library.historyScope) { basWeb = nil }
            .onChange(of:player.source?.key) { basWeb = nil }
            .onChange(of:library.privacy.locked) { if library.privacy.locked { basWeb = nil } }
            .onChange(of:basOrigin) { _,next in
                if let route = basGate.pending ?? basGate.approved,route.origin != next { clearBas() }
            }
            .onChange(of:basWaiting) {
                guard !basWaiting,let end = deferredBasEnd else { return }
                deferredBasEnd = nil
                if ownsPlayer,player.portraitEnd == end { finish() }
            }
            .onDisappear { deferredBasEnd = nil; clearBas() }
            .task(id:basGate.approved?.id) {
                if let request = basGate.approved { await openBas(request) }
            }
    }
    private func openBas(_ request:BasNavigation.Request) async {
        guard !Task.isCancelled,basGate.approved == request,request.origin == basOrigin else { return }
        do {
            let item = try await Service.shared.basMedia(request)
            guard !Task.isCancelled,basGate.consume(request,current:basOrigin),
                  let slot = currentSlot,ownsSlot(slot) else { return }
            guard let item else {
                player.showFeedback(.message("视频、分集或时间不可用","exclamationmark.circle"))
                return
            }
            deferredBasEnd = nil
            // A borrowed transport belongs to the original detail's navigation
            // stack. Release it before pushing a new detail, retaining the old
            // snapshot separately for the return trip.
            if mainVisit != nil {
                finishInDetail(bas:(item,request.target.seconds))
            } else {
                remember(slot.key)
                let route = Destination(item:item,position:request.target.seconds,play:true,
                                        scope:request.origin.scope,fromBas:true)
                detailSeries = nil
                detailDeparture = player.portraitDeparture(in:library)
                pendingDetail = route.id
                player.stop()
                detail = route
            }
        } catch {
            guard !Task.isCancelled,basGate.consume(request,current:basOrigin),
                  !(error is CancellationError) else { return }
            player.showFeedback(.message("暂时无法打开弹幕中的视频","exclamationmark.circle"))
        }
    }
    private var portraitBlocked:Bool { portraitOverlayBusy || basWaiting }
    private var portraitOverlayBusy:Bool {
        introVisit != nil || choosing || showEnhancement || showBulletPreferences || feedbackScope != nil || chromeModal || engagementModal ||
            comments != nil || authorPreview != nil || chapterVisit != nil ||
            sharing != nil || loginAfterShare != nil || player.selectedBullet != nil ||
            library.privacy.locked || library.showLogin || player.inPictureInPicture || player.requestingPicture
    }
    private var portraitLockOwner:PortraitPagerLockPolicy.Owner? {
        guard let slot = currentSlot else { return nil }
        let source = player.source
        // CID-less feed rows gain their real identity after the player resolves the part.
        if ownsSlot(slot),let source,source.bv == slot.bv,
           source.cid > 0,slot.cid == 0 || slot.cid == source.cid {
            return .init(bv:source.bv,cid:source.cid)
        }
        return .init(bv:slot.bv,cid:deck.cid(slot))
    }
    private var portraitLocked:Bool {
        PortraitPagerLockPolicy.locked(lockedPortrait,current:portraitLockOwner,inPip:player.inPictureInPicture)
    }
    private var portraitUserScroll:Bool {
        PortraitPagerLockPolicy.userScroll(blocked:portraitBlocked,manipulating:manipulating,
            scrubbing:scrubbing,locked:portraitLocked)
    }
    private var canLockPortrait:Bool {
        guard acceptsPortrait,portraitUserScroll,player.ready,player.error == nil,!player.inFullScreen,
              library.activeVideo === player,let slot = currentSlot,ownsSlot(slot),
              let source = player.source,source.bv == slot.bv,source.cid > 0 else { return false }
        return portraitLockOwner == PortraitPagerLockPolicy.Owner(bv:source.bv,cid:source.cid)
    }
    private func reconcilePortraitLock() {
        guard let owner = lockedPortrait else { return }
        if let bv = currentSlot?.bv,!bv.isEmpty,owner.bv != bv {
            lockedPortrait = nil
            return
        }
        lockedPortrait = PortraitPagerLockPolicy.retained(owner,current:portraitLockOwner,inPip:player.inPictureInPicture)
    }
    private func revealPortraitLock() {
        guard portraitLocked else { return }
        portraitLockPulse &+= 1
        player.showFeedback(.message("屏幕已锁定","lock.fill"))
    }
    private func unlockPortrait() {
        guard portraitLocked else { return }
        portraitLockHaptic &+= 1
        lockedPortrait = nil
        chromeVisible = true
        player.showFeedback(.message("屏幕已解锁","lock.open.fill"))
    }
    // The lock blocks manual input only. The completion policy may still
    // advance the pager or replay this part without an unlock gesture.
    private var canAdvancePortrait:Bool {
        active && !scrolling && !portraitBlocked && focus == nil && pendingDetail == nil
    }
    private var acceptsPortrait:Bool { canAdvancePortrait && !portraitLocked }
    private var showChrome:Bool {
        !portraitLocked && !player.portraitClean && (chromeVisible || voiceOver || player.error != nil)
    }
    private func resetPortraitInput() {
        horizontal.exit()
        waitingTail = nil
        rejectionPage = nil
        feedbackScope = nil
        chromeModalID = nil
        portraitComposer.leavePage()
        chapterVisit = nil
        hiddenHeatPart = nil
        guard ownsPlayer else { return }
        chromeVisible = true
        manipulating = false
        progressScrub.cancel()
        showEnhancement = false
        showBulletPreferences = false
        comments = nil
        authorPreview = nil
        sharing = nil
        loginAfterShare = nil
        player.portraitClean = false
        player.selectedBullet = nil
        player.dragPreview = nil
        player.releaseSpeed(force:true)
    }
    private func togglePortraitControls() {
        guard acceptsPortrait,!scrubbing,!manipulating else { return }
        if player.portraitClean {
            player.portraitClean = false
            chromeVisible = true
        } else { chromeVisible.toggle() }
    }
    // A sheet can outlive a layout pass (for example when the feed appends
    // a page or iOS opens the document picker). Its player, resolved part
    // and committed slot must still be the same throughout the operation.
    private var boundPage:PortraitPageOwner? {
        guard currentStory,pendingDetail == nil,pager.pendingPresentation == nil,
              !library.showLogin,library.activeVideo === player,
              mainVisit?.ownsProgress(loan:player.portraitLoan,scope:library.historyScope,user:library.account?.id) != false,
              player.portraitPager,!player.inFullScreen,
              !player.inPictureInPicture,!player.requestingPicture,!player.dlna.active,
              !player.player.isExternalPlaybackActive,player.error == nil,let item = player.player.currentItem,
              let slot = currentSlot,ownsSlot(slot),let source = player.source,source.kind == .video,
              !source.bv.isEmpty,slot.bv == source.bv,source.cid > 0,
              slot.aid <= 0 || source.aid <= 0 || slot.aid == source.aid,
              slot.cid <= 0 || slot.cid == source.cid,
              deck.cid(slot).map({ $0 == source.cid }) ?? true else { return nil }
        return PortraitPageOwner(scope:library.historyScope,visit:mainVisit?.id,loan:player.portraitLoan?.id,
            generation:pageGeneration,slot:slot.key,key:source.key,bv:source.bv,
            aid:source.aid,cid:source.cid,captions:player.subtitles.identity,item:ObjectIdentifier(item),pair:player.logPair)
    }
    private var presentedPage:PortraitPageOwner? {
        guard !scrolling,focus == nil,selected == pager.committed else { return nil }
        return boundPage
    }
    // PortraitPageSupplement and PortraitVideoPager. Only the settled, visible
    // page can start or receive player-info or heatmap requests.
    private var supplementOwner:PortraitPageOwner? {
        guard active,let settled,settled.matches(keys,generation:pageGeneration),settled.centered == pager.committed,
              let key = pager.committed,inViewport(key),
              player.ownsVideoEnhancement,!player.awaitingPortraitOutput,player.firstFrame,!player.busy else { return nil }
        return presentedPage
    }
    private func chapterAccess(_ visit:PortraitChapterVisit) -> PortraitProgressPolicy.ChapterAccess {
        let same = active && boundPage == visit.page && (focus == nil || focus?.key == visit.page.slot) &&
            !manipulating && !scrubbing && !portraitLocked && !player.controlsLocked &&
            !player.storySwitching && player.storyPrompt == nil && !player.dlna.busy
        return .init(samePage:same,sameOutput:visit.output == player.outputRevision,
                     original:visit.chapters,current:player.chapters,
                     aligned:supplementOwner == visit.page && player.surfaceSeekable)
    }
    private func openChapterList(_ page:PortraitPageOwner,_ chapters:[Chapter]) {
        guard acceptsPortrait,showChrome,page == supplementOwner,chapters == player.chapters else { return }
        let list = NativeChapterList(chapters,duration:player.surfaceDuration)
        let visit = PortraitChapterVisit(page:page,chapters:chapters,output:player.outputRevision)
        guard !list.rows.isEmpty,chapterAccess(visit) == .ready else { return }
        chapterVisit = visit
    }
    @ViewBuilder private func chapterMenuEntry(_ identifier:String) -> some View {
        if let page = supplementOwner,!player.chapters.isEmpty {
            let list = NativeChapterList(player.chapters,duration:player.surfaceDuration)
            if !list.rows.isEmpty {
                let visit = PortraitChapterVisit(page:page,chapters:player.chapters,output:player.outputRevision)
                Button {
                    guard acceptsPortrait,chapterAccess(visit) == .ready else { return }
                    chapterVisit = visit
                } label: { Label("视频章节 · \(list.rows.count)",systemImage:"list.bullet.rectangle") }
                .disabled(!acceptsPortrait || chapterAccess(visit) != .ready)
                .accessibilityIdentifier(identifier)
            }
        }
    }
    private struct HeatRequest:Equatable,Sendable {
        let page:PortraitPageOwner
        let key:String
        let enabled:Bool
        let durationMS:Int
        let privateMode:Bool
    }
    private var portraitHeatRequest:HeatRequest? {
        guard let page = supplementOwner,!player.heatKey.isEmpty,
              let milliseconds = Int(exactly:(player.duration*1000).rounded()),milliseconds > 0 else { return nil }
        return HeatRequest(page:page,key:player.heatKey,enabled:playerHeat,
                           durationMS:playerHeat ? milliseconds : 0,privateMode:privateMode)
    }
    private var portraitHeatPart:PortraitProgressPolicy.HeatPart? {
        guard let request = portraitHeatRequest,displayedHeat == request else { return nil }
        return .init(bv:request.page.bv,cid:request.page.cid,enabled:request.enabled,
                     samples:player.heat?.points.count ?? 0)
    }
    private var visiblePortraitHeat:ProgressHeat? {
        guard let part = portraitHeatPart,part != hiddenHeatPart else { return nil }
        return player.heat
    }
    // PortraitMoreMenuEntry.CHAPTERS and HEATMAP. Acting on an old menu
    // must not affect a replacement item, even on the same BV and CID.
    @ViewBuilder private func portraitProgressEntries(_ row:Media) -> some View {
        if let page = supplementOwner,page.slot == row.key {
            if let part = portraitHeatPart {
                let visible = hiddenHeatPart != part
                Toggle(isOn:Binding(get:{ hiddenHeatPart != part },set:{ value in
                    guard acceptsPortrait,showChrome,!scrubbing,!manipulating,
                          !player.controlsLocked,!player.dlna.busy,player.storyPrompt == nil,
                          page == supplementOwner,part == portraitHeatPart,
                          visible == (hiddenHeatPart != part),visible != value else { return }
                    hiddenHeatPart = value ? nil : part
                })) {
                    Label("高能进度条",systemImage:"chart.xyaxis.line")
                }
                .accessibilityIdentifier("portrait-more-heat")
                .accessibilityHint("只影响当前分 P 的曲线显示，不更改全局设置。")
            }
        }
    }
    private func updatePortraitHeat(_ request:HeatRequest?) async {
        guard !Task.isCancelled,request == portraitHeatRequest else { return }
        displayedHeat = nil
        guard let request else { return }
        // Recheck the live page on each suspension. The borrowed player can
        // outlive the entire feed, including a complete offscreen round trip.
        await player.loadHeat(request.enabled ? request.key : "",portraitCache:request.privateMode ? nil : heatMemory,portraitOwner:{
            request == portraitHeatRequest
        })
        // The transport's heat may still be the outgoing density curve
        // before this task starts. Publish the matching request only.
        guard !Task.isCancelled,request.enabled,request == portraitHeatRequest,
              let heat = player.heat,heat.points.count > 1 else { return }
        displayedHeat = request
    }
    // Screen drags belong to the gesture recognizer on NativePlayer. The
    // progress overlay only mirrors its target; it must never seek on release.
    private var portraitSwipeTarget:Double? {
        guard manipulating,!scrubbing,acceptsPortrait,!player.portraitClean,
              player.ready,player.surfaceSeekable,!player.controlsLocked,!player.storySwitching,
              player.storyPrompt == nil,player.duration.isFinite,player.duration > 0,
              player.duration < Double(Int.max),let value = player.dragPreview,value.isFinite,
              supplementOwner != nil else { return nil }
        return value
    }
    private var replacingSwipeClock:Bool {
        guard case .message(_,"clock")? = player.feedback else { return false }
        return portraitSwipeTarget != nil
    }
    @ViewBuilder private var portraitProgress:some View {
        if let row = currentSlot,active,comments == nil,authorPreview == nil,!player.portraitClean,!player.inFullScreen {
            let page = supplementOwner
            let swipe = portraitSwipeTarget
            PortraitProgressBar(engine:player,row:row,
                enabled:acceptsPortrait && (!manipulating || swipe != nil),page:page,currentPage:{
                    guard acceptsPortrait,!manipulating || portraitSwipeTarget != nil else { return nil }
                    return supplementOwner
                },heat:visiblePortraitHeat,swipeTarget:swipe,
                interaction:$progressScrub)
                .id(row.key)
        }
    }
    private var episodeTitle:String? {
        if let list = externalList,let key = pager.committed,let index = list.rows.firstIndex(where:{ $0.key == key }) {
            return (shuffled ? "随机 · " : "") + "\(list.title) · \(index+1)/\(list.rows.count)"
        }
        guard let value = series,value.available else { return nil }
        return value.episodes.isEmpty ? "选集 · \(value.parts.count) P" : "选集 · " + value.season.title.or("合集")
    }
    private func portraitWatchSample(_ row:Media) -> NextWatchPolicy.Sample {
        let key = player.source?.key ?? row.key
        // The separate countdown style falls back to a corner hint on a
        // portrait page. It does not enable automatic recommendation play.
        let visit = NextWatchPolicy.Visit(token:player.subtitles.identity,key:key,style:1)
        let seconds = VideoUpNext.seconds(position:player.clock,duration:player.duration,style:1)
        let mode = CompletionChoice(rawValue:completion) ?? .automatic
        guard (watchStyle == 1 || watchStyle == 2),seconds != nil,mode != .repeatOne,
              acceptsPortrait,!trackingPage,!scrubbing,!manipulating,!player.portraitClean,
              player.ready,player.playing,!player.buffering,!player.heldRate.locked,!player.captionSeekPending,
              player.countdown == nil,!player.afterCurrent,player.feedback == nil,player.weakOffer == nil,
              player.qualityFailure == nil,player.playbackIssues.signal == nil,player.audioContinueAction == nil,
              player.player.timeControlStatus == .playing,supplementOwner?.slot == row.key,
              let source = player.source else {
            return .init(visit:visit,seconds:seconds,eligible:false,offer:nil)
        }
        let target = deck.hint(at:row,source:source,series:series,mode:mode,list:externalList)
        return .init(visit:visit,seconds:seconds,eligible:true,
                     offer:target.map { .init(visit:visit,mode:mode,target:$0) })
    }
    private func playPortraitHint(_ offer:NextWatchPolicy.Offer,at row:Media) {
        let sample = portraitWatchSample(row)
        guard watchHint.visible(sample) == offer,
              VideoUpNext.seconds(position:player.player.currentTime().seconds,duration:player.duration,style:1) != nil else { return }
        let target = offer.target.item
        if externalList != nil {
            selectPlaylistRow(target,from:row.key)
        } else if let current = series,deck.includesSeason(current,at:row) {
            navigate(target,series:current,completed:true)
        } else if pager.handoff(from:row.key,to:target.key,keys:keys,completed:false) {
            focus = Focus(key:target.key,manual:true)
        }
        if focus != nil { watchHint.close(offer) }
    }
    @ViewBuilder private func portraitWatchCard(_ row:Media) -> some View {
        let sample = portraitWatchSample(row)
        Group {
            if let offer = watchHint.visible(sample),let left = sample.seconds {
                let item = offer.target.item
                HStack(spacing:0) {
                    Button { playPortraitHint(offer,at:row) } label: {
                        HStack(spacing:8) {
                            if !item.cover.isEmpty {
                                Cover(item.cover).frame(width:50,height:34).clipShape(.rect(cornerRadius:6))
                            }
                            VStack(alignment:.leading,spacing:2) {
                                Text("\(offer.target.kind.label) · 剩 \(left) 秒")
                                    .font(.caption2.bold()).monospacedDigit().foregroundStyle(.white.opacity(0.85))
                                Text(item.title.trimmed.or("下一条")).font(.caption.bold())
                            }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                        }.padding(.leading,10).frame(minHeight:46).contentShape(Rectangle())
                    }.accessibilityIdentifier("portrait-next-watch-play")
                    Button { watchHint.close(offer) } label: {
                        Image(systemName:"xmark").font(.caption.bold()).frame(width:46,height:46)
                    }.accessibilityLabel("关闭片尾提示").accessibilityIdentifier("portrait-next-watch-close")
                }
                .frame(maxWidth:280)
                .foregroundStyle(.white)
                .background(.black.opacity(0.82),in:.rect(cornerRadius:12))
                .frame(maxWidth:.infinity,alignment:.trailing)
            } else { Color.clear.frame(height:0).allowsHitTesting(false) }
        }
        .onChange(of:sample,initial:true) { _,next in
            guard pager.committed == row.key,next.visit.token == player.subtitles.identity else { return }
            watchHint.observe(next)
        }
    }
    @ViewBuilder private func portraitStatus(_ row:Media) -> some View {
        VStack(spacing:8) {
            portraitWatchCard(row)
            if let list = externalList,showChrome,!manipulating,!scrubbing,list.rows.count > 1 {
                let wrap = completion == CompletionChoice.loop.rawValue
                let action = playlistAction
                let previous = list.adjacent(from:row.key,next:false,wrap:wrap)
                let next = list.adjacent(from:row.key,next:true,wrap:wrap)
                HStack(spacing:12) {
                    Button {
                        guard let action,action == playlistAction,let previous,
                              menuNeighbor(row.key,next:false) == previous else { return }
                        selectPlaylistRow(previous,from:row.key,previous:true)
                    } label: { Label("上一条",systemImage:"backward.end.fill").frame(minHeight:44) }
                    .disabled(previous == nil || action == nil).accessibilityIdentifier("portrait-queue-previous")
                    Divider().frame(height:16)
                    Button {
                        guard let action,action == playlistAction,let next,
                              menuNeighbor(row.key,next:true) == next else { return }
                        selectPlaylistRow(next,from:row.key)
                    } label: { Label("下一条",systemImage:"forward.end.fill").frame(minHeight:44) }
                    .disabled(next == nil || action == nil).accessibilityIdentifier("portrait-queue-next")
                }.padding(.horizontal,16).background(.black.opacity(0.55),in:Capsule())
            }
            if let error = player.error {
                if let hold = player.loadHold {
                    TimelineView(.periodic(from:.now,by:1)) { _ in
                        Text(hold.message(ProcessInfo.processInfo.systemUptime)).font(.caption).lineLimit(3)
                    }
                } else { Text(error).font(.caption).lineLimit(3) }
                PlaybackRecoveryCopy(engine:player).font(.caption).disabled(!acceptsPortrait)
                HStack {
                    if player.canRetryPlayback { Button(player.retryLabel) { if acceptsPortrait { player.retry() } } }
                    if player.loadIssue != nil,let link = player.source?.link {
                        Link("官方页面",destination:link).disabled(!acceptsPortrait)
                    }
                    if player.canTryMP4 { Button("兼容播放") { if acceptsPortrait { player.switchToMP4() } } }
                    if player.compatible { Button("恢复原线路") { if acceptsPortrait { player.returnFromMP4() } } }
                }.buttonStyle(.bordered)
            }
            if let message = feed.message ?? (hiddenBatch ? "本批推荐均已隐藏" : nil) {
                Button { request = UUID() } label: {
                    Label(message + " · 重新加载",systemImage:"arrow.clockwise").font(.caption).lineLimit(2)
                }.disabled(feed.busy)
            } else if feed.busy && showChrome { ProgressView().tint(.white) }
            if player.heldRate.locked {
                Button {
                    guard pager.committed == row.key else { return }
                    player.releaseSpeed(force:true)
                    player.showFeedback(nil)
                } label: {
                    Label(String(format:"%.2g× · 解除锁速",Double(player.rate)),systemImage:"lock.open.fill")
                        .padding(.horizontal,14).frame(minHeight:44).background(.black.opacity(0.62),in:Capsule())
                }.accessibilityIdentifier("portrait-unlock-rate")
            }
            if showChrome,!manipulating,PlayerZoom.zoomed(player.zoomScale) {
                Button {
                    guard pager.committed == row.key else { return }
                    player.resetZoom(animated:true)
                } label: {
                    Label(zoomBadge ? String(format:"%.2f× · 还原",player.zoomScale) : "还原画面",
                          systemImage:"arrow.down.right.and.arrow.up.left")
                        .padding(.horizontal,14).frame(minHeight:44).background(.black.opacity(0.62),in:Capsule())
                }.accessibilityIdentifier("portrait-reset-zoom")
            }
        }
        .font(.subheadline.weight(.medium)).foregroundStyle(.white)
        .padding(.horizontal,12).padding(.top,12)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .allowsHitTesting(acceptsPortrait && !scrubbing && !manipulating)
        .opacity(portraitLocked ? 0 : 1)
    }
    private func menuNeighbor(_ slot:String,next:Bool) -> Media? {
        if let list = externalList {
            return list.adjacent(from:slot,next:next,wrap:completion == CompletionChoice.loop.rawValue)
        }
        guard let current = series,current.available else { return nil }
        let rows = current.neighbors(includeSeason:true,reverse:library.descending(current.season.collectionID))
        return next ? rows.after.first : rows.before.last
    }
    private func menuStep(_ page:PortraitPageOwner,next:Bool) -> (() -> Void)? {
        guard let row = menuNeighbor(page.slot,next:next) else { return nil }
        return {
            guard acceptsPortrait,!scrubbing,!manipulating,showChrome,page == supplementOwner,
                  menuNeighbor(page.slot,next:next)?.key == row.key else { return }
            if externalList != nil { selectPlaylistRow(row,from:page.slot,previous:!next) }
            else if let current = series,current.includes(row) { navigate(row,series:current,completed:false) }
        }
    }
    @discardableResult private func advanceRejected(_ page:PortraitPageOwner) -> Bool {
        let currentKeys = keys
        guard acceptsPortrait,!scrubbing,!manipulating,!trackingPage,showChrome,!privateMode,
              presentedPage == page,localFeedback.dislikedBvids.contains(page.bv),
              let index = currentKeys.firstIndex(of:page.slot),currentKeys.indices.contains(index+1),
              pager.handoff(from:page.slot,to:currentKeys[index+1],keys:currentKeys,completed:false) else { return false }
        focus = Focus(key:currentKeys[index+1],manual:true,animateAdvance:true)
        return true
    }
    private func rejectPortrait(_ page:PortraitPageOwner,marked:Bool) {
        guard acceptsPortrait,!privateMode,!scrubbing,!manipulating,!trackingPage,showChrome,
              page == supplementOwner,let source = progressSource,source.key == page.key,
              source.bv == page.bv,!source.bv.trimmed.isEmpty,source.episode == 0 else { return }
        var feedback = ShortMenuPolicy.read(page.scope)
        guard feedback.dislikedBvids.contains(page.bv) == marked else {
            localFeedback = feedback
            return
        }
        if marked { feedback.restore(page.bv) }
        else {
            var item = source
            if let row = currentSlot {
                if item.mid <= 0 { item.mid = row.mid }
                if item.name.trimmed.isEmpty { item.name = row.name }
                if item.title.trimmed.isEmpty { item.title = row.title }
            }
            feedback.mark(item)
        }
        guard feedback.write(page.scope,current:library.historyScope,user:library.account?.id) else { return }
        localFeedback = feedback
        rejectionPage = nil
        player.showFeedback(.message(marked ? "已取消不感兴趣" : "已标记不感兴趣","eye.slash"))
        guard !marked,!advanceRejected(page),externalList == nil,keys.last == page.slot,
              !feed.exhausted,feed.message == nil else { return }
        rejectionPage = page
        if request == nil { request = UUID() }
    }
    @ViewBuilder private var exitHorizontal:some View {
        if let ticket = horizontal.request,showChrome,!portraitBlocked,!manipulating,!scrubbing {
            Button {
                guard horizontal.request == ticket,acceptsPortrait,!manipulating,!scrubbing else { return }
                horizontal.exit()
            } label: {
                Image(systemName:"arrow.down.right.and.arrow.up.left")
                    .font(.headline).foregroundStyle(.white).frame(width:44,height:44)
                    .background(.black.opacity(0.55),in:Circle())
            }
            .buttonStyle(.plain).padding(8)
            .keyboardShortcut(.escape,modifiers:[])
            .accessibilityLabel("退出横屏")
            .accessibilityIdentifier("portrait-exit-landscape")
        }
    }
    private func shortMenuActions(_ row:Media) -> PortraitShortMenuActions {
        var links = PortraitShortMenuActions()
        links.horizontal = horizontal.expanded
        guard let page = supplementOwner,page.slot == row.key else { return links }
        let owner = portraitLockOwner
        let marked = localFeedback.dislikedBvids.contains(page.bv)
        let ticket = horizontal.request
        links.landscape = {
            guard acceptsPortrait,!trackingPage,!manipulating,!scrubbing,showChrome,
                  page == supplementOwner,ticket == horizontal.request else { return }
            player.releaseSpeed(force:true)
            player.invalidateBulletTouch()
            if ticket != nil { horizontal.exit() } else { horizontal.enter(page) }
        }
        if canLockPortrait { links.lock = { if page == supplementOwner { lockPortrait(owner) } } }
        if !voiceOver { links.clean = { if page == supplementOwner { toggleClean() } } }
        if !privateMode,!player.offline,player.source?.episode == 0 {
            links.rejected = marked
            links.reject = { rejectPortrait(page,marked:marked) }
        }
        if player.source?.episodeHidesBullets != true {
            links.style = {
                guard acceptsPortrait,!manipulating,!scrubbing,page == supplementOwner else { return }
                showBulletPreferences = true
            }
        }
        links.previous = menuStep(page,next:false)
        links.next = menuStep(page,next:true)
        links.heat = portraitHeatPart != nil
        return links
    }
    private func portraitButtons(_ row:Media) -> some View {
        let generation = pageGeneration
        let eligible = acceptsPortrait && !scrubbing && !manipulating && pager.pendingPresentation == nil &&
            selected == row.key && pager.committed == row.key
        let visible = showChrome && !scrubbing && !manipulating && comments == nil && authorPreview == nil
        return PortraitEngagement(engine:player,item:row,enabled:eligible && visible,
            modal:$engagementModal,comment:{
                guard acceptsPortrait,pager.committed == row.key,ownsSlot(row),
                      let item = player.source else { return }
                comments = PortraitCommentVisit(item,scope:library.historyScope)
            },share:{
                guard acceptsPortrait,pager.committed == row.key,ownsSlot(row),
                      let item = player.source else { return }
                sharing = PortraitShareVisit(source:item,engine:player,scope:library.historyScope,slot:row.key)
            }) { follow,dislike,engagementSettings in
            PortraitChrome(engine:player,item:row,visible:$chromeVisible,modalID:$chromeModalID,
                portraitComposer:$portraitComposer,
                enabled:eligible,supplement:{ supplementOwner },presentedPage:{ presentedPage },openChapters:openChapterList,
                menuActions:shortMenuActions(row),
                episodeLabel:episodeTitle,playbackValue:playbackValue(row),toggle:{
                    guard generation == pageGeneration,acceptsPortrait,!scrubbing,!manipulating,
                          pager.pendingPresentation == nil,selected == row.key,pager.committed == row.key else { return }
                    if !ownsSlot(row) { activate(explicit:true,playButton:true) }
                    else { togglePortraitPlayback() }
                },episodes:{
                    guard acceptsPortrait,pager.committed == row.key,
                          externalList != nil || series?.available == true else { return }
                    let action = playlistAction
                    guard externalList == nil || action != nil else { return }
                    pickerAction = action
                    choice = nil
                    choosing = true
                },introduction:{
                    guard acceptsPortrait,pager.committed == row.key,ownsSlot(row),
                          let visit = PortraitDetailVisit(slot:row.key,engine:player,scope:library.historyScope,
                              series:series,feed:externalList?.rows ?? recommendations.rows),visit.matches(player,library:library) else { return }
                    introRoute = nil
                    introVisit = visit
                    showIntroduction = true
                },details:{
                    if acceptsPortrait,pager.committed == row.key { open(row) }
                },enhance:{
                    guard acceptsPortrait,pager.committed == row.key,player.ownsVideoEnhancement else { return }
                    showEnhancement = true
                },previewAuthor:{
                    guard acceptsPortrait,pager.committed == row.key,ownsSlot(row),
                          let preview = UPPreviewVisit(engine:player,slot:row.key,rows:deck.rows,scope:library.historyScope),
                          preview.valid(player,library:library) else { return }
                    authorPreview = preview
                },follow:follow,dislike:dislike,engagementSettings:engagementSettings,
                  progressEntries:portraitProgressEntries(row))
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
    }
    private func finishShare() {
        guard let request = loginAfterShare else { return }
        loginAfterShare = nil
        guard active,!scrolling,library.account == nil,pager.committed == request.slot,
              request.matches(engine:player,library:library) else { return }
        library.showLogin = true
    }
    private var keyboardOwner:PortraitPageOwner? {
        guard acceptsPortrait,!trackingPage,!voiceOver,!scrubbing,!manipulating,
              !player.controlsLocked,!player.heldRate.pressing,!player.storySwitching,
              player.storyPrompt == nil,!player.captionSeekPending,player.dragPreview == nil else { return nil }
        return supplementOwner
    }
    private func togglePortraitPlayback() {
        player.toggle()
        guard let slot = currentSlot,ownsSlot(slot),let source = player.source,
              scope == library.historyScope,library.activeVideo === player else { return }
        mainVisit?.pendingIntent(slot:slot.key,source:source,play:player.relatedPlaybackIntent,
                                 pause:player.portraitRemotePause,manual:true)
    }
    private func portraitKey(_ command:PortraitSwitchPolicy.Key,page:PortraitPageOwner) {
        guard page == keyboardOwner else { return }
        if command == .toggle { togglePortraitPlayback(); return }
        let list = keys
        guard let key = command.destination(from:page.slot,keys:list,layout:settled,generation:pageGeneration),
              pager.handoff(from:page.slot,to:key,keys:list,completed:false) else { return }
        // Like a manual swipe, reload only on landing. A paused page keeps
        // its exact cursor and intent when the user returns with Page Up.
        focus = Focus(key:key,previous:command == .previous)
    }
    private var recenter:PortraitSwitchPolicy.Recenter? {
        // A chapter sheet prevents user paging but must allow restoration
        // of its own underlying page after an iPad resize or rotation.
        let aligning = chapterVisit.map { chapterAccess($0) == .aligning } ?? false
        guard active,pendingDetail == nil,!player.inFullScreen,!player.requestingPicture,!player.inPictureInPicture,
              !portraitBlocked || aligning,!manipulating,!scrubbing,focus == nil else { return nil }
        return .init(layout:settled,keys:keys,generation:pageGeneration,owner:pager.committed,
                     pending:pager.pendingPresentation,busy:scrolling || trackingPage)
    }
    private func recoverPage(_ ticket:PortraitSwitchPolicy.Recenter?) async {
        guard let ticket,lastRecenter != ticket else { return }
        // UIKit may deliver idle with a fractional offset during rotation.
        // Give the final geometry a chance to arrive before restoring the
        // owner. A subsequent touch, navigation or resize revokes this job.
        do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
        guard !Task.isCancelled,let current = recenter,current == ticket,lastRecenter != ticket else { return }
        lastRecenter = ticket
        swipeStart = nil
        window = nil
        focus = Focus(key:ticket.key)
    }
    private var portraitPages:some View {
        let request = portraitHeatRequest
        let repair = recenter
        return ScrollViewReader { reader in
            scrollingPages.task(id:focus?.id) { await align(reader) }
        }
        .background {
            PortraitKeyboard(page:keyboardOwner) { key,owner in portraitKey(key,page:owner) }
        }
        .task(id:repair) { await recoverPage(repair) }
        .task(id:request) { await updatePortraitHeat(request) }
        .onChange(of:playerHeat) { hiddenHeatPart = nil }
        .accessibilityHidden(portraitLocked)
        .overlay {
            if portraitLocked {
                PortraitUnlockLayer(pulse:portraitLockPulse,
                    persistent:voiceOver || !player.surfacePlaying || player.surfaceBuffering || player.error != nil,
                    reveal:revealPortraitLock,unlock:unlockPortrait)
            } else { portraitProgress }
        }
        .sensoryFeedback(.impact(weight:.light),trigger:portraitLockHaptic)
        .onChange(of:portraitLockOwner) { reconcilePortraitLock() }
        .onChange(of:currentSlot?.bv) { reconcilePortraitLock() }
        .onChange(of:player.inPictureInPicture) { reconcilePortraitLock() }
        .modifier(PortraitComments(engine:player,visit:$comments))
        .modifier(UPPreviewHost(engine:player,visit:$authorPreview,choose:chooseFromPreview))
        .sheet(item:$sharing,onDismiss:finishShare) { visit in
            PortraitSharePanel(visit:visit,engine:player,requestLogin:{
                guard active,sharing?.id == visit.id,library.account == nil,pager.committed == visit.slot,
                      visit.matches(engine:player,library:library) else { return }
                loginAfterShare = visit
                sharing = nil
            },valid:{
                sharing?.id == visit.id && pager.committed == visit.slot && visible && detail == nil &&
                    shownDetail == nil && pendingDetail == nil && scope == library.historyScope && !scrolling
            })
        }
        .onChange(of:player.source?.key) {
            if let part = hiddenHeatPart,let source = player.source,
               source.bv != part.bv || source.cid != part.cid { hiddenHeatPart = nil }
            if let sharing,sharing.draft.key != player.source?.key { self.sharing = nil; loginAfterShare = nil }
        }
    }
    private func inViewport(_ key:String) -> Bool {
        if let visiblePages,visiblePages.generation == pageGeneration {
            return visiblePages.contains(key,generation:pageGeneration)
        }
        // A filter reset can keep exactly the same visible IDs, in which
        // case SwiftUI need not send another visibility callback.
        return !scrolling && settled?.generation == pageGeneration && settled?.centered == key
    }
    private func overlayState(for row:Media) -> PortraitProgressPolicy.Overlay {
        let obstructed = choosing || showEnhancement || showBulletPreferences || chromeModal ||
            engagementModal || authorPreview != nil || chapterVisit != nil || sharing != nil ||
            loginAfterShare != nil || player.selectedBullet != nil || basWaiting
        let matching = pager.committed == row.key && progressSource != nil &&
            library.activeVideo === player && !player.awaitingPortraitOutput && player.firstFrame &&
            player.error == nil && !player.inPictureInPicture && !player.requestingPicture
        return .init(active:active && pendingDetail == nil && !library.showLogin,
            visible:inViewport(row.key),ready:matching,chrome:showChrome,
            detail:introVisit != nil || showIntroduction,other:obstructed,comments:comments != nil)
    }
    private func page(_ row:Media,current:Bool) -> some View {
        ZStack(alignment:.bottomLeading) {
            Color.black
            if current {
                let overlay = overlayState(for:row)
                NativePlayer(engine:player,landscape:horizontal.expanded,custom:true,bulletHost:overlay.host,
                    basInput:!overlay.host.covered && !basWaiting && basOrigin != nil,
                    portraitInput:acceptsPortrait && !scrubbing && ownsSlot(row) && !overlay.host.covered,
                    portraitControls:overlay.controls,portraitClean:player.portraitClean,portraitComments:overlay.compactComments,
                    portraitManipulating:{ inUse in
                        guard pager.committed == row.key else { return }
                        manipulating = inUse
                    },askBas:askBas)
            }
            if !current || !player.firstFrame || player.awaitingPortraitOutput || !ownsSlot(row) {
                Cover(row.cover).allowsHitTesting(false)
            }
            if current && (player.busy || player.buffering || player.waitingForFrame) {
                PlayerLoadingIndicator(engine:player,label:player.seekWaiting ? "正在定位播放位置" : (player.buffering ? "缓冲中" : "加载中"))
                    .frame(maxWidth:.infinity,maxHeight:.infinity).allowsHitTesting(false)
            }
            if current {
                if acceptsPortrait,!scrubbing,ownsSlot(row) {
                    if let prompt = player.audioContinueAction,!manipulating,!player.portraitClean,
                       !chromeModal,!engagementModal,comments == nil,authorPreview == nil,
                       player.qualityFailure == nil,player.playbackIssues.signal == nil {
                        AudioContinuePrompt(engine:player,action:prompt)
                            .padding(.horizontal,10).padding(.top,68)
                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                    } else { WeakPlaybackBanner(engine:player) }
                }
                portraitButtons(row)
                if comments == nil,authorPreview == nil {
                    portraitStatus(row)
                    if !chromeModal,!engagementModal,!scrubbing,ownsSlot(row) {
                        PlaybackIssueNotice(engine:player)
                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top).padding(.top,68)
                    }
                }
                if !replacingSwipeClock {
                    PlayerFeedbackLayer(engine:player).frame(maxWidth:.infinity,maxHeight:.infinity)
                        .allowsHitTesting(false)
                }
                if !player.inFullScreen,!chromeModal,!engagementModal,!scrubbing,ownsSlot(row) {
                    SpeedGuideLayer(engine:player)
                }
            } else {
                VStack(alignment:.leading,spacing:6) {
                    if !row.name.isEmpty { Text(row.name).font(.headline).lineLimit(1) }
                    Text(row.title).lineLimit(2)
                }.padding().padding(.bottom,72).foregroundStyle(.white).allowsHitTesting(false)
            }
        }
    }
    private func playbackValue(_ row:Media) -> String {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--story-check") {
            _ = sampleRevision
            let index = (deck.rows.firstIndex(where:{ $0.key == row.key }) ?? -1) + 1
            let seconds = player.player.currentTime().seconds
            let ms = seconds.isFinite ? Int(seconds * 1000) : -1
            let state = ownsSlot(row) ? player.portraitSampleState : "stale"
            return "row=\(index) load=\(loads) phase=\(scrolling || !active ? "busy" : "idle") state=\(state) pos=\(ms) drags=\(drags)"
        }
        #endif
        return "\(Int(player.clock)) 秒"
    }
    private func finishInDetail(author:Media? = nil,bas:(item:Media,seconds:Int)? = nil,linked:Media? = nil) {
        guard !portraitLocked,let mainVisit,!mainVisit.finished,let finishMainVisit else { return }
        captureForDetail()
        mainVisit.finish(author:author,bas:bas,linked:linked,departure:player.portraitDeparture(in:library))
        leave()
        finishMainVisit()
    }
    private var awaitingPortraitStart:Bool {
        player.ready ? !player.firstFrame && player.player.timeControlStatus != .playing : player.busy
    }
    private func captureForDetail(suspending:Bool = false) {
        guard let mainVisit,mainVisit.ownsProgress(loan:player.portraitLoan,scope:library.historyScope,user:library.account?.id),
              scope == mainVisit.scope,ownsPlayer,player.portraitPager,
              suspending || phase == .active,!library.privacy.locked,library.activeVideo === player,
              let slot = currentSlot,ownsSlot(slot),let source = player.source else { return }
        let intent = portraitIntent(for:slot.key,consuming:false)
        mainVisit.pendingIntent(slot:slot.key,source:source,play:intent,pause:player.portraitRemotePause)
        guard player.error == nil else { return }
        if awaitingPortraitStart {
            guard deck.acceptsLoading(source,slot:slot) else { return }
            mainVisit.observeLoading(source,position:player.portraitTransferTime,play:intent)
            return
        }
        guard player.ready,deck.accepts(source,slot:slot) else { return }
        mainVisit.observe(source,position:player.portraitTransferTime,play:intent,final:true,firstFrame:player.firstFrame,
                          outputPlaying:player.player.timeControlStatus == .playing)
    }
    private var canRefreshTail:Bool {
        refreshTail && externalList == nil && fixture == nil && acceptsPortrait && !trackingPage &&
            !scrubbing && !manipulating && pager.pendingPresentation == nil &&
            scope == library.historyScope && selected == pager.committed
    }
    private func changeRecommendations(privacy:Bool = false) {
        guard externalList == nil,fixture == nil else { return }
        waitingTail = nil
        refreshTail = true
        forgetContinuation = forgetContinuation || privacy
        if canRefreshTail { replaceTail() }
    }
    private func replaceTail() {
        guard canRefreshTail,let scope else { return }
        guard let current = pager.committed else { prepare(); return }
        guard let kept = deck.retainHistory(at:current,pager:pager) else { return }
        // Reuse the visible player, its pending pause, the swipe-back
        // snapshots and the original loan. Only the unseen request changes.
        refreshTail = false
        feed.retain(scope:scope,videos:kept,mode:feedMode,vertical:onlyVertical,ratio:ratio,
                    privacyChanged:forgetContinuation)
        forgetContinuation = false
        recommendations.retain(kept,received:feed.rows.count)
        deck.append(recommendations.rows)
        hiddenBatch = false
        rejectionPage = nil
        window = nil
        swipeStart = nil
        lastRecenter = nil
        watchHint = NextWatchPolicy()
        enrich()
        request = UUID()
    }
    private func prepare() {
        if let mainVisit {
            guard !mainVisit.finished,mainVisit.scope == library.historyScope,ownsPlayer else {
                guard !mainVisit.finished else { return }
                mainVisit.finish()
                if borrowed { player.discardPortrait(mainVisit) } else { player.stop() }
                finishMainVisit?()
                return
            }
            // A feed filter change re-seeds the selected video, not the entry route.
            captureForDetail()
        }
        lockedPortrait = nil
        // Preserve both real playback tracks, even if a feed preference
        // re-seeds the same committed slot during this presentation.
        if !borrowed { player.stop() }
        player.portraitPager = true
        portraitComposer = .init()
        resetPortraitInput()
        request = nil
        refreshTail = false
        forgetContinuation = false
        feedMode = .automatic
        pager = PortraitSwitchPolicy()
        pageGeneration &+= 1
        visiblePages = nil
        heatMemory = PortraitHeatMemory.Store()
        settled = nil
        swipeStart = nil
        trackingPage = false
        lastRecenter = nil
        deck = PortraitDeck()
        recommendations = .init()
        localFeedback = .init()
        hiddenBatch = false
        watchHint = NextWatchPolicy()
        focus = nil
        choosing = false
        choice = nil
        pickerAction = nil
        returnedKey = nil
        detailDeparture = nil
        detailSeries = nil
        selected = nil
        scrolling = false
        guard library.ready,visible else {
            scope = nil
            feed.stop(scope:library.historyScope)
            return
        }
        scope = library.historyScope
        localFeedback = ShortMenuPolicy.read(library.historyScope)
        let initial = mainVisit?.snapshot
        if let list = externalList,let initial {
            // Preserve order on both sides of the current entry, including
            // multiple CIDs of one BV. Never initialize the story cache here.
            guard let row = list.slot(for:initial.item) else { finishInDetail(); return }
            if !borrowed {
                player.playlist = list.original
                player.watchLater = list.watchLater
            }
            deck.install(list)
            deck.confirm(initial.item,slot:row)
            guard let key = pager.seed(keys:keys,at:row.key) else { finishInDetail(); return }
            if let seconds = initial.seconds { pager.remember(key:key,position:seconds,play:initial.play) }
            selected = key
            activate()
            if key != keys.first {
                pager.alignEntry(key)
                if active { focus = Focus(key:key) }
            }
            return
        }
        feed.start(scope:library.historyScope,seed:initial?.item ?? seed,onlyVertical:onlyVertical,minRatio:ratio,fixture:fixture)
        recommendations.append(feed.rows,feedback:localFeedback,seed:(initial?.item ?? seed)?.key)
        deck.append(recommendations.rows)
        if let first = pager.seed(keys:keys) {
            if let initial,initial.item.key == first,let seconds = initial.seconds {
                pager.remember(key:first,position:seconds,play:initial.play)
            }
            selected = first
            activate()
        } else { request = UUID() }
    }
    private func activate(explicit:Bool = false,previous:Bool = false,playButton:Bool = false) {
        guard active,pendingDetail == nil,pager.pendingPresentation == nil,!scrolling,focus == nil,let key = pager.committed,
              let index = deck.rows.firstIndex(where:{ $0.key == key }) else { return }
        let row = deck.rows[index]
        if ownsSlot(row) {
            if let resume = pager.resume(key:key,pause:player.portraitRemotePause) {
                player.restorePortraitPlayback(allowed:resume && library.activeVideo === player)
            }
        } else {
            guard explicit || (library.mini == nil && library.pictureOwner == nil) else { return }
            let start = PortraitSwitchPolicy.PageStart(saved:pager.restore(key:key),selected:explicit,
                                                       external:externalList != nil,playButton:playButton)
            let part = deck.cid(row)
            var shouldPlay = start.play
            if !explicit,let gate = detailDeparture {
                let auto = UserDefaults.standard.object(forKey:"autoplay") as? Bool ?? true
                switch player.portraitArrival(gate,in:library,play:shouldPlay ?? auto) {
                case .yieldToOwner: return
                case .preparePaused: shouldPlay = false
                case .resume: shouldPlay = true
                }
            }
            detailDeparture = nil
            let cursor = PortraitMainPlayerSyncPolicy.Cursor(row,part:part,seconds:start.seconds,
                                                             scope:library.historyScope)
            player.start(row,library:library,jump:cursor == nil ? 0 : nil,part:part,
                         continuing:externalList != nil && player.original != nil,forcedPlay:shouldPlay,
                         portraitCursor:cursor)
            if let mainVisit,mainVisit.scope == library.historyScope {
                mainVisit.select(row,part:part,position:start.seconds,play:player.relatedPlaybackIntent,
                                 previous:previous,pause:player.portraitRemotePause)
            }
            #if DEBUG && targetEnvironment(simulator)
            loads += 1
            #endif
            if externalList == nil { feed.visit(row.id) }
        }
        publishPortraitCommands()
        if externalList == nil,deck.rows.count-index-1 <= (onlyVertical ? 4 : 1),!feed.exhausted,!feed.busy,
           feed.message == nil,request == nil { request = UUID() }
    }
    private func settle(_ geometry:PagePosition,recenter:Bool = true) {
        guard active,pendingDetail == nil,!scrolling,!trackingPage,geometry.matches(keys,generation:pageGeneration),
              !player.inPictureInPicture,!player.requestingPicture else { return }
        let old = pager.committed
        let target = focus
        let destination = target?.key ?? pager.pendingPresentation
        let action = swipeStart?.landing(geometry,keys:keys,owner:old,target:destination,scrolling:scrolling)
            ?? geometry.landing(from:nil,owner:old,target:destination,scrolling:scrolling)
        switch action {
        case .wait:return
        case .restore:
            swipeStart = nil
            if recenter,let old,keys.contains(old) { focus = Focus(key:old) }
            return
        case .commit:
            swipeStart = nil
            lastRecenter = nil
            if target != nil { focus = nil }
        }
        if externalList != nil,geometry.centered != old {
            // Commit the outgoing queue entry while it still owns the
            // player. If the user leaves before the next first frame, the
            // detail needs this final fractional position and pause intent.
            captureForDetail()
        }
        if let key = pager.settle(candidate:target?.key ?? selected,keys:keys,scrolling:scrolling,
                                  offset:geometry.offset,height:geometry.pageHeight) {
            if let old { remember(old) }
            if selected != key { selected = key }
        } else if let key = geometry.centered,key == pager.committed,selected != key {
            // A reversal or interrupted fling can leave ScrollPosition
            // pointing to a neighbour even after returning to this page.
            selected = key
        }
        guard pager.pendingPresentation == nil,selected == pager.committed else { return }
        activate(explicit:target?.manual == true,previous:target?.previous == true)
        enrich()
    }
    private func portraitIntent(for key:String,consuming:Bool) -> Bool {
        let suspended = consuming ? pager.resume(key:key,pause:player.portraitRemotePause) :
            pager.suspendedIntent(key:key,pause:player.portraitRemotePause)
        if let suspended { return player.relatedPlaybackIntent || (suspended && player.portraitSuspendedIntent) }
        return player.portraitSuspendedIntent || player.relatedPlaybackIntent
    }
    private func remember(_ key:String) {
        guard ownsPlayer,player.portraitPager,library.activeVideo === player,scope == library.historyScope,
              !library.privacy.locked,player.error == nil,let current = player.source,
              let slot = deck.rows.first(where:{ $0.key == key }),ownsSlot(slot) else { return }
        if awaitingPortraitStart {
            guard deck.acceptsLoading(current,slot:slot) else { return }
            deck.confirm(current,slot:slot)
            let play = portraitIntent(for:key,consuming:true)
            let position = current.cid > 0 ? player.portraitTransferTime : 0
            pager.rememberLoading(key:key,position:position,play:play)
            return
        }
        guard player.ready,deck.accepts(current,slot:slot) else { return }
        deck.confirm(current,slot:slot)
        let play = portraitIntent(for:key,consuming:true)
        pager.remember(key:key,position:player.portraitTransferTime,play:play,firstFrame:player.firstFrame)
    }
    private func suspend() {
        waitingTail = nil
        guard ownsPlayer,!borrowed || mainVisit?.finished == false else { return }
        let interrupted = scrolling || swipeStart != nil || trackingPage
        swipeStart = nil
        trackingPage = false
        lastRecenter = nil
        // Capture before the system pause, including a manual pause while
        // the target is still fetching metadata or preparing its first frame.
        captureForDetail(suspending:true)
        player.stopPortraitWindow()
        window = nil
        manipulating = false
        progressScrub.cancel()
        player.releaseSpeed(force:true)
        player.dragPreview = nil
        cancelFocus()
        if interrupted {
            // UIKit may not deliver the idle event after scene suspension.
            // Align to whichever page still owns playback on foregrounding.
            scrolling = false
            settled = nil
            if pager.pendingPresentation == nil { selected = pager.committed }
        }
        guard visible,!player.inPictureInPicture,!player.requestingPicture,
              let key = pager.committed,owns(key) else { return }
        if keepsPortraitAudio {
            // Do not record an automatic resume. A lock-screen pause while
            // the app is away must still be a pause when this scene returns.
            if phase == .background { player.flushPortraitHistory() }
            return
        }
        let intended = player.suspendPortraitPlayback()
        pager.suspend(key:key,play:intended,pause:player.portraitRemotePause)
    }
    private func leave() {
        horizontal.exit()
        waitingTail = nil
        // finishInDetail and onDisappear may both arrive, including after
        // ownership has returned to the detail or a new presentation began.
        guard !borrowed || (visible && ownsPlayer) else { return }
        captureForDetail()
        player.stopPortraitWindow()
        guard !player.inFullScreen else { return }
        if let mainVisit { player.unbindPortraitCommands(mainVisit) }
        lockedPortrait = nil
        visible = false
        scrolling = false
        swipeStart = nil
        trackingPage = false
        lastRecenter = nil
        request = nil
        cancelFocus()
        if let key = pager.committed { remember(key) }
        if borrowed {
            player.releaseSpeed(force:true)
            player.dragPreview = nil
            player.portraitClean = false
            if let mainVisit,mainVisit.author != nil || mainVisit.basVideo != nil || mainVisit.linkedVideo != nil {
                player.discardPortrait(mainVisit)
            }
        } else { player.stop() }
        if pendingDetail == nil {
            feed.stop(scope:library.historyScope)
            scope = nil
        }
    }
    private func enrich() {
        guard pager.pendingPresentation == nil,!scrolling,focus == nil,!choosing,!player.inPictureInPicture,!player.requestingPicture,
              let slot = currentSlot,let current = series else { return }
        let before = deck.expand(current,at:slot,enabled:expandCollections,reverse:library.descending(current.season.collectionID))
        if before > 0 {
            // Inserting previous episodes shifts the page index, not its owner.
            // Reject old geometry until the same BV/CID is centered again.
            settled = nil
            focus = Focus(key:slot.key)
        }
    }
    private func finishIntroduction() {
        // Retain the modal input gate until UIKit finishes its dismissal.
        // The same slot must still own playback at the actual handoff.
        let old = introVisit
        let route = introRoute
        introVisit = nil
        introRoute = nil
        guard let old,let route,acceptsPortrait,let slot = currentSlot,slot.key == old.slot,
              ownsSlot(slot),old.matches(player,library:library),!scrubbing,!manipulating else { return }
        switch route {
        case .full: open(slot)
        case .author(let rows):
            let seeds = privateMode ? [] : rows
            guard let preview = UPPreviewVisit(engine:player,slot:slot.key,rows:seeds,scope:old.scope),
                  preview.valid(player,library:library) else { return }
            authorPreview = preview
        case .episode(let target):
            guard let current = series,current.identity == old.source.key,current.includes(target) else { return }
            navigate(target,series:current,completed:false)
        case .video(let item,let fromLater):
            guard !fromLater || (!privateMode && old.scope.primary > 0) else { return }
            if externalList != nil { openPlaylistLink(item,from:slot.key); return }
            var candidate = deck
            candidate.confirm(old.source,slot:slot)
            guard let key = candidate.selectDetail(item,from:old.slot),
                  pager.handoff(from:old.slot,to:key,keys:candidate.rows.map(\.key),completed:false) else { return }
            deck = candidate
            focus = Focus(key:key,manual:true)
        }
    }
    private func selectPlaylistRow(_ row:Media,from key:String,previous:Bool = false) {
        guard let list = externalList,playlistAction?.slot == key,acceptsPortrait,!scrubbing,!manipulating,
              !player.inFullScreen,!player.controlsLocked,!player.storySwitching,
              library.activeVideo === player,owns(key),pager.committed == key,
              pager.pendingPresentation == nil,list.rows.contains(row),
              pager.handoff(from:key,to:row.key,keys:keys,completed:false) else { return }
        focus = Focus(key:row.key,manual:true,previous:previous)
    }
    private func openPlaylistLink(_ item:Media,from key:String) {
        guard let list = externalList,pager.committed == key,owns(key),PortraitDetailPolicy.playable(item) else { return }
        if let row = list.slot(for:item),item.cid <= 0 || deck.cid(row) == nil || deck.cid(row) == item.cid {
            deck.confirm(item,slot:row)
            selectPlaylistRow(row,from:key)
        } else {
            // An unrelated UP preview opens a separate detail. Do not insert
            // it into the user's queue or change the pager's return cursor.
            finishInDetail(linked:item)
        }
    }
    private func chooseEpisode() {
        defer { choice = nil; pickerAction = nil }
        if let choice,externalList != nil {
            guard let pickerAction,pickerAction == playlistAction,pickerAction.slot == choice.source else { return }
            selectPlaylistRow(choice.target,from:choice.source)
            return
        }
        guard let choice,let current = series,current.identity == choice.source,
              !scrolling,focus == nil,!player.inFullScreen,!player.inPictureInPicture,!player.requestingPicture else { return }
        navigate(choice.target,series:current,completed:false)
    }
    private func navigate(_ target:Media,series current:PortraitSeries,completed:Bool) {
        guard active,!scrolling,focus == nil,let slot = currentSlot,owns(slot.key),
              player.source?.key == current.identity else { return }
        var pages = deck
        pages.confirm(current.source,slot:slot)
        guard let key = pages.select(target,from:slot.key,series:current,explicit:!completed),
              pager.handoff(from:slot.key,to:key,keys:pages.rows.map(\.key),completed:completed) else { return }
        deck = pages
        focus = Focus(key:key,manual:!completed)
    }
    private func cancelFocus() {
        focus = nil
        pager.cancelHandoff()
    }
    private func align(_ proxy:ScrollViewProxy) async {
        guard let ticket = focus else { return }
        for attempt in 0..<3 {
            await Task.yield()
            guard !Task.isCancelled,active,focus?.id == ticket.id else { return }
            if scrolling || trackingPage {
                // A layout-driven animation can start before this task runs.
                // An actual touch revokes the ticket in onScrollPhaseChange.
                do { try await Task.sleep(for:.milliseconds(140)) } catch { return }
                continue
            }
            let animate = attempt == 0 && ticket.animateAdvance && !reduceMotion && !steadyPager && !voiceOver
            var transaction = Transaction(animation:animate ? .easeInOut(duration:0.24) : nil)
            transaction.disablesAnimations = !animate
            withTransaction(transaction) {
                selected = ticket.key
                proxy.scrollTo(ticket.key,anchor:.center)
            }
            do { try await Task.sleep(for:.milliseconds(animate ? 300 : 140)) } catch { return }
            guard focus?.id == ticket.id else { return }
            if let settled { settle(settled) }
        }
        // A cancelled programmatic scroll cannot hold the next swipe hostage.
        guard !Task.isCancelled,focus?.id == ticket.id else { return }
        cancelFocus()
        if let settled { settle(settled,recenter:false) }
    }
    @State private var lastPortraitEnd:UUID?
    private func receivePortraitEnd(_ event:UUID) {
        guard ownsPlayer,player.portraitEnd == event,lastPortraitEnd != event else { return }
        lastPortraitEnd = event
        if basWaiting { deferredBasEnd = event }
        else { finish() }
    }
    private func synchronizePortraitPage(animateAdvance:Bool = false) {
        guard active,let key = pager.pendingPresentation,pager.committed == key,
              keys.contains(key),focus?.key != key else { return }
        let initialLoad = externalList != nil && !borrowed && player.original == nil &&
            library.activeVideo == nil && library.mini == nil && library.pictureOwner == nil
        guard initialLoad || (library.activeVideo === player && owns(key)) else { return }
        scrolling = false
        // A complete loop can already be on the correct visible slot. A
        // scrollTo of that same page need not trigger any geometry callbacks.
        if selected == key,let settled {
            settle(settled)
            if pager.pendingPresentation == nil { return }
        }
        // The prior frame can still describe the original page. Until the
        // new key settles, neither geometry nor a preload may reload it.
        settled = nil
        focus = Focus(key:key,animateAdvance:animateAdvance)
    }
    private func finish() {
        let background = phase != .active || UIApplication.shared.applicationState == .background
        guard (background ? keepsPortraitAudio : active),
              pendingDetail == nil,!portraitBlocked,!scrubbing,!manipulating,
              !player.inFullScreen,library.activeVideo === player,let slot = currentSlot,
              ownsSlot(slot),progressSource != nil,
              pager.acceptsEnd(slot:slot.key,scrolling:scrolling,focus:focus?.key),
              player.canAdvancePortraitAfterEnd(background:background) else { return }
        // Background playback can finish before a SwiftUI progress tick.
        // Bind the completed source before selecting another random entry.
        if externalList != nil,let source = player.source {
            mainVisit?.observe(source,position:player.clock,play:false,final:true)
        }
        let mode = background ? CompletionChoice.current() : (CompletionChoice(rawValue:completion) ?? .automatic)
        let automatic = background ? UserDefaults.standard.bool(forKey:"continueParts") : continueParts
        let listAutomatic = background ? UserDefaults.standard.bool(forKey:"continueList") : continueList
        var pages = deck
        var next = pager
        let current = playbackSeries
        let action:PortraitSeries.End
        if let current,current.available {
            action = pages.end(current,at:slot,mode:mode,automatic:automatic)
        } else { action = .feed }
        let key:String
        switch action {
        case .stop:return
        case .replay:player.replayPortrait(); return
        case .target(let target):
            guard let current else { return }
            pages.confirm(current.source,slot:slot)
            guard let destination = pages.select(target,from:slot.key,series:current,explicit:false),
                  next.handoff(from:slot.key,to:destination,keys:pages.rows.map(\.key),completed:true) else { return }
            key = destination
        case .feed:
            if mode == .ordered,!background,externalList == nil,keys.last == slot.key,
               let request,let event = player.portraitEnd,let page = boundPage {
                waitingTail = .init(request:request,event:event,slot:slot.key,key:page.key,
                    generation:pageGeneration,pause:player.portraitRemotePause,seek:player.seekRevision)
                return
            }
            switch next.finish(key:slot.key,keys:keys,scrolling:false,active:true,mode:mode,automatic:automatic,
                               externalAutomatic:externalList != nil && listAutomatic,
                               list:externalList) {
            case .entry(let index):key = pages.rows[index].key
            case .repeatCurrent:player.replayPortrait(); return
            case .stop,.part:return
            }
        }
        // Stage the series expansion and handoff together. A disallowed
        // destination cannot insert an episode or strand the current page.
        guard let row = pages.rows.first(where:{ $0.key == key }),row.kind == .video,
              !row.bv.isEmpty,row.episode == 0,row.interactive != true,row.episodeRestriction == nil,
              next.commitPlaybackEnd(from:slot.key,to:key,keys:pages.rows.map(\.key),background:background,
                                     allowsBackground:player.permitsPortraitBackgroundTarget(row)) else { return }
        // Start the selected player before requesting the UI transition.
        // If the scene suspends here, the pending slot remains authoritative.
        // Skip the animation for a shuffle jump or a wrap across many rows.
        let adjacent = pages.rows.drop(while:{ $0.key != slot.key }).dropFirst().first?.key == key
        let part = pages.cid(row)
        swipeStart = nil
        window = nil
        deck = pages
        pager = next
        player.start(row,library:library,jump:0,part:part,continuing:background || externalList != nil,forcedPlay:true)
        if let mainVisit,mainVisit.scope == library.historyScope {
            mainVisit.select(row,part:part,position:0,play:player.relatedPlaybackIntent,pause:player.portraitRemotePause)
        }
        if externalList == nil { feed.visit(row.id) }
        if !background { synchronizePortraitPage(animateAdvance:adjacent) }
        publishPortraitCommands()
    }
    private var portraitCommandBlocked:Bool {
        !currentStory || pendingDetail != nil || portraitBlocked || portraitLocked || scrolling ||
            scrubbing || manipulating || focus != nil || player.inFullScreen
    }
    private func publishPortraitCommands() {
        guard let mainVisit,!mainVisit.finished,mainVisit.scope == library.historyScope,
              visible,ownsPlayer,let slot = currentSlot,ownsSlot(slot),library.activeVideo === player else { return }
        player.bindPortraitCommands(mainVisit,route:.init(slot:slot,inherited:deck.inherited,
            foreground:phase == .active,blocked:portraitCommandBlocked))
    }
    private func receivePortraitCommand(_ command:Transport.PortraitCommand) {
        guard let mainVisit,mainVisit.id == command.visit,!mainVisit.finished,
              !portraitCommandBlocked,let slot = currentSlot,slot.key == command.slot,
              ownsSlot(slot),let source = player.source,source.key == command.source,
              library.activeVideo === player,player.acceptsPortraitCommand(command) else { return }
        let background = phase != .active || UIApplication.shared.applicationState == .background
        if background {
            guard keepsPortraitAudio,player.permitsPortraitBackgroundTarget(command.row) else { return }
        }
        var pages = deck
        pages.confirm(source,slot:slot)
        let key:String
        if let list = externalList {
            guard list.adjacent(from:slot.key,next:command.next,wrap:CompletionChoice.current() == .loop) == command.row
                else { return }
            key = command.row.key
        } else {
            guard let series = playbackSeries,series.identity == command.source,
                  let destination = pages.select(command.row,from:slot.key,series:series) else { return }
            key = destination
        }
        guard let row = pages.rows.first(where:{ $0.key == key }),
              row.bv != source.bv || (pages.cid(row) != nil && pages.cid(row) != source.cid) else { return }
        var next = pager
        guard next.remote(from:slot.key,to:key,keys:pages.rows.map(\.key),position:player.portraitTransferTime,
                          play:player.relatedPlaybackIntent) else { return }
        // MiniPlayerManager direct skip starts at zero with play intent. An
        // intervening Pause, expired timer or obsolete visit invalidates the
        // command before this point. A later Pause owns the new loading item.
        mainVisit.observe(source,position:player.portraitTransferTime,play:player.relatedPlaybackIntent,
                          final:true,firstFrame:player.firstFrame,outputPlaying:player.player.timeControlStatus == .playing)
        let part = pages.cid(row)
        deck = pages
        pager = next
        player.start(row,library:library,jump:0,part:part,continuing:true,forcedPlay:true)
        mainVisit.select(row,part:part,position:0,play:player.relatedPlaybackIntent,
                         previous:!command.next,pause:player.portraitRemotePause)
        if externalList == nil { feed.visit(row.id) }
        if !background { synchronizePortraitPage() }
        publishPortraitCommands()
    }
    private func chooseFromPreview(_ preview:UPPreviewVisit,_ destination:Media) {
        guard active,!scrolling,focus == nil,authorPreview?.id == preview.id,preview.valid(player,library:library),
              pager.committed == preview.slot,owns(preview.slot),destination.mid == preview.author.mid else { return }
        authorPreview = nil
        remember(preview.slot)
        if destination.kind == .user {
            if mainVisit != nil {
                finishInDetail(author:preview.author)
                return
            }
            let route = Destination(item:preview.author,position:nil,play:false,scope:preview.scope)
            detailDeparture = player.portraitDeparture(in:library)
            pendingDetail = route.id
            player.stop()
            detail = route
            return
        }
        if externalList != nil { openPlaylistLink(destination,from:preview.slot); return }
        var nextDeck = deck
        guard let key = nextDeck.selectUpload(destination,from:preview.slot,owner:preview.author.mid),
              pager.handoff(from:preview.slot,to:key,keys:nextDeck.rows.map(\.key),completed:false) else { return }
        deck = nextDeck
        focus = Focus(key:key,manual:true)
    }
    private func open(_ row:Media) {
        guard active,!scrolling,focus == nil,let scope,pager.committed == row.key,owns(row.key) else { return }
        horizontal.exit()
        if mainVisit != nil {
            finishInDetail()
            return
        }
        detailSeries = series
        remember(row.key)
        let saved = pager.restore(key:row.key)
        var video = progressSource ?? row
        if let part = deck.cid(row) { video.cid = part }
        let cursor = PortraitMainPlayerSyncPolicy.Cursor(video,part:video.cid,
            seconds:saved?.position,scope:scope)
        let route = Destination(item:video,position:cursor == nil ? 0 : nil,
                                play:player.relatedPlaybackIntent,scope:scope,cursor:cursor,
                                origin:.init(key:row.key,generation:pageGeneration))
        detailDeparture = player.portraitDeparture(in:library)
        pendingDetail = route.id
        player.stop()
        detail = route
    }
    @ViewBuilder private func destination(_ route:Destination) -> some View {
        if route.scope == library.historyScope {
            PrivacyGate(required:library.stored.contains(where:{ $0.id == route.item.key })) {
                if route.item.kind == .user {
                    CatalogPage(parent:route.item)
                } else {
                DetailPlayer(item:route.item,jump:route.position,exactEntry:route.item.cid > 0,
                             firstPlay:route.play,portraitCursor:route.cursor,portraitReturn:{ item,time,play in
                    guard !route.fromBas,pendingDetail == route.id,scope == route.scope,library.historyScope == route.scope,
                          let origin = route.origin,let slot = currentSlot,
                          origin.matches(slot:slot.key,generation:pageGeneration),
                          time.isFinite,time < Double(Int.max) else { return }
                    if route.item.bv == item.bv,(route.item.cid == 0 || route.item.cid == item.cid),
                       deck.accepts(item,slot:slot) {
                        deck.confirm(item,slot:slot)
                        pager.remember(key:slot.key,position:time,play:play)
                    } else if let origin = detailSeries,origin.identity == route.item.key,
                              let destination = deck.select(item,from:slot.key,series:origin) {
                        pager.remember(key:destination,position:time,play:play)
                        returnedKey = destination
                    }
                })
                }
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
