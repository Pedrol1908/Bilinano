// GPL-3.0 · SearchScreen, SearchRepository, SearchHistoryDao and DynamicModels.
import SwiftUI

struct Search: View {
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    @Environment(Library.self) private var library
    @State private var input = ""
    @State private var query = ""
    @State private var mediaSearch:BpxMediaSource.SearchSubmission?
    @State private var kind: SearchKind
    init(kind: SearchKind = .video) { _kind = State(initialValue: kind) }
    @State private var order = ""
    @State private var page = Pages()
    @State private var trends: [String] = []
    @State private var matches: [String] = []
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("searchHints") private var hints = true
    private var suggestionKey: String {
        focused && hints && !privateMode && input.trimmed != query ? input.trimmed : ""
    }
    @State private var duration = 0
    @State private var region = 0
    @State private var pubTime = SearchPubTime.all
    @State private var submission = 0
    @FocusState private var focused: Bool
    private var activeFilters: Bool {
        SearchFilters.hasActive(durations: SearchFilters.durationSelection(duration), tid: region, pubTime: pubTime)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Button { library.tab = 0 } label: { Image(systemName: "arrow.left").frame(width: 40, height: 40) }
                        .frosted(Circle()).accessibilityLabel("返回首页")
                    HStack {
                        TextField("搜索视频、UP主…", text: $input).focused($focused)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.search).onSubmit { submit(input) }
                        if !input.isEmpty {
                            Button { input = ""; query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                                .foregroundStyle(.secondary).accessibilityLabel("清空")
                        }
                    }.padding(.horizontal, 14).frame(height: 42).frosted(Capsule())
                    Button("搜索") { submit(input) }.disabled(input.trimmed.isEmpty)
                }.padding(.horizontal, 14).padding(.top, 6)
                if !matches.isEmpty && !suggestionKey.isEmpty {
                    List(matches, id: \.self) { value in
                        Button { submit(value) } label: {
                            Label(value, systemImage: "magnifyingglass").lineLimit(2)
                        }
                    }.scrollDismissesKeyboard(.immediately).scrollContentBackground(.hidden)
                } else if query.isEmpty {
                    List {
                        if !library.terms.isEmpty {
                            Section {
                                ForEach(library.terms, id: \.self) { term in
                                    Button { submit(term) } label: { Label(term, systemImage: "clock.arrow.circlepath") }
                                        .swipeActions { Button("删除", role: .destructive) { library.forget(term) } }
                                }
                            } header: {
                                HStack { Text("搜索历史"); Spacer(); Button("清空") { library.forget() } }
                            }
                        }
                        if !trends.isEmpty {
                            Section("热门搜索") {
                                ForEach(Array(trends.enumerated()), id: \.offset) { index, term in
                                    Button { submit(term) } label: {
                                        HStack {
                                            Text("\(index+1)").font(.subheadline.bold().monospacedDigit())
                                                .frame(width: 22).foregroundStyle(index < 3 ? Color.orange : Color.secondary)
                                            Text(term).foregroundStyle(.primary)
                                        }
                                    }
                                }
                            }
                        }
                    }.scrollContentBackground(.hidden)
                        .scrollDismissesKeyboard(.immediately)
                } else {
                    Picker("搜索类型", selection: $kind) {
                        ForEach(SearchKind.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).padding(.horizontal, 12)
                    VStack(spacing:0) {
                        NavigationLink { ReadingSearch(initial:query) } label: {
                            Label("搜索相关专栏与话题",systemImage:"newspaper").font(.footnote)
                        }
                        if let mediaSearch,!focused,mediaSearch.permits(input,current:library.historyScope,
                            loggedIn:library.account?.id,hidden:privateMode) {
                            BpxSearchSourcesBar(submission:mediaSearch).id(mediaSearch.id)
                        }
                    }
                    if kind == .video {
                        ScrollView(.horizontal) {
                            HStack(spacing: 18) {
                                Menu {
                                    Picker("时长", selection:$duration) {
                                        ForEach(SearchFilters.durations, id:\.0) { option in Text(option.1).tag(option.0) }
                                    }
                                    Picker("发布时间", selection:$pubTime) {
                                        ForEach(SearchPubTime.allCases, id:\.self) { option in Text(option.label).tag(option) }
                                    }
                                    Picker("分区",selection:$region) {
                                        ForEach(SearchFilters.zones, id:\.0) { option in Text(option.1).tag(option.0) }
                                    }
                                    Button("重置筛选") { duration = 0; region = 0; pubTime = .all }
                                } label: {
                                    Label("筛选",systemImage:activeFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle").font(.caption)
                                }
                                ForEach(SearchFilters.orders, id: \.0) { option in
                                    Button(option.1) { order = option.0 }
                                        .foregroundStyle(order == option.0 ? Color.accentColor : .secondary)
                                        .font(.caption.weight(.medium))
                                }
                            }.padding(.horizontal, 16).padding(.vertical, 7)
                        }.scrollIndicators(.hidden)
                    }
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            let unified = ContentFilterPolicy.read(contentFilter)
                            ForEach(page.items.filter { unified.allows($0,surface:.search) }) { entry in
                                if entry.kind == .user {
                                    NavigationLink(value: entry) {
                                        HStack(spacing: 12) {
                                            Cover(entry.avatar).frame(width: 58, height: 58).clipShape(Circle())
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text(entry.name).font(.headline)
                                                Text("\(Format.count(entry.views)) 粉丝").font(.caption)
                                                Text(entry.details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                            }.frame(maxWidth: .infinity, alignment: .leading)
                                        }.padding(12).background(Color.paper, in: .rect(cornerRadius: 14))
                                    }.buttonStyle(.plain)
                                } else {
                                    VideoCard(item: entry, compact: true)
                                }
                            }
                            PagerFooter(page: page) { await load(false) }
                        }.padding(.horizontal, 12)
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .task(id: "\(submission)-\(kind)-\(order)-\(duration)-\(region)") {
                        page = Pages()
                        await load(true)
                    }
                }
            }
            .background(Color.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .destinations()
            .onChange(of:library.historyScope) { mediaSearch = nil }
            .onChange(of:privateMode) { mediaSearch = nil }
            .onChange(of:query) { if query.isEmpty { mediaSearch = nil } }
            .task(id: suggestionKey) {
                let word = suggestionKey
                matches = []
                guard !word.isEmpty else { return }
                do {
                    try await Task.sleep(for:.milliseconds(280))
                    let result = try await Service.shared.suggestions(word)
                    try Task.checkCancellation()
                    if suggestionKey == word { matches = result }
                } catch { /* Search submission remains available offline. */ }
            }
            .task {
                focused = query.isEmpty
                if trends.isEmpty, let result = try? await Service.shared.request(.getTrendingList, ["limit":"15"]) {
                    trends = result.trending
                }
            }
        }
    }
    private func submit(_ text: String) {
        guard !text.trimmed.isEmpty else { return }
        query = text.trimmed
        input = query
        mediaSearch = .init(query,scope:library.historyScope,hidden:privateMode || library.privacy.locked ||
            library.showLogin || UserDefaults.standard.bool(forKey:"privateMode"))
        focused = false
        submission += 1
        if !UserDefaults.standard.bool(forKey: "privateMode") { library.remember(query) }
    }
    private func load(_ reset: Bool) async {
        let (word, filter, sort) = (query, kind, order)
        let range = SearchFilters.pubTimeRange(pubTime, now: Date())
        await page.fetch(reset: reset) {
            try await Service.shared.search(word, kind: filter, order: sort, page: $0 + 1,
                                             duration: duration, region: region,
                                             begin: range.begin ?? 0, end: range.end ?? 0)
        }
    }
}

struct CatalogPage: View {
    var parent: Media? = nil
    var folder: CollectionFolder? = nil
    @State private var page = Pages()
    @Environment(Library.self) private var library
    var body: some View {
        Group {
            if let parent,parent.kind == .season {
                SeasonPage(parent:parent,scope:library.historyScope)
                    .id(SeasonPage.Key(season:parent.season,episode:parent.episode,scope:library.historyScope))
            } else {
                ScrollView {
                    LazyVStack(spacing:8) {
                        if let parent,parent.kind == .user { SpacePanel(person:parent) }
                        if let parent,!parent.details.isEmpty {
                            Text(parent.details).font(.footnote).foregroundStyle(.secondary)
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }
                        ForEach(page.items) { VideoCard(item:$0,compact:true) }
                        PagerFooter(page:page) { await load(false) }
                        if let link = parent?.link { Link("在哔哩哔哩打开",destination:link).font(.footnote).padding() }
                    }.padding(12)
                }
                .task { if page.items.isEmpty { await load(true) } }
                .refreshable { await load(true) }
            }
        }
        .background(Color.canvas)
        .navigationTitle(parent?.title ?? folder?.name ?? "内容").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible,for:.navigationBar)
    }
    private func load(_ reset:Bool) async {
        await page.fetch(reset:reset) { index in
            if let parent { return try await Service.shared.entries(for:parent,page:index+1) }
            if let folder { return try await Service.shared.favorites(id:folder.id,page:index+1,season:folder.season) }
            return []
        }
    }
}

struct SeasonPage:View {
    struct Key:Hashable {
        let season:Int
        let episode:Int
        let scope:HistoryScope
    }
    let parent:Media
    let scope:HistoryScope
    @Environment(Library.self) private var library
    @AppStorage("remember") private var remember = true
    @AppStorage("cloudResume") private var cloudResume = true
    @AppStorage("privateMode") private var privateMode = false
    @State private var catalog:SeasonCatalog?
    @State private var failure:String?
    @State private var loading = false
    @State private var revision = UUID()
    @State private var snapshotID = UUID()
    @State private var selection:Int?
    @State private var actionBusy = false
    private var canResume:Bool { remember && !privateMode && !library.privacy.locked }
    private var canReadProgress:Bool { canResume && scope.primary > 0 && !scope.separate && cloudResume }
    private var valid:Bool { scope.accepts(library.historyScope,loggedIn:library.account?.id) }
    private var playback:SeasonPlayback? { privateMode || library.privacy.locked ? nil : library.seasonPlayback }

    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                if let catalog,valid {
                    contents(catalog)
                } else if failure == nil {
                    ProgressView("正在加载番剧").frame(maxWidth:.infinity).padding(.vertical,50)
                }
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                    retry
                }
                if let link = parent.link {
                    Link("在哔哩哔哩打开",destination:link).font(.footnote).frame(maxWidth:.infinity).padding()
                }
            }.padding(12)
        }
        .avoidAudioBar()
        .task { if catalog == nil { await load() } }
        .refreshable { await load() }
        .onChange(of:playback) { _,value in
            if let value,value.season == parent.season { selection = catalog?.group(for:value.episode)?.id }
        }
    }

    private var retry:some View {
        Button("重新加载") { Task { await load() } }.buttonStyle(.bordered).disabled(loading || actionBusy)
    }

    @ViewBuilder private func contents(_ info:SeasonCatalog) -> some View {
        let current = info.current(playing:playback,local:library.history,remember:canResume,cloud:canReadProgress)
        let preferred = info.group(for:current?.episode ?? 0)
        let active = info.sections.first { $0.id == selection } ?? preferred ?? info.sections.first
        SeasonPanel(catalog:info,scope:scope,busy:$actionBusy)
            .id(snapshotID).disabled(loading)
        if info.seasons.count > 1 { relatedSeasons(info.seasons) }
        if let current,let preferred,current.episodeRestriction == nil {
            let seconds = info.resume(current,local:library.history,remember:canResume,cloud:canReadProgress)
            NavigationLink {
                Detail(item:current,jump:seconds,playlist:preferred.playlist)
            } label: {
                HStack(spacing:8) {
                    Image(systemName:"play.fill")
                    Text(seconds > 0 ? "继续播放" : "播放").bold()
                    Text(current.title).lineLimit(1)
                    Spacer(minLength:0)
                    if seconds > 0 { Text(Format.clock(seconds)).monospacedDigit() }
                }.font(.subheadline).padding(.vertical,6).frame(maxWidth:.infinity)
            }.buttonStyle(.borderedProminent).accessibilityIdentifier("season-play")
        }
        if info.incomplete {
            Text("补充分集加载失败，已保留详情中的内容。").font(.footnote).foregroundStyle(.secondary)
            retry
        }
        if let active {
            if info.sections.count > 1 { sectionTabs(info.sections,active:active.id) }
            episodes(info,group:active,current:current)
        } else if !info.incomplete {
            Empty("暂无分集")
        }
    }
    private func relatedSeasons(_ seasons:[Media]) -> some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack {
                ForEach(seasons) { item in
                    if item.season == parent.season {
                        Text(item.title).fontWeight(.semibold).foregroundStyle(.tint).padding(.horizontal,8)
                    } else {
                        NavigationLink(item.title) { CatalogPage(parent:item) }.buttonStyle(.bordered)
                    }
                }
            }.font(.subheadline)
        }
    }
    private func sectionTabs(_ sections:[SeasonSection],active:Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:8) {
                    ForEach(sections) { group in
                        Button {
                            selection = group.id
                        } label: {
                            Text(group.title + "  \(group.items.count)").font(.subheadline.weight(.medium))
                                .padding(.horizontal,14).frame(minHeight:40)
                                .foregroundStyle(group.id == active ? Color.accentColor : Color.primary)
                                .background(group.id == active ? Color.accentColor.opacity(0.13) : Color.paper,in:Capsule())
                        }.buttonStyle(.plain).id(group.id)
                            .accessibilityIdentifier("season-section-\(group.id)")
                            .accessibilityAddTraits(group.id == active ? .isSelected : [])
                    }
                }
            }.onChange(of:active,initial:true) { _,id in proxy.scrollTo(id,anchor:.center) }
        }
    }

    @ViewBuilder private func episodes(_ info:SeasonCatalog,group:SeasonSection,current:Media?) -> some View {
        let playlist = group.playlist
        HStack {
            Text(group.title).font(.headline)
            Spacer()
            Text("共 \(group.items.count) 集").font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children:.combine).accessibilityIdentifier("season-active-\(group.id)")
        ForEach(group.items.indices,id:\.self) { index in
            let item = group.items[index]
            let selected = item.episode > 0 && item.key == current?.key
            let seconds = info.resume(item,local:library.history,remember:canResume,cloud:canReadProgress)
            if let reason = item.episodeRestriction {
                row(item,selected:selected,subtitle:reason)
                    .accessibilityElement(children:.combine)
                    .accessibilityIdentifier("season-disabled-\(item.episode)")
            } else {
                NavigationLink {
                    Detail(item:item,jump:seconds,playlist:playlist)
                } label: {
                    row(item,selected:selected,subtitle:seconds > 0 ? "上次看到 " + Format.clock(seconds) : "")
                }.buttonStyle(.plain).accessibilityIdentifier("season-episode-\(item.episode)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.id(group.id)
    }

    private func row(_ item:Media,selected:Bool,subtitle:String) -> some View {
        HStack(spacing:12) {
            Cover(item.cover).frame(width:104,height:60).clipShape(.rect(cornerRadius:8))
                .overlay(alignment:.bottomTrailing) {
                    if item.duration > 0 {
                        Text(Format.clock(item.duration)).font(.caption2.monospacedDigit()).foregroundStyle(.white)
                            .padding(3).background(.black.opacity(0.65),in:.rect(cornerRadius:4)).padding(4)
                    }
                }
            VStack(alignment:.leading,spacing:5) {
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                HStack(spacing:5) {
                    if selected { Text("当前集").foregroundStyle(.tint) }
                    if let badge = item.episodeBadge,!badge.isEmpty { Text(badge).foregroundStyle(.orange) }
                    if !subtitle.isEmpty { Text(subtitle).foregroundStyle(.secondary) }
                }.font(.caption)
            }.frame(maxWidth:.infinity,alignment:.leading)
            if item.episodeRestriction == nil {
                Image(systemName:selected ? "play.circle.fill" : "play.circle").foregroundStyle(.tint)
            }
        }
        .padding(10).background(Color.paper,in:.rect(cornerRadius:14)).contentShape(Rectangle())
    }

    private func load() async {
        guard valid,!actionBusy else { return }
        let token = UUID()
        revision = token
        loading = true
        failure = nil
        defer { if token == revision { loading = false } }
        do {
            let fresh:SeasonCatalog
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--season-check") {
                fresh = Self.sample(parent)
            } else {
                fresh = try await Service.shared.seasonCatalog(parent,scope:scope)
            }
            #else
            fresh = try await Service.shared.seasonCatalog(parent,scope:scope)
            #endif
            guard valid,revision == token,!Task.isCancelled else { return }
            catalog = fresh
            snapshotID = token
            if !fresh.sections.contains(where:{ $0.id == selection }) { selection = nil }
        } catch is CancellationError {
        } catch {
            if valid,revision == token,!Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
extension SeasonPage {
    // BangumiSectionMergePolicyTest uses season 42, main 11/12 and preview 21/22.
    // Use both responses and no account, network request or real playback URL.
    static func sample(_ parent:Media) -> SeasonCatalog {
        let main:[String:Any] = ["id":11,"cid":101,"title":"1","long_title":"正片开场","duration":1440000]
        let detail:[String:Any] = [
            "season_id":42,"title":"分集与预告 · 本地样本","season_type_name":"番剧",
            "episodes":[main],"styles":["原创","测试"],"new_ep":["desc":"全 2 话"],
            "evaluate":"验证正片和预告分组、顺序及不可播放提示。"
        ]
        let other:[String:Any] = ["id":12,"cid":102,"title":"2","long_title":"正片续集","duration":1500000]
        let first:[String:Any] = ["id":21,"cid":201,"show_title":"先导预告","duration":60000,"badge":"预告"]
        let second:[String:Any] = ["id":22,"cid":202,"show_title":"正式预告","duration":90000,
                                  "not_playable_reason":["message":"暂未开放"]]
        let group:[String:Any] = ["id":2,"title":"预告","episodes":[first,second]]
        let extra:[String:Any] = ["main_section":["episodes":[main,other]],"section":[group]]
        return SeasonCatalog(parent:parent,detail:Wire(detail),extra:Wire(extra))
    }
}
#endif

struct TagVideos: View {
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    let tag:String
    var people = false
    @State private var page = Pages()
    var body: some View {
        ScrollView {
            LazyVStack {
                let unified = ContentFilterPolicy.read(contentFilter)
                ForEach(page.items.filter { unified.allows($0,surface:.search) }) { item in VideoCard(item:item,compact:true) }
                PagerFooter(page:page) { await load(false) }
            }.padding(12)
        }.navigationTitle((people ? "@" : "#") + tag)
            .task { if page.items.isEmpty { await load(true) } }.refreshable { await load(true) }
    }
    private func load(_ reset:Bool) async {
        await page.fetch(reset:reset) { try await Service.shared.search(tag,kind:people ? .bili_user : .video,order:"",page:$0+1) }
    }
}
