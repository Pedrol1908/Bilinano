// GPL-3.0 · SearchScreen, SearchRepository, SearchHistoryDao and DynamicModels.
import SwiftUI

struct Search: View {
    @Environment(Library.self) private var library
    @State private var input = ""
    @State private var query = ""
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
                    NavigationLink { ReadingSearch(initial:query) } label: {
                        Label("搜索相关专栏与话题",systemImage:"newspaper").font(.footnote)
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
                            ForEach(page.items) { entry in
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
    @State private var seasonSections:[SeasonSection] = []
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if let parent {
                    if parent.kind == .user { SpacePanel(person: parent) }
                    if parent.kind == .season { SeasonPanel(season: parent) }
                }
                if let parent, !parent.details.isEmpty {
                    Text(parent.details).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                if parent?.kind == .season && !seasonSections.isEmpty {
                    ForEach(seasonSections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                            ForEach(section.items) { VideoCard(item: $0, compact: true, playlist: section.items) }
                        }
                    }
                } else {
                    ForEach(page.items) { VideoCard(item: $0, compact: true,playlist:parent?.kind == .season ? page.items : []) }
                }
                PagerFooter(page: page) { await load(false) }
                if let link = parent?.link { Link("在哔哩哔哩打开", destination: link).font(.footnote).padding() }
            }.padding(12)
        }
        .background(Color.canvas)
        .navigationTitle(parent?.title ?? folder?.name ?? "内容").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task { if page.items.isEmpty { await load(true) } }
        .refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset: reset, single: parent?.kind == .season) { index in
            if let parent { return try await Service.shared.entries(for: parent, page: index+1) }
            if let folder { return try await Service.shared.favorites(id: folder.id, page: index+1, season: folder.season) }
            return []
        }
        if reset, let parent, parent.kind == .season {
            seasonSections = (try? await Service.shared.seasonSections(for: parent)) ?? []
        }
    }
}

struct TagVideos: View {
    let tag:String
    var people = false
    @State private var page = Pages()
    var body: some View {
        ScrollView {
            LazyVStack {
                ForEach(page.items) { item in VideoCard(item:item,compact:true) }
                PagerFooter(page:page) { await load(false) }
            }.padding(12)
        }.navigationTitle((people ? "@" : "#") + tag)
            .task { if page.items.isEmpty { await load(true) } }.refreshable { await load(true) }
    }
    private func load(_ reset:Bool) async {
        await page.fetch(reset:reset) { try await Service.shared.search(tag,kind:people ? .bili_user : .video,order:"",page:$0+1) }
    }
}
