// GPL-3.0 · BiliPai HomeScreen, HomeTopCategoryPolicy and feed preferences.
import SwiftUI

@main
struct BiliPaiApp: App {
    init() { DanmakuPluginPolicy.migrateLegacy() }
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var notifications
    @State private var library = Library()
    @Environment(\.scenePhase) private var phase
    @AppStorage("reduceMotion") private var reduceMotion = false
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("syncHistory") private var syncHistory = false
    @AppStorage("remember") private var remember = true
    @AppStorage("style") private var style = 0
    @AppStorage("sakura") private var skin = false
    @AppStorage("tint") private var tint = Pai.iOSSystemBlue
    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--sms-input-check") {
                    LoginPage()
                } else if ProcessInfo.processInfo.arguments.contains("--discovery") {
                    NavigationStack { Discovery().destinations() }
                } else if ProcessInfo.processInfo.arguments.contains("--settings") {
                    SettingsPage()
                } else if ProcessInfo.processInfo.arguments.contains("--authors") {
                    AuthorPanelPreview()
                } else if ProcessInfo.processInfo.arguments.contains("--notices") {
                    NavigationStack { NoticePreview() }
                } else if ProcessInfo.processInfo.arguments.contains("--aicu") {
                    NavigationStack { AicuPage() }
                } else if ProcessInfo.processInfo.arguments.contains("--push") {
                    NavigationStack { PushSettings() }
                } else if ProcessInfo.processInfo.arguments.contains("--plugins") {
                    NavigationStack { PluginSettings() }.task { await ScriptRuntime.verifyCookbook() }
                } else if ProcessInfo.processInfo.arguments.contains("--portrait-output") {
                    PortraitOutputCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--picture-check") {
                    PictureRestoreCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--mini-check") {
                    MiniPlayerPreview()
                } else if ProcessInfo.processInfo.arguments.contains("--surface-check") &&
                            ProcessInfo.processInfo.arguments.contains("--comments-check") {
                    CommentPlaybackCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--surface-check") {
                    NavigationStack {
                        if let entry = library.stored.first(where:{ $0.id == SampleTransfer.sample.key }) {
                            DetailPlayer(item:entry.item,jump:3,firstPlay:false)
                        } else { Text("上游样本尚未缓存") }
                    }
                } else if ProcessInfo.processInfo.arguments.contains("--queue-check") {
                    VideoQueuePreview()
                } else if ProcessInfo.processInfo.arguments.contains("--season-check") {
                    NavigationStack {
                        if let parent = Media(Wire(["season_id":42,"title":"BiliPai 分集测试","ep_id":11]),kind:.season) {
                            CatalogPage(parent:parent)
                        }
                    }
                } else if ProcessInfo.processInfo.arguments.contains("--comments-check") {
                    NavigationStack { DiscussionPreview() }
                } else if ProcessInfo.processInfo.arguments.contains("--actions-check") {
                    NavigationStack { PlayerActionsPreview() }
                        .environment(\.dynamicTypeSize,ProcessInfo.processInfo.arguments.contains("--actions-large") ? .accessibility3 : .large)
                        .environment(\.colorScheme,ProcessInfo.processInfo.arguments.contains("--actions-large") ? .dark : .light)
                } else if ProcessInfo.processInfo.arguments.contains("--subtitles") {
                    SubtitlePreview()
                } else if BranchPreview.enabled {
                    BranchPreview()
                } else if ProcessInfo.processInfo.arguments.contains("--recovery") || ProcessInfo.processInfo.arguments.contains("--loopback") {
                    RecoveryCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--fixture") {
                    LocalPlaybackCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--listen-seed") || ProcessInfo.processInfo.arguments.contains("--listen-resume") {
                    ListenReplayCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--fixture-cold") || ProcessInfo.processInfo.arguments.contains("--public-cold") {
                    ColdPlaybackCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--playback") {
                    PlaybackCheck()
                } else { Root() }
                #else
                Root()
                #endif
            }
                .modifier(MiniPlayerHost())
                .modifier(NearbyHost(library:library))
                .modifier(SponsorDailyHost(library:library))
                .environment(library)
                .transaction { if reduceMotion { $0.disablesAnimations = true } }
                .tint(skin ? Color.sakura("bottomBarSelectedTint") : Color(pai:tint))
                .preferredColorScheme(style == 1 ? .light : style == 2 ? .dark : nil)
                .onChange(of:phase) {
                    library.miniApplicationChanged(phase)
                    if phase != .active { library.playbackRelease.flush() }
                    if phase == .background { library.privacy.lock() }
                }
                .onChange(of:library.historyScope) {
                    library.activeVideo?.invalidateSponsorFeedback()
                    VideoCommentPreviewCache.shared.clear()
                    CommentHitHistory.shared.purge()
                    BpxLifecycleHost.hostChanged(library:library)
                }
                .onChange(of:syncHistory) { if !syncHistory { library.playbackReports.clear() } }
                .onChange(of:remember) { if !remember { library.playbackReports.clear() } }
                .onChange(of:privateMode) {
                    library.activeVideo?.invalidateSponsorFeedback()
                    library.playbackReports.clear()
                    library.videoPosts = .init()
                    library.commandBallots = .init()
                    VideoCommentPreviewCache.shared.clear()
                    CommentHitHistory.shared.purge()
                    BpxLifecycleHost.hostChanged(library:library)
                    library.playbackRelease.flush()
                    library.resetTemporaryQueue()
                    library.discardCaptionShelf()
                }
                .onChange(of:library.privacy.locked) {
                    library.activeVideo?.invalidateSponsorFeedback()
                    VideoCommentPreviewCache.shared.clear()
                    CommentHitHistory.shared.purge()
                    BpxLifecycleHost.hostChanged(library:library)
                    if library.privacy.locked {
                        library.playbackRelease.flush()
                        library.discardCaptionShelf()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    VideoCommentPreviewCache.shared.clear()
                    CommentHitHistory.shared.purge()
                    library.playbackRelease.flush()
                    library.discardCaptionShelf()
                }
                .task {
                    #if DEBUG && targetEnvironment(simulator)
                    if ProcessInfo.processInfo.arguments.contains("--sms-input-check") ||
                        ProcessInfo.processInfo.arguments.contains("--queue-check") ||
                        ProcessInfo.processInfo.arguments.contains("--season-check") ||
                        ProcessInfo.processInfo.arguments.contains("--actions-check") { return }
                    #endif
                    VideoCommentPreviewCache.shared.connect(library)
                    await library.restore()
                }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
// Complete launch before starting AVKit and the comments fixture.
private struct CommentPlaybackCheck:View {
    @Environment(Library.self) private var library
    @State private var opened = false
    var body:some View {
        NavigationStack {
            if let entry = library.stored.first(where:{ $0.id == SampleTransfer.sample.key }) {
                if opened {
                    DetailPlayer(item:entry.item,jump:3,firstPlay:false)
                } else {
                    Button("打开离线样本") { opened = true }
                        .accessibilityIdentifier("comments-open-sample")
                }
            } else { Text("上游样本尚未缓存") }
        }
    }
}
#endif

private struct Root: View {
    @State private var showWelcome = false
    @AppStorage("guideVersion") private var guide = 0
    @AppStorage("tabActivity") private var activity = true
    @AppStorage("tabHistory") private var history = true
    @AppStorage("tabListen") private var listen = true
    @AppStorage("shrinkTab") private var shrink = true
    @Environment(Library.self) private var library
    var body: some View {
        @Bindable var library = library
        TabView(selection: $library.tab) {
            Tab("首页", systemImage: "house.fill", value: 0) { Home().id(library.homeReturn) }
            if activity { Tab("动态", systemImage: "bell", value: 1) { ActivityFeed() } }
            if history { Tab("历史", systemImage: "clock.arrow.circlepath", value: 2) { PrivacyGate { History().id(library.historyScope) } } }
            if listen || library.listeningNearby { Tab("听视频", systemImage: "music.note.square.stack", value: 3) { PrivacyGate(required:library.temporaryListening) { Listen() } } }
            Tab("我的", systemImage: "person.fill", value: 4) { Profile() }.badge(library.unread)
            Tab(value: 5, role: .search) { PrivacyGate { Search() } }
        }
        .id(library.account?.id ?? 0)
        .modifier(FeedBadges())
        .tabBarMinimizeBehavior(shrink ? .onScrollDown : .never)
        .modifier(AudioBarHost())
        .onChange(of: activity) { if !activity && library.tab == 1 { library.tab = 0 } }
        .onChange(of: history) { if !history && library.tab == 2 { library.tab = 0 } }
        .onChange(of: listen) { if !listen && !library.listeningNearby && library.tab == 3 { library.tab = 0 } }
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--welcome") { showWelcome = true }
            else if !ProcessInfo.processInfo.arguments.contains("--ci-preview") { showWelcome = guide == 0 }
            #else
            showWelcome = guide == 0
            #endif
        }
        .sheet(isPresented:$showWelcome) { Welcome() }
        .sheet(isPresented: $library.showLogin) { LoginPage() }
        .problem($library.message)
        #if DEBUG && targetEnvironment(simulator)
        .task {
            if ProcessInfo.processInfo.arguments.contains("--sms") || ProcessInfo.processInfo.arguments.contains("--password") {
                library.showLogin = true
            }
        }
        #endif
    }
}

struct Home: View {
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("channels") private var visible = ""
    @AppStorage("compactColumns") private var compact = 0
    @AppStorage("tallColumns") private var tall = 0
    @AppStorage("wideColumns") private var wide = 0
    @AppStorage("hiddenGems") private var gems = false
    @AppStorage("activeRules") private var activeRules = ""
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    @AppStorage("homeHiddenBvids") private var hiddenBvids = ""
    @AppStorage("homeHiddenMids") private var hiddenMids = ""
    @AppStorage("homeHiddenKeywords") private var hiddenKeywords = ""
    @AppStorage("sakura") private var sakura = false
    @State private var selected: HomeSection = .recommend
    @State private var configure = false
    @State private var page = Pages()
    @State private var fallback: String?
    private var visibleItems: [Media] {
        let policy = ContentFilterPolicy.read(contentFilter)
        let surface:ContentFilterPolicy.Surface
        switch selection {
        case .recommend: surface = .recommend
        case .popular: surface = .popular
        case .live: surface = .liveRecommend
        default: surface = .other
        }
        var items = page.items.filter { policy.allows($0,surface:surface) }
        if !activeRules.isEmpty, selection == .recommend {
            let filters = PaiRules.active(scope:"feed")
            items = items.compactMap { filters.transform($0) }
        }
        return HomeNotInterested.filter(items,bvids:HomeNotInterested.values(hiddenBvids),
                                          mids:HomeNotInterested.mids(hiddenMids),
                                          keywords:HomeNotInterested.values(hiddenKeywords))
    }
    private var tabs: [HomeSection] { HomeSection.resolve(visible) }
    private var selection: HomeSection { tabs.contains(selected) ? selected : tabs[0] }
    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let width = min(Pai.maxWidth, Int(geo.size.width))
                let memory = width < 600 ? $compact : (geo.size.width > geo.size.height ? $wide : $tall)
                let count = GridPolicy.columns(width: width, stored: memory.wrappedValue, accessible: textSize.isAccessibilitySize)
                VStack(spacing: 8) {
                    header.background(sakura ? Color.sakura("topAtmosphereTint") : .clear)
                    HStack(spacing: 1) {
                        ForEach(tabs.prefix(5)) { channel in
                            Button { selected = channel } label: {
                                Text(channel.label).font(.subheadline.weight(channel == selection ? .bold : .regular))
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundStyle(channel == selection ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                    .frame(maxWidth: .infinity, minHeight: 38)
                                    .background {
                                        if channel == selection { Capsule().fill(.quaternary) }
                                    }
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(channel == selection ? .isSelected : [])
                        }
                    }.padding(3).frosted(Capsule()).frame(maxWidth: 460).padding(.horizontal, 26)
                    if selection == .follow && library.account == nil {
                        LoginPrompt()
                    } else {
                        let filtered = visibleItems
                        ScrollView {
                            if let fallback {
                                Text(fallback).font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                            }
                            if gems && selection == .recommend {
                                NavigationLink { GemsLens(items:filtered) } label: { Label("冷门宝藏",systemImage:"diamond.fill").font(.footnote) }
                            }
                            if filtered.isEmpty && !page.items.isEmpty { Text("本页内容已被规则过滤").font(.caption).foregroundStyle(.secondary) }
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7, alignment: .top), count: count), spacing: 8) {
                                ForEach(filtered) { item in
                                    VideoCard(item:item,aspect:item.kind == .season ? 0.75 : nil)
                                }
                            }.scrollTargetLayout()
                            PagerFooter(page: page) { await load(reset: false) }
                        }
                        .modifier(FeedPosterPreload(items:filtered,columns:count,width:width))
                        .id(selection)
                        .contentMargins(.horizontal, 10, for: .scrollContent)
                        .contentMargins(.vertical, 4, for: .scrollContent)
                        .refreshable { await load(reset: true) }
                        .simultaneousGesture(MagnifyGesture().onEnded { size in
                            let step = size.magnification > 1.05 ? -1 : size.magnification < 0.95 ? 1 : 0
                            if step != 0 { withAnimation { memory.wrappedValue = min(GridPolicy.limit(width), max(1, count + step)) } }
                        })
                    }
                }
                .frame(maxWidth: CGFloat(Pai.maxWidth)).frame(maxWidth: .infinity)
            }
            .background(Color.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .destinations()
            .sheet(isPresented: $configure) { SettingsPage() }
            .task(id: "\(selection.rawValue)-\(library.account?.id ?? 0)") {
                page = Pages()
                await load(reset: true)
            }
        }
    }
    private var header: some View {
        HStack(spacing: 10) {
            Button {
                if library.account == nil { library.showLogin = true } else { library.tab = 4 }
            } label: {
                if let user = library.account {
                    Cover(user.face, symbol: "person.fill").frame(width: 38, height: 38).clipShape(Circle())
                } else {
                    Text("登录").font(.caption.bold()).frame(width: 40, height: 40).frosted(Circle())
                }
            }.accessibilityLabel(library.account?.name ?? "登录")
            Button { library.tab = 5 } label: {
                Label("搜索视频、UP主…", systemImage: "magnifyingglass").font(.subheadline)
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 40).frosted(Capsule())
            }.buttonStyle(.plain)
            NavigationLink {
                Discovery()
            } label: {
                Image(systemName: "square.grid.2x2").frame(width: 40,height: 40).frosted(Circle())
            }.accessibilityLabel("分区与发现")
            Button { configure = true } label: {
                Image(systemName: "gearshape").font(.body).frame(width: 40, height: 40).frosted(Circle())
            }.buttonStyle(.plain).accessibilityLabel("设置")
        }.padding(.horizontal, 14).padding(.top, 6)
    }
    private func load(reset: Bool) async {
        let channel = selection
        guard channel != .follow || library.account != nil else { return }
        if reset { fallback = nil }
        await page.fetch(reset: reset, single: channel == .follow || fallback != nil) { index in
            do {
                let rows = try await Service.shared.channel(channel, index: index)
                if channel == .recommend && index == 0 && rows.isEmpty { throw Failure("暂无推荐") }
                return rows
            } catch {
                guard channel == .recommend, !Task.isCancelled, index == 0 else { throw error }
                let rows = try await Service.shared.channel(.popular, index: 0)
                if selection == channel { fallback = "推荐暂不可用，以下为热门视频" }
                return rows
            }
        }
        if fallback != nil { page.ended = true }
    }
}

@MainActor @Observable final class Pages {
    var items: [Media] = []
    var busy = false
    var error: String?
    var ended = false
    private var index = 0
    private var version = 0
    func fetch(reset: Bool, single: Bool = false, load: (Int) async throws -> [Media]) async {
        guard reset || (!busy && !ended) else { return }
        version += 1
        let token = version
        busy = true
        error = nil
        defer { if version == token { busy = false } }
        do {
            let more = try await load(reset ? 0 : index)
            try Task.checkCancellation()
            guard version == token else { return }
            let old = reset ? [] : items
            items = (old + more).distinct()
            ended = single || old.count == items.count
            index = reset ? 1 : index + 1
        } catch {
            if token == version && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct PagerFooter: View {
    let page: Pages
    let next: () async -> Void
    var body: some View {
        if page.busy { ProgressView().padding(24).frame(maxWidth: .infinity) }
        else if let error = page.error {
            Empty(error, "wifi.exclamationmark") { Task { await next() } }
        } else if page.ended {
            if page.items.isEmpty { Empty("暂无内容") }
        } else if !page.items.isEmpty {
            Button("加载更多") { Task { await next() } }
                .padding().onAppear { Task { await next() } }
        }
    }
}

struct LoginPrompt: View {
    @Environment(Library.self) private var library
    var body: some View {
        ContentUnavailableView {
            Label("登录后查看", systemImage: "person.crop.circle")
        } actions: {
            Button("登录") { library.showLogin = true }.buttonStyle(.borderedProminent)
        }
    }
}
