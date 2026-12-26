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
            NavigationLink("充电排行") { SpaceUpowerRankPage(mid:person.mid,name:person.name) }.font(.footnote)
            NavigationLink("大航海") { SpaceGuardPage(mid:person.mid,name:person.name) }.font(.footnote)
            NavigationLink("勋章墙") { SpaceMedalWallPage(mid:person.mid,name:person.name) }.font(.footnote)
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
            let scope = library.historyScope
            guard scope.primary > 0,scope.primary == library.account?.id else { return }
            defer { library.invalidateCreator(person.mid,scope:scope) }
            _ = try await Service.shared.scopedRequest(.modifyRelation,["fid":String(person.mid),"act":String(value)],scope:scope)
            guard scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return }
            relation = value == 1 ? 2 : value == 5 ? 128 : 0
            await load()
        } catch { message = error.localizedDescription }
    }
}

private struct SpaceUpowerRankPage: View {
    let mid:Int
    let name:String
    @State private var page:SpaceShop.SpaceUpowerPage?
    @State private var selected:Int?
    @State private var error:String?
    var body: some View {
        List {
            if let page {
                if page.levels.count > 1 {
                    Section {
                        Picker("等级",selection:Binding(get:{ selected ?? page.selected ?? page.levels[0].privilegeType },
                                                       set:{ selected = $0 })) {
                            ForEach(page.levels) { level in
                                Text(level.name.isEmpty ? String(level.privilegeType) : level.name)
                                    .tag(level.privilegeType)
                            }
                        }.pickerStyle(.segmented)
                    }
                }
                Section("充电排行 · " + String(page.total)) {
                    ForEach(page.items) { item in
                        HStack(spacing:12) {
                            Cover(item.avatar,symbol:"person.fill").frame(width:38,height:38).clipShape(Circle())
                            Text(item.nickname.isEmpty ? "用户" + String(item.mid) : item.nickname).lineLimit(1)
                            Spacer()
                            if item.day > 0 { Text("(item.day) 天").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                if page.items.isEmpty { Text("暂无充电排行").foregroundStyle(.secondary) }
            } else if let error { Text(error).foregroundStyle(.secondary) }
            else { ProgressView() }
        }.navigationTitle("充电排行 · " + name)
            .task(id:selected) { await load() }
    }
    private func load() async {
        var params = ["up_mid":String(mid),"pn":"1","ps":"100","mobi_app":"web","web_location":"333.1196"]
        if let selected { params["privilege_type"] = String(selected) }
        do { page = SpaceShop.upower(try await Service.shared.request(.getUpowerRank,params)) }
        catch { self.error = error.localizedDescription }
    }
}

private struct SpaceGuardPage: View {
    let mid:Int
    let name:String
    @State private var items:[SpaceShop.SpaceGuardItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var busy = false
    @State private var error:String?
    private var tops:[SpaceShop.SpaceGuardItem] { Array(items.prefix(3)) }
    private var rest:[SpaceShop.SpaceGuardItem] { Array(items.dropFirst(3)) }
    private func podiumColor(_ rank:Int) -> Color {
        rank == 0 ? .orange : (rank == 1 ? .gray : .brown)
    }
    var body: some View {
        List {
            if !items.isEmpty {
                if !tops.isEmpty {
                    Section("领奖台") {
                        ForEach(Array(tops.enumerated()),id:\.element.id) { row in
                            HStack(spacing:12) {
                                Text(String(row.offset + 1)).font(.title2.bold()).foregroundStyle(podiumColor(row.offset)).frame(width:28)
                                Cover(row.element.face,symbol:"person.fill").frame(width:52,height:52).clipShape(Circle())
                                VStack(alignment:.leading,spacing:3) {
                                    Text(row.element.username.isEmpty ? "用户" + String(row.element.uid) : row.element.username).font(.headline).lineLimit(1)
                                    if row.element.guardLevel > 0 { Text("大航海等级 " + String(row.element.guardLevel)).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                            }
                        }
                    }
                }
                if !rest.isEmpty {
                    Section("大航海 · " + String(items.count)) {
                        ForEach(rest) { item in
                            HStack(spacing:12) {
                                Cover(item.face,symbol:"person.fill").frame(width:38,height:38).clipShape(Circle())
                                VStack(alignment:.leading,spacing:3) {
                                    Text(item.username.isEmpty ? "用户" + String(item.uid) : item.username).lineLimit(1)
                                    if item.guardLevel > 0 { Text("大航海等级 " + String(item.guardLevel)).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                            }
                        }
                    }
                }
                if hasMore { ProgressView().task { await load() } }
            } else if let error { Text(error).foregroundStyle(.secondary) }
            else { ProgressView().task { await load() } }
        }.navigationTitle("大航海 · " + name)
    }
    private func load() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let data = try await Service.shared.request(.getMemberGuard,
                ["ruid":String(mid),"page":String(page),"page_size":"20"])
            let result = SpaceShop.guardPage(data)
            if page == 1 { items = result.items } else { items += result.items }
            hasMore = result.hasMore
            if result.hasMore { page += 1 }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct SpaceMedalWallPage: View {
    let mid:Int
    let name:String
    @State private var page:SpaceShop.SpaceMedalPage?
    @State private var error:String?
    var body: some View {
        List {
            if let page {
                if page.items.isEmpty { Text("暂无勋章").foregroundStyle(.secondary) }
                ForEach(page.items) { item in
                    HStack(spacing:12) {
                        Cover(item.targetIcon,symbol:"medal.fill").frame(width:44,height:44).clipShape(Circle())
                        VStack(alignment:.leading,spacing:3) {
                            Text(item.medalName.isEmpty ? item.targetName : item.medalName).lineLimit(1)
                            HStack(spacing:6) {
                                if item.medalLevel > 0 { Text("Lv." + String(item.medalLevel)) }
                                if item.wearing { Text("佩戴中") }
                                if item.liveStatus == 1 { Text("直播中") }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let url = item.link.secureURL { Link("打开",destination:url).font(.caption) }
                    }
                }
            } else if let error { Text(error).foregroundStyle(.secondary) }
            else { ProgressView().task { await load() } }
        }.navigationTitle("勋章墙 · " + name)
    }
    private func load() async {
        do { page = SpaceShop.medalPage(try await Service.shared.request(.getSpaceMedalWall,["target_id":String(mid)])) }
        catch { self.error = error.localizedDescription }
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

struct SeasonPanel:View {
    let catalog:SeasonCatalog
    let scope:HistoryScope
    @Binding var busy:Bool
    @Environment(Library.self) private var library
    @State private var followed:Bool?
    @State private var updatedStatus:Int?
    @State private var failure:String?
    @State private var confirm = false
    private var season:Media { catalog.parent }
    private var data:Wire { catalog.data }
    private var follow:Bool { followed ?? data["user_status"]["follow"].yes }
    private var status:Int { updatedStatus ?? data["user_status"]["follow_status"].int }
    private var valid:Bool { scope.primary > 0 && scope.accepts(library.historyScope,loggedIn:library.account?.id) }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(alignment:.top,spacing:14) {
                Cover(season.cover).frame(width:86,height:116).clipShape(.rect(cornerRadius:12))
                VStack(alignment:.leading,spacing:7) {
                    Text(season.title).font(.headline).lineLimit(3)
                    if !catalog.metadata.isEmpty {
                        Text(catalog.metadata.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    score
                    stats
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if !catalog.restrictions.isEmpty {
                Text(catalog.restrictions.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:10) { actions }.font(.subheadline)
            }
            if !data["evaluate"].text.plain.isEmpty {
                DisclosureGroup("简介") {
                    Text(data["evaluate"].text.plain).font(.subheadline)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
                }.font(.subheadline.weight(.medium)).accessibilityIdentifier("season-summary")
            }
        }.padding().background(Color.paper,in:.rect(cornerRadius:18))
            .confirmationDialog("取消追番？",isPresented:$confirm) {
                Button("取消追番",role:.destructive) { Task { await update() } }
            }.problem($failure)
    }
    @ViewBuilder private var score:some View {
        if data["rating"]["score"].exists {
            HStack(spacing:10) {
                Label(data["rating"]["score"].text,systemImage:"star.fill").foregroundStyle(.orange)
                if data["rating"]["count"].int > 0 {
                    Text(Format.count(data["rating"]["count"].int) + " 人评分").foregroundStyle(.secondary)
                }
            }.font(.caption)
        }
    }
    private var stats:some View {
        let views = data["stat"]["views"].int
        let favorites = data["stat"]["favorites"].int
        return HStack(spacing:10) {
            if views > 0 { Label(Format.count(views) + " 播放",systemImage:"play.circle") }
            if favorites > 0 { Label(Format.count(favorites) + " 追番",systemImage:"heart") }
        }.font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private var actions:some View {
        Button {
            if library.account == nil { library.showLogin = true }
            else if follow { confirm = true }
            else { Task { await update() } }
        } label: {
            Label(follow ? "已追番" : "追番",systemImage:follow ? "checkmark" : "plus")
        }.buttonStyle(.borderedProminent).disabled(busy)
        if follow {
            Menu("状态 · " + BangumiFollowStatus.label(status)) {
                ForEach(BangumiFollowStatus.allCases,id:\.rawValue) { value in
                    Button(value.label) { Task { await update(status:value.rawValue) } }
                }
            }.buttonStyle(.bordered).disabled(busy)
        }
        if catalog.canReview {
            NavigationLink("剧评") { Reviews(media:data["media_id"].int) }.buttonStyle(.bordered)
        }
    }

    private func update(status value:Int? = nil) async {
        guard !busy,valid else { return }
        busy = true
        defer { busy = false }
        let previous = follow
        do {
            if let value {
                try await Service.shared.updateBangumiFollowStatus(seasonID:season.season,status:value,scope:scope)
                if valid { updatedStatus = value }
            } else {
                let endpoint:Endpoint = previous ? .unfollowBangumi : .followBangumi
                _ = try await Service.shared.seasonRequest(endpoint,["season_id":String(season.season)],scope:scope)
                if valid { followed = !previous; updatedStatus = 0 }
            }
        } catch is CancellationError {
        } catch { if valid { failure = error.localizedDescription } }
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
// BangumiReviewRepository: the score is clamped to 2...10 by the service layer, so
// the stepper only offers that range.
private struct ShortReviewEditor: View {
    let media: Int
    let edit: ReviewEdit
    @Environment(\.dismiss) private var dismiss
    @State private var score:Int
    @State private var content:String
    @State private var share = false
    @State private var busy = false
    @State private var failure:String?
    init(media:Int,edit:ReviewEdit) {
        self.media = media
        self.edit = edit
        _score = State(initialValue: min(10,max(2,edit.score)))
        _content = State(initialValue: edit.content)
    }
    private var isNew:Bool { edit.id == 0 }
    var body: some View {
        NavigationStack {
            Form {
                Section("评分") {
                    Stepper("评分 \(score)",value:$score,in:2...10)
                }
                Section("短评") {
                    TextField("写点什么",text:$content,axis:.vertical).lineLimit(4...10)
                    if isNew { Toggle("同时转发到动态",isOn:$share) }
                }
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle(isNew ? "写短评" : "修改短评").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement:.confirmationAction) {
                    Button(busy ? "提交中…" : "发布") { Task { await submit() } }
                        .disabled(busy || content.trimmed.isEmpty)
                }
            }
        }
    }
    private func submit() async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let csrf = await Service.shared.csrf
            if isNew {
                try await Service.shared.postBangumiReview(mediaID:media,score:score,content:content,
                                                           shareFeed:share,csrf:csrf)
            } else {
                try await Service.shared.modifyBangumiReview(mediaID:media,reviewID:edit.id,score:score,
                                                             content:content,csrf:csrf)
            }
            dismiss()
        } catch { failure = error.localizedDescription }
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
private struct ReviewEdit: Identifiable {
    let id: Int          // 0 means a new short review
    let score: Int
    let content: String
    static let blank = ReviewEdit(id:0,score:6,content:"")
}

private struct Reviews: View {
    let media: Int
    @Environment(Library.self) private var library
    @State private var long = false
    @State private var page = CursorPage<ReviewRow>()
    @State private var editor:ReviewEdit?
    @State private var deleting:Int?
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
                 .contextMenu {
                     if !long,let id = Int(review.id) {
                         Button("点赞") { react(id,like:true) }
                         Button("点踩") { react(id,like:false) }
                         if item["author"]["mid"].int == library.account?.id {
                             Button("修改短评") {
                                 editor = ReviewEdit(id:id,score:Int(item["score"].text) ?? 6,
                                                     content:item["content"].text.plain)
                             }
                             Button("删除短评",role:.destructive) { deleting = id }
                         }
                     }
                 }
            }
            CursorFooter(page: page,load: load)
        }.navigationTitle("剧评").task(id: long) { page = CursorPage(); await load(true) }.refreshable { await load(true) }
            .toolbar {
                if !long {
                    ToolbarItem(placement:.primaryAction) { Button("写短评") { editor = .blank } }
                }
            }
            .sheet(item:$editor) { edit in
                ShortReviewEditor(media:media,edit:edit).presentationDetents([.medium,.large])
            }
            .confirmationDialog("确定删除这条短评？",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),presenting:deleting) { id in
                Button("删除",role:.destructive) { remove(id) }
            }
    }
    private func react(_ id:Int,like:Bool) {
        Task {
            do {
                try await Service.shared.reactBangumiReview(mediaID:media,reviewID:id,like:like,
                                                            csrf:await Service.shared.csrf)
            } catch { page.error = error.localizedDescription }
        }
    }
    private func remove(_ id:Int) {
        Task {
            do {
                try await Service.shared.deleteBangumiReview(mediaID:media,reviewID:id,
                                                             csrf:await Service.shared.csrf)
                deleting = nil
                await load(true)
            } catch { page.error = error.localizedDescription }
        }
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
