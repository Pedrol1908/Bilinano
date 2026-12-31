// GPL-3.0 · BiliPai PartitionScreen, WeeklySeriesScreen, LiveAreaScreen and LiveMatchScreen.
import SwiftUI

struct RemoteBlock<Content: View>: View {
    let api: Endpoint
    var params: [String:String] = [:]
    var signed = false
    var onData: ((Wire) -> Void)? = nil
    @ViewBuilder let content: (Wire) -> Content
    @State private var data: Wire?
    @State private var message: String?
    var body: some View {
        Group {
            if let data { content(data) }
            else if let message { Empty(message) { Task { await load() } } }
            else { ProgressView().frame(maxWidth: .infinity).padding() }
        }
        .task(id: api.url + WBI.form(params)) { await load() }
        .refreshable { await load() }
    }
    private func load() async {
        message = nil
        do {
            let result = try await Service.shared.request(api, params, signed: signed)
            try Task.checkCancellation()
            data = result
            onData?(result)
        } catch { if !Task.isCancelled { data = nil; message = error.localizedDescription } }
    }
}

struct Discovery: View {
    @Environment(Library.self) private var library
    var body: some View {
        List {
            Section("视频与音频") {
                NavigationLink { StoryFeed() } label: { Label("竖屏短视频",systemImage:"rectangle.portrait.on.rectangle.portrait") }
                    .accessibilityIdentifier("discovery-story")
                NavigationLink { LocalPlayer() } label: { Label("打开本机媒体",systemImage:"folder") }
                NavigationLink { MusicLookup() } label: { Label("音频与歌词",systemImage:"waveform") }
                NavigationLink { PrivacyGate { ReadingSearch() } } label: { Label("专栏与话题",systemImage:"newspaper") }
            }
            Section("热门") {
                NavigationLink { BrowsePage(source: .rank(0,"全站")) } label: { Label("全站排行榜",systemImage:"chart.bar") }
                NavigationLink { Weekly() } label: { Label("每周必看", systemImage: "calendar") }
                NavigationLink { BrowsePage(source: .precious) } label: { Label("入站必刷", systemImage: "medal") }
                NavigationLink { Schedule() } label: { Label("追番时间表", systemImage: "calendar.badge.clock") }
            }
            Section("直播") {
                NavigationLink { LiveAreas() } label: { Label("直播分区", systemImage: "dot.radiowaves.left.and.right") }
                NavigationLink { LiveSearch() } label: { Label("搜索直播间", systemImage: "magnifyingglass") }
                NavigationLink { Matches() } label: { Label("赛事日程", systemImage: "trophy") }
                if library.account != nil {
                    NavigationLink { BrowsePage(source: .liveFollowing) } label: { Label("正在直播的关注", systemImage: "person.wave.2") }
                }
            }
            Section("全部分区") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 86))], spacing: 11) {
                    ForEach(Pai.partitions, id: \.0) { id, name in
                        NavigationLink { BrowsePage(source: .area(id,name)) } label: {
                            Text(name).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity,minHeight: 44)
                                .background(.quaternary,in: .rect(cornerRadius: 14))
                        }.buttonStyle(.plain)
                    }
                }.padding(.vertical, 8)
            }
        }.navigationTitle("分区与发现").toolbar(.visible, for: .navigationBar)
    }
}

struct BrowsePage: View {
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    let source: Listing
    @Environment(Library.self) private var library
    @State private var page = Pages()
    @State private var filter = ""
    @State private var followStatus = 0
    @State private var selecting = false
    @State private var selected = Set<Int>()
    @State private var message: String?
    private var rows: [Media] {
        let unified = ContentFilterPolicy.read(contentFilter)
        let surface:ContentFilterPolicy.Surface?
        switch source {
        case .rank: surface = .rank
        case .popularVideos,.weekly,.precious: surface = .popular
        case .live,.liveFollowing: surface = .live
        case .area: surface = .other
        default: surface = nil
        }
        return page.items.filter { item in
            if let surface,!unified.allows(item,surface:surface) { return false }
            return filter.isEmpty || item.title.localizedCaseInsensitiveContains(filter) || item.name.localizedCaseInsensitiveContains(filter)
        }
    }
    private var seasonSeasons: [Int] { BangumiBatchSelection.seasons(rows) }
    var body: some View {
        VStack(spacing: 0) {
            if case .following(_, _) = source {
                Picker("追番状态",selection:$followStatus) {
                    Text("全部").tag(0)
                    ForEach(BangumiFollowStatus.allCases,id:\.rawValue) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }.pickerStyle(.segmented).padding(.horizontal,12).padding(.top,8)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(rows) { row in browseRow(row) }
                    PagerFooter(page: page) { await load(false) }
                }.padding(12).frame(maxWidth: 760)
            }
        }.background(Color.canvas).navigationTitle(source.title).navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible,for: .navigationBar)
            .toolbar {
                if case .area(let id, let title) = source {
                    NavigationLink("排行榜") { BrowsePage(source: .rank(id,title)) }
                }
                if case .following(_, _) = source {
                    Button(selecting ? "完成" : "批量") {
                        selecting.toggle()
                        if !selecting { selected.removeAll() }
                    }
                    if selecting {
                        let ids = seasonSeasons
                        Button(BangumiBatchSelection.isAll(selected:selected,ids:ids) ? "取消全选" : "全选") {
                            selected = BangumiBatchSelection.toggle(selected:selected,ids:ids)
                        }.disabled(ids.isEmpty)
                        Menu("设为…") {
                            ForEach(BangumiFollowStatus.allCases,id:\.rawValue) { option in
                                Button(option.label) { Task { await batch(option.rawValue) } }
                            }
                        }.disabled(selected.isEmpty)
                    }
                }
            }
            .searchable(text: $filter,prompt: "在已加载内容中搜索")
            .task(id: followStatus) { page = Pages(); await load(true) }
            .refreshable { await load(true) }
            .problem($message)
    }
    @ViewBuilder private func browseRow(_ row: Media) -> some View {
        if row.kind == .user {
            PersonRow(user: row).swipeActions { relationActions(row) }
        } else if selecting, row.kind == .season {
            Button { toggleSelection(row.season) } label: {
                HStack(spacing:8) {
                    Image(systemName: selected.contains(row.season) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(row.season) ? Color.accentColor : Color.secondary)
                    VideoCard(item: row, compact: true)
                }
            }.buttonStyle(.plain)
        } else { VideoCard(item: row, compact: true) }
    }
    @ViewBuilder private func relationActions(_ row: Media) -> some View {
        if case .people(_, let kind) = source {
            if kind == .fans {
                Button("加入黑名单",role:.destructive) { Task { await change(row.mid,act:5) } }
            } else if kind == .following {
                Button("取消关注",role:.destructive) { Task { await change(row.mid,act:2) } }
            } else if kind == .blocked {
                Button("移出黑名单") { Task { await change(row.mid,act:6) } }
            }
        }
    }
    private func toggleSelection(_ season:Int) {
        guard season > 0 else { return }
        if selected.contains(season) { selected.remove(season) } else { selected.insert(season) }
    }
    private func batch(_ status:Int) async {
        guard !selected.isEmpty else { return }
        do {
            try await Service.shared.updateBangumiFollowStatusBatch(seasonIDs:Array(selected),status:status)
            selected.removeAll(); selecting = false
            await load(true)
        } catch { message = error.localizedDescription }
    }
    private func change(_ mid:Int, act:Int) async {
        guard let me = library.account else { library.showLogin = true; return }
        guard mid > 0,mid != me.id else { return }
        do {
            let scope = library.historyScope
            guard scope.primary > 0,scope.primary == library.account?.id else { return }
            defer { library.invalidateCreator(mid,scope:scope) }
            _ = try await Service.shared.scopedRequest(.modifyRelation,["fid":String(mid),"act":String(act)],scope:scope)
            guard scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return }
            page.items.removeAll { $0.mid == mid }
        } catch { message = error.localizedDescription }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset: reset, single: source.single) { try await Service.shared.browse(source,page:$0+1,followStatus:followStatus) }
    }
}
struct PersonRow: View {
    let user: Media
    var body: some View {
        NavigationLink(value: user) {
            HStack(spacing: 12) {
                Cover(user.avatar,symbol: "person.fill").frame(width: 52,height: 52).clipShape(Circle())
                VStack(alignment: .leading,spacing: 5) {
                    Text(user.name).font(.headline).lineLimit(1)
                    Text(user.details.or("UID \(user.mid)")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(12).background(Color.paper,in: .rect(cornerRadius: 16))
        }.buttonStyle(.plain)
    }
}
struct Weekly: View {
    var body: some View {
        RemoteBlock(api: .getWeeklySeriesList) { data in
            List {
                ForEach(Array(data["list"].list.enumerated()),id: \.offset) { _, item in
                    NavigationLink { BrowsePage(source: .weekly(item["number"].int)) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item["name"].text).font(.headline)
                            Text(item["subject"].text).font(.subheadline).foregroundStyle(.secondary)
                        }.padding(.vertical,6)
                    }
                }
                if data["list"].list.isEmpty { Empty("暂无期数") }
            }
        }.navigationTitle("每周必看")
    }
}
private struct LiveAreas: View {
    var body: some View {
        RemoteBlock(api: .getLiveAreaList) { data in
            List {
                ForEach(Array(data.list.enumerated()),id: \.offset) { _, parent in
                    let id = parent["id"].int
                    let title = parent["name"].text
                    Section(title) {
                        NavigationLink("全部" + title) { BrowsePage(source: .live(id,0,title)) }
                        ForEach(Array(parent["list"].list.enumerated()),id: \.offset) { _, area in
                            NavigationLink {
                                BrowsePage(source: .live(id,area["id"].int,area["name"].text))
                            } label: {
                                HStack {
                                    Cover(area["pic"].text, symbol: "dot.radiowaves.left.and.right").frame(width: 32,height: 32).clipShape(Circle())
                                    Text(area["name"].text)
                                }
                            }
                        }
                    }
                }
                if data.list.isEmpty { Empty("暂无直播分区") }
            }
        }.navigationTitle("直播分区")
    }
}
private struct LiveSearch: View {
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    @State private var page = Pages()
    @State private var input = ""
    @State private var query = ""
    var body: some View {
        ScrollView {
            LazyVStack {
                let unified = ContentFilterPolicy.read(contentFilter)
                ForEach(page.items.filter { unified.allows($0,surface:.live) }) { VideoCard(item: $0,compact: true) }
                if query.isEmpty { Empty("输入关键词查找直播间","magnifyingglass") }
                else { PagerFooter(page: page) { await load(false) } }
            }.padding()
        }.navigationTitle("直播搜索")
            .searchable(text: $input, prompt: "主播或直播间名称")
            .onSubmit(of: .search) { query = input.trimmed }
            .task(id: query) { page = Pages(); if !query.isEmpty { await load(true) } }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset: reset) { try await Service.shared.search(query, kind: .live_room, order: "", page: $0+1) }
    }
}
private struct Matches: View {
    @State private var game = 0
    @State private var day = Date.now
    @State private var page = CursorPage<MatchRow>()
    @State private var games: [Wire] = []
    var body: some View {
        List {
            Section {
                DatePicker("日期", selection: $day, displayedComponents: .date)
                    .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai") ?? .current)
                Picker("项目", selection: $game) {
                    Text("全部").tag(0)
                    ForEach(Array(games.enumerated()),id: \.offset) { _, item in
                        Text(item["name"].text).tag(item["id"].int)
                    }
                }
            }
            ForEach(page.items) { row in
                NavigationLink { MatchDetail(match: row) } label: { MatchCard(row: row) }
            }
            CursorFooter(page: page, empty: "当天暂无赛事", load: load)
        }.navigationTitle("赛事日程")
            .task { games = (try? await Service.shared.request(.getLiveMatchGames).list.filter { $0["id"].int > 0 }) ?? [] }
            .task(id: "\(day.timeIntervalSince1970)-\(game)") { page = CursorPage(); await load(true) }
            .refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset) { try await Service.shared.matches(day:day, game:game, cursor:$0) }
    }
}
private struct MatchCard: View {
    let row: MatchRow
    var body: some View {
        VStack(spacing: 10) {
            Text(row.season + "  " + row.stage).font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(row.home).frame(maxWidth: .infinity)
                Text(row.score).foregroundStyle(.tint).monospacedDigit()
                Text(row.away).frame(maxWidth: .infinity)
            }.font(.headline)
            if row.time > 0 { Text(Date(timeIntervalSince1970: Double(row.time)),style: .time).font(.caption.bold()) }
        }.padding(.vertical,8)
    }
}
private struct MatchDetail: View {
    let match: MatchRow
    var body: some View {
        RemoteBlock(api: .getMatchInfo,params:["cid":String(match.id),"platform":"2"]) { data in
            let row = MatchRow(data["contest"]) ?? match
            List {
                MatchCard(row: row)
                if let live = row.roomItem ?? match.roomItem { NavigationLink("进入直播间",value: live) }
                if let link = row.replay.or(match.replay).biliLink { Link("查看回放",destination: link) }
            }
        }.navigationTitle("比赛详情")
    }
}
