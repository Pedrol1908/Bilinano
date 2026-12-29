// GPL-3.0 · LoginViewModel QR polling, history, watch later and offline lists.
import SwiftUI
import CoreImage.CIFilterBuiltins

struct Profile: View {
    @Environment(Library.self) private var library
    @State private var settings = false
    @State private var signOut = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var railOffset = 0.0
    @State private var feedOffset = 0.0

    @ViewBuilder private var identity:some View {
        Section {
            HStack(spacing: 14) {
                ProfileImages(images:[library.account?.face ?? ""],avatar:true,size:62)
                VStack(alignment: .leading, spacing: 6) {
                    Text(library.account?.name ?? "未登录").font(.title3.bold())
                    if let user = library.account {
                        Text("LV\(user.level)  ·  UID \(String(user.id))").font(.caption).foregroundStyle(.secondary)
                    } else { Button("登录") { library.showLogin = true } }
                }
            }.padding(.vertical, 8)
        }
    }
    @ViewBuilder private var shortcuts:some View {
        Section {
            NavigationLink { Discovery() } label: { Label("分区与发现", systemImage: "square.grid.2x2") }
            NavigationLink { PrivacyGate { Inbox() } } label: { Label("消息中心", systemImage: "envelope").badge(library.unread) }
            NavigationLink { PrivacyGate { ShelfBrowser() } } label: { Label("稍后再看", systemImage: "clock") }
            NavigationLink { PrivacyGate { SavedList(mode: .favorites) } } label: { Label("我的收藏", systemImage: "star") }
            if let user = library.account {
                NavigationLink { BrowsePage(source: .people(user.id, .following)) } label: { Label("我的关注", systemImage: "person.2") }
                NavigationLink { FollowGroupOrderPage() } label: { Label("关注分组排序", systemImage: "arrow.up.arrow.down") }
                NavigationLink { BrowsePage(source: .people(user.id, .fans)) } label: { Label("我的粉丝", systemImage: "person.2.wave.2") }
                NavigationLink { BrowsePage(source: .liked(user.id)) } label: { Label("点赞视频", systemImage: "hand.thumbsup") }
                NavigationLink { PrivacyGate { Subscriptions(mid: user.id) } } label: { Label("追番与订阅", systemImage: "heart") }
            }
            NavigationLink { BangumiIndex() } label: { Label("番剧", systemImage: "tv") }
            NavigationLink { PrivacyGate { SavedList(mode: .offline) } } label: { Label("离线缓存", systemImage: "arrow.down.circle") }
            NavigationLink { PrivacyGate { SavedList(mode: .notes) } } label: { Label("本机笔记", systemImage: "note.text") }
        }
    }
    @ViewBuilder private var preferences:some View {
        Section {
            NavigationLink { AicuPage() } label: { Label("Aicu 公开记录查询", systemImage: "text.magnifyingglass") }
            Button { settings = true } label: { Label("设置", systemImage: "gearshape") }
            if library.account != nil {
                NavigationLink { PrivacyGate { LedgerPage() } } label: { Label("硬币、经验与登录记录", systemImage: "list.bullet.rectangle") }
            }
            if library.account != nil {
                NavigationLink { TransferScreen(sending:true) } label: { Label("传输登录到本人设备", systemImage:"iphone.gen3.radiowaves.left.and.right") }
                NavigationLink { AuthorizeScanner() } label: { Label("扫码打开官方授权页", systemImage:"qrcode.viewfinder") }
            }
            NavigationLink { AccountPicker() } label: { Label("切换或添加账号", systemImage: "person.2") }
            if library.account != nil {
                Button("退出登录", role: .destructive) { signOut = true }
            }
        }
    }
    private var split:some View {
        let depth = ProfileScroll.depth(rail:railOffset,feed:feedOffset)
        let shift = reducedMotion ? 0 : ProfileScroll.parallax(offset:depth,height:240)
        return HStack(spacing:0) {
            List {
                identity
                preferences
            }
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for:Double.self) { geo in
                Double(geo.contentOffset.y + geo.contentInsets.top)
            } action: { _,value in railOffset = value }
            List {
                shortcuts
            }
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for:Double.self) { geo in
                Double(geo.contentOffset.y + geo.contentInsets.top)
            } action: { _,value in feedOffset = value }
        }
        .background(alignment:.top) {
            LinearGradient(colors:[Color.accentColor.opacity(0.14),.clear],
                           startPoint:.top,endPoint:.bottom)
                .frame(height:240).offset(y:CGFloat(shift)).allowsHitTesting(false)
        }
        .background(Color.canvas)
        .onDisappear { railOffset = 0; feedOffset = 0 }
    }
    var body:some View {
        NavigationStack {
            Group {
                if sizeClass == .regular && !typeSize.isAccessibilitySize { split }
                else {
                    List {
                        identity
                        shortcuts
                        preferences
                    }
                }
            }
            .navigationTitle("我的")
            .destinations()
            .sheet(isPresented: $settings) { SettingsPage() }
            .confirmationDialog("退出当前账号？", isPresented: $signOut) {
                Button("退出登录", role: .destructive) { Task { await library.logout() } }
            }
        }
    }
}

struct BangumiIndex: View {
    @State private var page = Pages()
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148))]) {
                ForEach(page.items) { VideoCard(item: $0, aspect: 0.75) }
            }
            PagerFooter(page: page) { await load(false) }
        }
        .contentMargins(.horizontal, 12).background(Color.canvas).navigationTitle("番剧")
        .task { if page.items.isEmpty { await load(true) } }
        .refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset: reset) { try await Service.shared.channel(.anime, index: $0) }
    }
}

struct SavedList: View {
    enum Mode: String { case favorites = "我的收藏", offline = "离线缓存", notes = "本机笔记" }
    let mode: Mode
    @Environment(Library.self) private var library
    // DownloadListQueryPolicy: the cached video watched the furthest.
    private var recentOffline: SavedVideo? {
        DownloadList.offlineResume(library.stored) { max(0, library.savedPosition($0.item)) * 1000 }
    }
    @State private var folders: [CollectionFolder] = []
    @State private var editor: CollectionFolder?
    @State private var removing: CollectionFolder?
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        List {
            if mode == .favorites && library.account == nil { LoginPrompt() }
            else if busy { ProgressView().frame(maxWidth: .infinity) }
            else if let message { Empty(message) { Task { await load() } } }
            else {
                switch mode {
                case .favorites:
                    Button { editor = CollectionFolder(id:0,name:"",count:0,hidden:true) } label: { Label("新建收藏夹",systemImage:"folder.badge.plus") }
                    if folders.isEmpty { Empty("暂无收藏夹", "star") }
                    ForEach(folders) { folder in
                        NavigationLink { ShelfBrowser(folder:folder) } label: {
                            LabeledContent(folder.name, value: String(folder.count))
                        }.swipeActions(allowsFullSwipe:false) {
                            Button("编辑") { editor = folder }.tint(.blue)
                            Button("删除",role:.destructive) { removing = folder }
                        }
                    }
                case .offline:
                    CacheQueue()
                    if let resume = recentOffline {
                        NavigationLink { Detail(item: resume.item, jump: max(0, library.savedPosition(resume.item))) } label: {
                            Label("继续播放 " + resume.item.title, systemImage: "play.circle")
                        }.lineLimit(1)
                    }
                    if !library.stored.isEmpty {
                        NavigationLink { CacheExportView() } label: { Label("导出缓存",systemImage:"square.and.arrow.up") }
                    }
                    if library.stored.isEmpty && library.downloading.isEmpty { Empty("暂无离线视频", "arrow.down.circle") }
                case .notes:
                    if library.notes.isEmpty { Empty("可在视频详情中添加时间点笔记", "note.text") }
                    ForEach(library.notes) { note in
                        NavigationLink { Detail(item: note.item, jump: note.second) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(note.item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(Format.clock(note.second)).font(.caption.monospacedDigit()).foregroundStyle(.tint)
                                Text(note.text)
                            }
                        }.swipeActions { Button("删除", role: .destructive) { library.deleteNote(note) } }
                    }
                }
            }
        }
        .navigationTitle(mode.rawValue)
        .sheet(item:$editor) { entry in FolderEditor(folder:entry) { Task { await load() } } }
        .confirmationDialog("删除此收藏夹及夹内全部收藏？此操作无法撤销。",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),presenting:removing) { folder in
            Button("删除「\(folder.name)」",role:.destructive) {
                guard let me = library.account else { return }
                Task {
                    do {
                        _ = try await Service.shared.owned(.deleteFavFolders,["media_ids":String(folder.id),"platform":"web"],user:me.id)
                        await load()
                    } catch { library.message = error.localizedDescription }
                }
            }
        }
        .task(id: library.account?.id) { await load() }.refreshable { await load() }
    }
    private func load() async {
        guard let mid = library.account?.id else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            if mode == .favorites { folders = try await Service.shared.folders(mid: mid) }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}

struct SettingsPage: View {
    @Environment(\.audioBarClearance) private var audioClearance
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @AppStorage("channels") private var channels = ""
    @AppStorage("glass") private var glass = true
    @AppStorage("style") private var style = 0
    @AppStorage("tint") private var tint = Pai.iOSSystemBlue
    @AppStorage("quality") private var quality = 80
    @AppStorage(PlaybackQualityMode.mobileKey) private var mobileQuality = 0
    private var mobileChoice:Int { PlaybackQualityMode.mobile(mobileQuality,previous:quality) }
    private var networkQualitySettings:some View {
        Group {
            Picker("无线网络默认画质",selection:Binding(get:{ quality },set:{ value in
                if mobileQuality == 0 { mobileQuality = mobileChoice }
                quality = value
            })) {
                ForEach(Pai.quality.keys.sorted(by:>),id:\.self) { Text(Pai.quality[$0] ?? "").tag($0) }
            }.accessibilityIdentifier("quality-wifi")
            Picker("移动网络默认画质",selection:Binding(get:{ mobileChoice },set:{ mobileQuality = $0 })) {
                ForEach(Pai.quality.keys.sorted(by:>),id:\.self) { Text(Pai.quality[$0] ?? "").tag($0) }
            }.accessibilityIdentifier("quality-mobile")
            if !automaticQuality,qualitySaver != 0,mobileChoice > 32 {
                Text("移动网络将优先请求 480P。关闭省流量模式可恢复所选画质。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(automaticQuality)
    }
    @AppStorage(PlaybackQualityMode.autoKey) private var automaticQuality = false
    @AppStorage(PlaybackQualityMode.segmentKey) private var adaptiveVideo = false
    @AppStorage(PlaybackQualityMode.saverKey) private var qualitySaver = 0
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("listenVideoAutoResume") private var listenVideoAutoResume = false
    @AppStorage(ListenOrderPolicy.rememberKey) private var rememberListenOrder = true
    @AppStorage("skipOpEd") private var skipOpEd = false
    @AppStorage("remember") private var remember = true
    @AppStorage("videoDetailBGM") private var showDetailBGM = false
    @AppStorage("videoInfoDefaultExpanded") private var expandInfo = false
    @AppStorage("video_argue_msg_shown") private var showDeclarations = true
    @AppStorage("showOnlineCount") private var online = false
    @AppStorage("videoDetailShowOwnerFollow") private var showOwnerFollow = true
    @AppStorage(VideoPreviewDrag.key) private var sharePreviewDrag = VideoPreviewDrag.defaultEnabled
    @AppStorage("danmaku") private var danmaku = true
    @AppStorage("opacity") private var opacity = 0.9
    @AppStorage("searchHints") private var hints = true
    @AppStorage("syncHistory") private var syncHistory = false
    @AppStorage("cloudResume") private var cloudResume = true
    @AppStorage(PlaybackResumeNoticePolicy.key) private var showPreviousPart = true
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("compactColumns") private var compact = 0
    @AppStorage("wideColumns") private var wide = 0
    @AppStorage("tallColumns") private var tall = 0
    @AppStorage("coverRatio") private var ratio = CardRatio.standard.rawValue
    @AppStorage("coverPreload") private var preload = true
    @AppStorage("homeHiddenBvids") private var hiddenBvids = ""
    @AppStorage("homeHiddenMids") private var hiddenMids = ""
    @AppStorage("homeHiddenKeywords") private var hiddenKeywords = ""
    @State private var clear = false
    @State private var license = false
    @State private var welcome = false
    var body: some View {
        NavigationStack {
            Form {
                Section("外观设置") {
                    Toggle("液态玻璃", isOn: $glass)
                    Picker("主题模式", selection: $style) {
                        Text("跟随系统").tag(0); Text("浅色").tag(1); Text("深色").tag(2)
                    }
                    Picker("主题色", selection: $tint) {
                        Text("经典蓝").tag(Pai.iOSSystemBlue); Text("哔哩粉").tag(Pai.BiliPink); Text("紫色").tag(Pai.iOSPurple)
                    }
                    NavigationLink("评论与简介字号和行距") { VideoReadingSettings() }
                    NavigationLink("底栏与动画") { NavigationPreferences() }
                    NavigationLink("首页频道") { ChannelSettings(saved: $channels) }
                    Picker("视频卡片封面",selection:$ratio) {
                        ForEach([CardRatio.standard,.wide,.official],id:\.rawValue) { option in
                            Text(option.label).tag(option.rawValue)
                        }
                    }
                    Toggle("预加载相邻视频封面",isOn:$preload)
                    NavigationLink("首页列数") {
                        Form {
                            column("窄屏", $compact, 4)
                            column("宽屏竖向", $tall, 6)
                            column("宽屏横向", $wide, 7)
                            Text("也可以在首页双指缩放调整列数。").font(.footnote).foregroundStyle(.secondary)
                        }.navigationTitle("首页列数")
                    }
                }
                Section("首页不感兴趣") {
                    LabeledContent("隐藏视频",value:String(HomeNotInterested.values(hiddenBvids).count))
                    LabeledContent("隐藏 UP 主",value:String(HomeNotInterested.mids(hiddenMids).count))
                    LabeledContent("隐藏分区/关键词",value:String(HomeNotInterested.values(hiddenKeywords).count))
                    Button("清空首页不感兴趣",role:.destructive) {
                        hiddenBvids = ""; hiddenMids = ""; hiddenKeywords = ""
                    }.disabled(hiddenBvids.isEmpty && hiddenMids.isEmpty && hiddenKeywords.isEmpty)
                }
                Section("播放") {
                    Toggle("自动最高画质",isOn:$automaticQuality)
                        .accessibilityIdentifier("quality-auto-highest")
                    Toggle("DASH 自适应画质",isOn:$adaptiveVideo)
                        .disabled(!automaticQuality)
                        .accessibilityIdentifier("quality-adaptive-dash")
                    if adaptiveVideo && automaticQuality {
                        Text("下次打开普通视频时生效。片源支持分段且有多档同编码轨道时，按网络和缓冲调整画质，切换可能短暂停顿。手动切换画质或编码后，本次播放停止自动调整。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    networkQualitySettings
                    NavigationLink("播放网络与缓存") { PlaybackNetworkSettings() }
                    Picker("省流量模式",selection:$qualitySaver) {
                        ForEach(PlaybackQualityMode.Saver.allCases,id:\.rawValue) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }.accessibilityIdentifier("quality-data-saver")
                    Text("自动最高画质从已取得的轨道中选择设备支持的最高档。关闭后恢复优先画质。省流量模式优先请求 480P 或更低画质。如果平台只提供更高档位，将使用最低可用档，流量可能增加。可在播放时手动切换。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("自动播放", isOn: $autoplay)
                    Toggle("自动跳过番剧片头和片尾",isOn:$skipOpEd)
                    Toggle("记忆播放进度", isOn: $remember)
                    Toggle("提示上次看到的分 P",isOn:$showPreviousPart)
                        .disabled(!remember || privateMode || !cloudResume)
                    Toggle(isOn:$rememberListenOrder) {
                        Text("保存倍速和听视频顺序")
                        Text("关闭后，新的倍速、随机和循环选择仅本次生效。之前保存的选择保持不变。")
                    }
                    Toggle(isOn:$listenVideoAutoResume) {
                        Text("进入听视频时自动续播")
                        Text("启动后首次进入时，续播上次听到的曲目。需开启进度记忆并关闭隐私模式。")
                    }.disabled(privateMode || !remember)
                    Toggle("播放页显示在线人数",isOn:$online)
                    Toggle("播放页显示主 UP 关注按钮",isOn:$showOwnerFollow)
                    Toggle("允许拖动视频分享预览到其他 App",isOn:$sharePreviewDrag)
                    Toggle("默认展开视频简介和标签",isOn:$expandInfo)
                    Toggle("在视频简介和标签中显示配乐",isOn:$showDetailBGM)
                    Toggle("显示视频声明与禁止转载提示",isOn:$showDeclarations)
                    Toggle("显示弹幕", isOn: $danmaku)
                    NavigationLink("音质与视频编码") { TrackSettings() }
                    NavigationLink("字幕偏好与样式") { CaptionAppearance() }
                    NavigationLink("章节与播放手势") { PlaybackGestures() }
                    NavigationLink("键盘和手柄") { PlayerInputSettings() }
                    NavigationLink("弹幕样式与屏蔽") { BulletPreferences() }
                    NavigationLink("评论屏蔽") { CommentBlockSettings() }
                    NavigationLink("社区片段（SponsorBlock）") { SponsorBlockSettings() }
                }
                Section("隐私") {
                    PrivacyControls()
                    if let user = library.account {
                        NavigationLink("空间隐私") { SpacePrivacy(mid:user.id) }
                        NavigationLink("登录设备与记录") { PrivacyGate { LoginActivityPage() } }
                        NavigationLink("黑名单") { BrowsePage(source: .people(user.id, .blocked)) }
                    }
                    Toggle("隐私模式 · 暂停记录和上报", isOn: $privateMode)
                    Toggle("输入时向哔哩哔哩请求搜索联想", isOn: $hints).disabled(privateMode)
                    if library.account != nil {
                        Toggle("优先按所选账号的云端进度续播",isOn:$cloudResume).disabled(privateMode || !remember)
                    }
                    Toggle("同步播放进度到哔哩哔哩", isOn: $syncHistory).disabled(privateMode || !remember)
                    if let error = library.syncFailure, syncHistory { Text("最近同步失败 · " + error).font(.caption) }
                    if library.account != nil {
                        NavigationLink {
                            PrivacyGate { HistoryAccountPicker() }
                        } label: {
                            LabeledContent("观看历史账号",value:library.historyScope.separate ? (library.historyUser?.name ?? "已指定") : "跟随当前账号")
                        }
                        CloudPause().id(library.historyScope)
                    }
                    Button("清空本机历史和搜索", role: .destructive) { clear = true }
                        .confirmationDialog("清空所选观看账号的本机历史和当前账号的搜索？", isPresented: $clear) {
                            Button("清空", role: .destructive) { library.clearHistory(); library.forget() }
                        }
                }
                Section("工具") {
                    NavigationLink("插件与规则") { PluginSettings() }
                    NavigationLink("消息提醒") { NotificationOptions() }
                    if library.account != nil { NavigationLink("评论可见性记录") { PrivacyGate { CommentLog() } } }
                    NavigationLink("配置导入与分享") { SettingsArchive() }
                    NavigationLink("WebDAV 备份与恢复") { CloudArchive() }
                    NavigationLink("权限与系统设置") { PermissionPage() }
                    NavigationLink("使用指南") { UserGuide() }
                    Button("重新查看初次使用向导") { welcome = true }
                }
                Section("关于") {
                    LabeledContent("BiliPai for iOS", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Link("BiliPai 上游源码", destination: URL(string: "https://github.com/jay3-yy/BiliPai/tree/" + Pai.revision)!)
                    Link("iOS 源码与问题反馈", destination: URL(string: "https://github.com/Pedrol1908/Bilinano")!)
                    Button("开源许可 · GPLv3") { license = true }
                    Text("非官方移植，与哔哩哔哩无隶属关系。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .safeAreaPadding(.bottom,audioClearance)
            .navigationTitle("设置")
            .toolbar { Button("完成") { close() } }
            .destinations()
            .sheet(isPresented:$welcome) { Welcome() }
            .sheet(isPresented: $license) {
                ScrollView {
                    ForEach(["NOTICE.md", "LICENSE"], id: \.self) { file in
                        if let url = Bundle.main.url(forResource: file, withExtension: nil),
                           let text = try? String(contentsOf: url, encoding: .utf8) {
                            Text(text).font(.caption).textSelection(.enabled).padding()
                        }
                    }
                }.presentationDragIndicator(.visible)
            }
        }
    }
    private func column(_ title: String, _ binding: Binding<Int>, _ max: Int) -> some View {
        Picker(title, selection: binding) {
            Text("自动").tag(0)
            ForEach(1...max, id: \.self) { Text("\($0) 列").tag($0) }
        }
    }
}

private struct ChannelSettings: View {
    @Binding var saved: String
    private var list: [HomeSection] { HomeSection.resolve(saved) }
    var body: some View {
        List {
            Section("首页显示 · 最多 5 项") {
                ForEach(list) { entry in
                    Button {
                        apply(list.filter { $0 != entry })
                    } label: { Label(entry.label, systemImage: "minus.circle") }.disabled(list.count == 1)
                }.onMove { offsets, index in
                    var values = list
                    values.move(fromOffsets: offsets, toOffset: index)
                    apply(values)
                }
            }
            Section("可添加") {
                ForEach(HomeSection.allCases.filter { !list.contains($0) }) { entry in
                    Button { apply(list + [entry]) } label: { Label(entry.label, systemImage: "plus.circle") }.disabled(list.count >= 5)
                }
            }
            Button("恢复默认频道") { saved = "" }
        }.navigationTitle("首页频道").environment(\.editMode, .constant(.active))
    }
    private func apply(_ array: [HomeSection]) { saved = array.map(\.rawValue).joined(separator: ",") }
}
