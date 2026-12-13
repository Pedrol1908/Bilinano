// GPL-3.0 · BiliPai SpaceScreen, FollowingListScreen, subscriptions and BangumiReviewScreen.
import SwiftUI

struct SpacePanel: View {
    let person: Media
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var scheme
    @State private var card = Wire()
    private var banners:[String] {
        var urls = card["top_images"].list.map { $0.first("fullCover","header") }
        urls.append(scheme == .dark ? card.first("night_top_photo","top_photo") : card["top_photo"].text)
        var seen = Set<String>()
        return urls.filter { $0.secureURL != nil && seen.insert($0).inserted }
    }
    @State private var stats = Wire()
    @State private var relation: Int?
    @State private var action = 0
    @State private var updating = false
    @State private var message: String?
    private var following: Bool { relation == 2 || relation == 6 || relation == 1 }
    private var blocked: Bool { relation == 128 }
    private var mine: Bool { library.account?.id == person.mid }
    private var actionName: String {
        switch action {
        case 1: return "关注"
        case 2: return "取消关注"
        case 5: return "加入黑名单"
        default: return "移出黑名单"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProfileImages(images:banners)
            HStack(spacing: 12) {
                ProfileImages(images:[card["face"].text.or(person.avatar)],avatar:true)
                VStack(alignment: .leading,spacing: 6) {
                    Text(card["name"].text.or(person.name)).font(.title3.bold())
                    Text("UID \(String(person.mid))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !mine {
                    if blocked {
                        Button("解除拉黑") { action = 6 }.buttonStyle(.bordered)
                    } else {
                        Button(following ? "已关注" : "关注") {
                            if library.account == nil { library.showLogin = true } else { action = following ? 2 : 1 }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            if !card["official"]["title"].text.isEmpty {
                Label(card["official"]["title"].text,systemImage:"checkmark.seal.fill").font(.footnote).foregroundStyle(.orange)
            }
            if card["live_room"]["liveStatus"].int == 1,let live = Media(card["live_room"],kind:.live) {
                NavigationLink(value:live) { Label("正在直播 · " + live.title,systemImage:"dot.radiowaves.left.and.right") }
            }
            if !card["sign"].text.isEmpty { Text(card["sign"].text).font(.subheadline).foregroundStyle(.secondary) }
            HStack {
                NavigationLink("\(Format.count(stats["following"].int)) 关注") { BrowsePage(source:.people(person.mid,.following)) }
                Spacer()
                NavigationLink("\(Format.count(stats["follower"].int)) 粉丝") { BrowsePage(source:.people(person.mid,.fans)) }
                Spacer()
                NavigationLink("动态") { Timeline(source: .user(person.mid)).navigationTitle(person.name) }
                Spacer()
                NavigationLink("合集") { SeriesIndex(mid: person.mid) }
            }.font(.subheadline.weight(.medium))
            HStack {
                NavigationLink { ReadingFeed(source:.author(person.mid)).navigationTitle("专栏") } label: { Label("专栏",systemImage:"doc.richtext") }
                Spacer()
                NavigationLink { ReadingFeed(source:.songs(person.mid)).navigationTitle("音频") } label: { Label("音频",systemImage:"music.note") }
            }.font(.subheadline)
            NavigationLink("Aicu 公开记录查询") { AicuPage(initial: person.mid) }.font(.footnote)
            if let me = library.account, !mine {
                HStack {
                    if let chat = Conversation(Wire(["talker_id":person.mid,"session_type":1,
                        "account_info":["name":person.name,"face":person.avatar]])), me.id != chat.peer {
                        NavigationLink { PrivacyGate { Chat(chat: chat) } } label: { Label("发私信", systemImage: "envelope") }
                    }
                    Spacer()
                    if !blocked { Button("加入黑名单", role: .destructive) { action = 5 } }
                }.font(.footnote)
            }
        }.padding().background(Color.paper,in:.rect(cornerRadius: 18)).disabled(updating)
            .task(id: person.mid) { await load() }
            .confirmationDialog("确定\(actionName)「\(person.name)」？", isPresented: Binding(get: { action != 0 },set: { if !$0 { action = 0 } }),presenting: action) { choice in
                Button(actionName, role: choice == 5 || choice == 2 ? .destructive : nil) {
                    Task { await change(choice) }
                }
            }.problem($message)
    }
    private func load() async {
        let mid = String(person.mid)
        if let info = try? await Service.shared.request(.getSpaceInfo,["mid":mid],signed:true),info["mid"].text == mid {
            card = info
            if info["is_followed"].exists { relation = info["is_followed"].yes ? 2 : 0 }
        } else if !Task.isCancelled, let data = try? await Service.shared.request(.getUserCard, ["mid":mid,"photo":"true"]) {
            card = data["card"]
            if data["following"].exists { relation = data["following"].yes ? 2 : 0 }
        }
        if let result = try? await Service.shared.request(.getRelationStat, ["vmid":mid]) { stats = result }
        if !mine && library.account != nil, let result = try? await Service.shared.request(.getRelation, ["fid":mid]) {
            relation = result["attribute"].int
        }
    }
    private func change(_ value: Int) async {
        guard !updating, [1,2,5,6].contains(value) else { return }
        updating = true
        defer { updating = false }
        do {
            _ = try await Service.shared.request(.modifyRelation, ["fid":String(person.mid),"act":String(value)])
            relation = value == 1 ? 2 : value == 5 ? 128 : 0
            await load()
        } catch { message = error.localizedDescription }
    }
}

private struct SeriesIndex: View {
    let mid: Int
    @State private var page = CursorPage<SeriesListItem>()
    var body: some View {
        List {
            ForEach(page.items) { item in
                NavigationLink {
                    BrowsePage(source: .series(mid,item.series,item.season,item.title))
                } label: {
                    HStack {
                        Cover(item.cover).frame(width: 94,height: 60).clipShape(.rect(cornerRadius: 8))
                        VStack(alignment: .leading) {
                            Text(item.title)
                            Text("\(item.total) 个视频").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            CursorFooter(page: page,load: load)
        }.navigationTitle("合集和系列").task { await load(true) }.refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset) { try await Service.shared.series(mid,cursor:$0) }
    }
}

struct Subscriptions: View {
    let mid: Int
    @State private var page = CursorPage<CollectionFolder>()
    var body: some View {
        List {
            Section {
                NavigationLink("我的追番") { BrowsePage(source:.following(mid,1)) }
                NavigationLink("我的追剧") { BrowsePage(source:.following(mid,2)) }
                NavigationLink("追番时间表") { Schedule() }
            }
            Section("订阅的收藏夹与合集") {
                ForEach(page.items) { item in
                    NavigationLink { CatalogPage(folder:item) } label: { LabeledContent(item.name, value: String(item.count)) }
                }
                CursorFooter(page: page,load: load)
            }
        }.navigationTitle("追番与订阅").task { await load(true) }.refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset) { cursor in
            let n = Int(cursor["pn"] ?? "1") ?? 1
            let data = try await Service.shared.request(.getCollectedFavFolders, ["up_mid":String(mid),"pn":String(n),"ps":"20","platform":"web"])
            let list = data["list"].list.map { item in
                CollectionFolder(id:item["id"].int, name:item["title"].text,count:item["media_count"].int, season:item["type"].int == 21)
            }
            return Batch(items:list, next: list.count == 20 ? ["pn":String(n+1)] : nil)
        }
    }
}

struct SeasonPanel: View {
    let season: Media
    @Environment(Library.self) private var library
    @State private var follow = false
    @State private var busy = false
    @State private var data = Wire()
    @State private var failure: String?
    @State private var confirm = false
    var body: some View {
        VStack(alignment: .leading,spacing: 12) {
            HStack(alignment:.top,spacing:12) {
                Cover(season.cover).frame(width: 90,height: 122).clipShape(.rect(cornerRadius: 12))
                VStack(alignment: .leading,spacing: 7) {
                    Text(season.title).font(.headline)
                    Text(data["new_ep"]["desc"].text).font(.subheadline).foregroundStyle(.secondary)
                    if data["rating"]["score"].exists { Label(data["rating"]["score"].text,systemImage:"star.fill").foregroundStyle(.orange) }
                    HStack {
                        Button(follow ? "取消追番" : "追番") {
                            if library.account == nil { library.showLogin = true }
                            else if follow { confirm = true }
                            else { Task { await update() } }
                        }.buttonStyle(.borderedProminent).disabled(busy || !data.exists)
                        if data["media_id"].int > 0 {
                            NavigationLink("剧评") { Reviews(media: data["media_id"].int) }.buttonStyle(.bordered)
                        }
                    }
                }
                Spacer()
            }
            if !data["evaluate"].text.isEmpty {
                DisclosureGroup("简介") { Text(data["evaluate"].text).font(.subheadline) }
            }
        }.padding().background(Color.paper,in:.rect(cornerRadius: 18))
            .task(id: season.season) {
                do {
                    data = try await Service.shared.request(.getSeasonDetail, ["season_id":String(season.season)])
                    follow = data["user_status"]["follow"].yes
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
            .confirmationDialog("取消追番？",isPresented:$confirm) {
                Button("取消追番",role:.destructive) { Task { await update() } }
            }.problem($failure)
    }
    private func update() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            _ = try await Service.shared.request(follow ? .unfollowBangumi : .followBangumi, ["season_id":String(season.season)])
            follow.toggle()
        } catch { failure = error.localizedDescription }
    }
}
struct Schedule: View {
    @State private var type = 1
    var body: some View {
        List {
            Picker("类型",selection: $type) {
                Text("番剧").tag(1); Text("国创").tag(4)
            }.pickerStyle(.segmented)
            RemoteBlock(api:.getTimeline,params:["types":String(type),"before":"3","after":"7"]) { data in
                ForEach(Array(data.list.enumerated()),id: \.offset) { _, day in
                    let items = day["episodes"].list.compactMap { Media($0,kind:.season) }
                    if !items.isEmpty {
                        Section((day["is_today"].yes ? "今天 · " : "") + day["date"].text) {
                            ForEach(Array(items.enumerated()),id:\.offset) { _, item in
                                NavigationLink(value:item) {
                                    HStack {
                                        Cover(item.cover).frame(width: 50,height: 64).clipShape(.rect(cornerRadius: 7))
                                        VStack(alignment:.leading) {
                                            Text(item.title).lineLimit(1)
                                            Text(item.details).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if data.list.isEmpty { Empty("暂无更新") }
            }.id(type)
        }.navigationTitle("追番时间表")
    }
}
private struct ReviewRow: Identifiable {
    let id: String
    let data: Wire
    init?(_ data: Wire) {
        self.data = data
        id = data.first("review_id","article_id")
        if id.isEmpty { return nil }
    }
}
private struct Reviews: View {
    let media: Int
    @State private var long = false
    @State private var page = CursorPage<ReviewRow>()
    var body: some View {
        List {
            Picker("剧评",selection: $long) { Text("短评").tag(false); Text("长评").tag(true) }.pickerStyle(.segmented)
            ForEach(page.items) { review in
                let item = review.data
                VStack(alignment: .leading,spacing: 7) {
                    HStack {
                        Text(item["author"]["uname"].text).font(.headline)
                        Spacer()
                        Label(item["score"].text,systemImage: "star.fill").foregroundStyle(.orange)
                    }
                    if !item["title"].text.isEmpty { Text(item["title"].text).bold() }
                    Text(item["content"].text.plain).textSelection(.enabled)
                    Text(item["push_time_str"].text).font(.caption).foregroundStyle(.secondary)
                    if item["article_id"].int > 0 {
                        NavigationLink("阅读长评") { ArticlePage(id:item["article_id"].int) }
                    }
                }.padding(.vertical,5)
            }
            CursorFooter(page: page,load: load)
        }.navigationTitle("剧评").task(id: long) { page = CursorPage(); await load(true) }.refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset) { cursor in
            let params = ["media_id":String(media),"ps":"20","sort":"0","cursor":cursor["cursor"] ?? "","web_location":"666.19"]
            let data = try await Service.shared.request(long ? .getBangumiLongReviews : .getBangumiShortReviews,params)
            let next = data["next"].text
            return Batch(items: data["list"].list.compactMap(ReviewRow.init), next: !next.isEmpty && next != "0" ? ["cursor":next] : nil)
        }
    }
}
