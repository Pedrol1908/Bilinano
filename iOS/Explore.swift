// GPL-3.0 · SearchScreen, SearchRepository, SearchHistoryDao and DynamicModels.
import SwiftUI

struct Search: View {
    @Environment(Library.self) private var library
    @State private var input = ""
    @State private var query = ""
    @State private var kind = SearchKind.video
    @State private var order = ""
    @State private var page = Pages()
    @State private var trends: [String] = []
    @State private var submission = 0
    @FocusState private var focused: Bool
    private let sortOptions = [("", "综合排序"), ("click", "播放多"), ("pubdate", "新发布"), ("dm", "弹幕多"), ("stow", "收藏多"), ("scores", "评论多")]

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
                if query.isEmpty {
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
                    if kind == .video {
                        ScrollView(.horizontal) {
                            HStack(spacing: 18) {
                                ForEach(sortOptions, id: \.0) { option in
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
                    .task(id: "\(submission)-\(kind)-\(order)") {
                        page = Pages()
                        await load(true)
                    }
                }
            }
            .background(Color.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .destinations()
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
        await page.fetch(reset: reset) { try await Service.shared.search(word, kind: filter, order: sort, page: $0 + 1) }
    }
}

struct CatalogPage: View {
    var parent: Media? = nil
    var folder: CollectionFolder? = nil
    @State private var page = Pages()
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if let parent, !parent.details.isEmpty {
                    Text(parent.details).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(page.items) { VideoCard(item: $0, compact: true) }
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
            if let folder { return try await Service.shared.favorites(id: folder.id, page: index+1) }
            return []
        }
    }
}

struct ActivityFeed: View {
    @Environment(Library.self) private var library
    @State private var items: [Update] = []
    @State private var message: String?
    @State private var loading = false
    var body: some View {
        NavigationStack {
            Group {
                if library.account == nil { LoginPrompt() }
                else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if loading { ProgressView().frame(maxWidth: .infinity) }
                            if let message { Empty(message) { Task { await refresh() } } }
                            ForEach(items) { row in
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Cover(row.avatar).frame(width: 36,height: 36).clipShape(Circle())
                                        Text(row.name).font(.subheadline.bold())
                                        Spacer()
                                        Text(Format.age(row.date)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if !row.text.isEmpty { Text(row.text).font(.subheadline).textSelection(.enabled) }
                                    if let video = row.video { VideoCard(item: video) }
                                    else if !row.image.isEmpty { Cover(row.image).frame(height: 200).clipShape(.rect(cornerRadius: 10)) }
                                }
                                .padding(12).background(Color.paper, in: .rect(cornerRadius: 16))
                            }
                        }.padding(14).frame(maxWidth: 720)
                    }.background(Color.canvas).refreshable { await refresh() }
                }
            }
            .navigationTitle("动态")
            .toolbar { NavigationLink { Inbox() } label: { Label("消息中心", systemImage: "envelope") } }
            .destinations()
            .task(id: library.account?.id) { items = []; if library.account != nil { await refresh() } }
        }
    }
    private func refresh() async {
        loading = true
        message = nil
        defer { loading = false }
        do {
            let rows = try await Service.shared.updates()
            try Task.checkCancellation()
            items = rows
            if items.isEmpty { message = "暂无动态" }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}
