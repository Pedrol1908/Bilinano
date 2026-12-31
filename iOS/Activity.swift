// GPL-3.0 · BiliPai DynamicScreen, DynamicDetailScreen and TopicDetailScreen.
import SwiftUI

struct ActivityFeed: View {
    @Environment(Library.self) private var library
    var body: some View {
        NavigationStack {
            Group {
                if library.account == nil { LoginPrompt() }
                else { Timeline(source: .subscriptions).id(library.historyScope) }
            }.navigationTitle("动态").destinations()
                .toolbar { NavigationLink { PrivacyGate { Inbox() } } label: { Label("消息中心", systemImage: "envelope") } }
        }
    }
}
struct Timeline: View {
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    let source: TimelineKind
    @Environment(Library.self) private var library
    @State private var directory = AuthorDirectory()
    private var filter:TimelineKind {
        if source == .subscriptions,let selected = directory.selected { return .user(selected) }
        return source
    }
    private struct Request:Hashable { let kind:TimelineKind; let videos:Bool; let sort:Int }
    @State private var page = CursorPage<Update>()
    @State private var videoOnly = false
    @State private var composing = false
    @State private var topicInfo: TopicInfo?
    @State private var topicSorts:[TopicSortOption] = []
    @State private var topicSort = 0
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if source == .subscriptions,let me = library.account {
                    AuthorPanel(me:me,directory:directory)
                    Picker("动态筛选", selection: $videoOnly) {
                        Text("全部").tag(false); Text("视频").tag(true)
                    }.pickerStyle(.segmented)
                }
                if let topic = topicInfo {
                    if !topic.sharePic.isEmpty {
                        Cover(topic.sharePic).aspectRatio(16.0/9,contentMode:.fit)
                            .clipShape(.rect(cornerRadius:12))
                    }
                    if topic.creatorMID > 0 {
                        HStack(spacing:8) {
                            Cover(topic.creatorFace,symbol:"person.fill").frame(width:24,height:24).clipShape(Circle())
                            Text("话题创建者 · " + (topic.creatorName.isEmpty ? String(topic.creatorMID) : topic.creatorName))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !topic.description.isEmpty {
                        Text(topic.description).font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack(spacing:14) {
                        Label(Format.count(topic.view) + " 浏览",systemImage:"eye")
                        Label(Format.count(topic.discuss) + " 讨论",systemImage:"bubble.left")
                        Label(Format.count(topic.dynamics) + " 动态",systemImage:"rectangle.stack")
                        if let url = topic.shareURL.secureURL { ShareLink(item:url) { Label("分享",systemImage:"square.and.arrow.up") } }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                if case .topic(_) = source,topicSorts.count > 1 {
                    Picker("话题排序",selection:$topicSort) {
                        ForEach(topicSorts) { option in Text(option.sortName.isEmpty ? String(option.sortBy) : option.sortName).tag(option.sortBy) }
                    }.pickerStyle(.segmented)
                }
                let unified = ContentFilterPolicy.read(contentFilter)
                ForEach(page.items.filter { !unified.hidesDynamic(text:$0.text,mid:$0.mid) }) { item in
                    UpdateCard(item: item, detail: false) { page.items.removeAll { $0.id == item.id } }
                }
                CursorFooter(page: page, empty: "暂无动态", load: load)
            }.padding(14).frame(maxWidth: 720)
        }.background(Color.canvas).refreshable {
            await load(true)
            if source == .subscriptions,let me = library.account { await directory.load(me.id,refresh:true) }
        }
            .task {
                if source == .subscriptions,let me = library.account { await directory.load(me.id,refresh:true) }
            }
            .toolbar {
                if source == .subscriptions {
                    Button { composing = true } label: { Label("发布动态", systemImage: "square.and.pencil") }
                }
            }
            .task(id:Request(kind:filter,videos:videoOnly,sort:topicSort)) {
                page = CursorPage()
                await load(true)
            }
            .task {
                if case .topic(let id) = source {
                    if let info = try? await Service.shared.topicInfo(topicID:id) { topicInfo = info }
                    if let sorts = try? await Service.shared.topicSorts(topicID:id),!sorts.isEmpty {
                        topicSorts = sorts
                        topicSort = sorts.first?.sortBy ?? 0
                    }
                }
            }
            .sheet(isPresented: $composing) {
                PublishSheet { Task { await load(true) } }
            }
    }
    private func load(_ reset: Bool) async {
        let requested = filter, videos = videoOnly
        let target = page
        await target.fetch(reset) { try await Service.shared.timeline(requested,cursor:$0,videos:videos,sortBy:topicSort) }
        guard source == .subscriptions,!Task.isCancelled,target === page,filter == requested,videos == videoOnly,
              target.started,!target.busy,target.error == nil else { return }
        directory.observe(target.items)
    }
}

struct PostDetail: View {
    let item: Update
    @State private var fresh: Update?
    @Environment(\.dismiss) private var close
    private var current: Update { fresh ?? item }
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                UpdateCard(item: current, detail: true) { close() }.padding(12)
                Discussion(subject: current.subject)
            }.frame(maxWidth: 720)
        }.background(Color.canvas).navigationTitle("动态详情").navigationBarTitleDisplayMode(.inline)
            .avoidAudioBar()
            .task { fresh = try? await Service.shared.dynamic(item.id) }
    }
}

struct UpdateCard: View {
    let item: Update
    let detail: Bool
    var removed: () -> Void = {}
    @Environment(Library.self) private var library
    @State private var like: Bool?
    @State private var busy = false
    @State private var reposting = false
    @State private var deleting = false
    @State private var editing = false
    @State private var edited: String?
    @State private var failure: String?
    private var shownText: String { edited ?? item.text }
    private var liked: Bool { like ?? item.stat["like"]["status"].yes }
    private var likes: Int {
        max(0, item.stat["like"]["count"].int + (liked ? 1 : 0) - (item.stat["like"]["status"].yes ? 1 : 0))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let user = Media.author(item.mid, item.name, item.avatar) {
                    NavigationLink(value: user) {
                        HStack {
                            Cover(item.avatar, symbol: "person.fill").frame(width: 38, height: 38).clipShape(Circle())
                            Text(item.name).font(.subheadline.bold())
                        }
                    }.buttonStyle(.plain)
                } else { Text(item.name).font(.subheadline.bold()) }
                Spacer()
                Text(Format.age(item.date)).font(.caption).foregroundStyle(.secondary)
                Menu {
                    if let link = URL(string: "https://t.bilibili.com/" + item.id) {
                        ShareLink(item: link)
                        Link("在哔哩哔哩打开", destination: link)
                    }
                    if library.account?.id == item.mid {
                        Button("编辑动态") { editing = true }
                        Button("删除动态", role: .destructive) { deleting = true }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 32,height: 32) }.accessibilityLabel("更多操作")
            }
            if item.topic["id"].int > 0 {
                let title = item.topic["name"].text
                NavigationLink {
                    Timeline(source: .topic(item.topic["id"].int)).navigationTitle(title)
                } label: { Text("#\(title)#").font(.subheadline.bold()) }
            }
            if !shownText.isEmpty {
                if detail { Text(shownText).textSelection(.enabled) }
                else {
                    NavigationLink { PostDetail(item: item) } label: {
                        Text(shownText).lineLimit(7).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                }
            }
            let article = item.raw["modules"]["module_dynamic"]["major"]["article"]["id"].int
            if article > 0 { NavigationLink("阅读全文") { ArticlePage(id:article) } }
            let voteID = DynamicVoteRules.voteID(item.raw)
            if voteID > 0 { VoteCard(voteID: voteID) }
            PictureStrip(images: item.images)
            if let video = item.video { VideoCard(item: video) }
            if let original = Update(item.raw["orig"]) {
                NavigationLink {
                    PostDetail(item: original)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("@\(original.name)").font(.subheadline.bold()).foregroundStyle(.tint)
                        Text(original.text.or(original.video?.title ?? "查看原动态")).lineLimit(5)
                        if !original.image.isEmpty { Cover(original.image).frame(height: 160).clipShape(.rect(cornerRadius: 10)) }
                    }.frame(maxWidth: .infinity,alignment: .leading).padding(10).background(.quaternary,in: .rect(cornerRadius: 12))
                }.buttonStyle(.plain)
            }
            Divider()
            HStack {
                Button { if signedIn() { reposting = true } } label: {
                    Label(Format.count(item.stat["forward"]["count"].int), systemImage: "arrowshape.turn.up.right")
                }.accessibilityLabel("转发")
                Spacer()
                if !detail {
                    NavigationLink { PostDetail(item: item) } label: {
                        Label(Format.count(item.stat["comment"]["count"].int), systemImage: "bubble.left")
                    }.accessibilityLabel("查看评论")
                    Spacer()
                }
                Button { Task { await react(delete: false) } } label: {
                    Label(Format.count(likes), systemImage: liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                }.disabled(busy).accessibilityLabel(liked ? "取消赞" : "赞")
            }.font(.subheadline).padding(.horizontal, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(Color.paper, in: .rect(cornerRadius: 16))
        .sheet(isPresented: $reposting) { PublishSheet(repost: item.id) {} }
        .sheet(isPresented: $editing) {
            EditPostSheet(id:item.id,original:shownText,pictures:item.pictures,
                          topic:item.topic["id"].int > 0 ? DynamicEditTopic(id:item.topic["id"].int,name:item.topic["name"].text) : nil,
                          voteID:item.voteSummary?.id ?? 0,voteTitle:item.voteSummary?.title ?? "") { edited = $0 }
                .presentationDetents([.medium,.large])
        }
        .problem($failure)
        .confirmationDialog("确定删除这条动态？", isPresented: $deleting) {
            Button("删除动态", role: .destructive) { Task { await react(delete: true) } }
        }
    }
    private func signedIn() -> Bool {
        if library.account == nil { library.showLogin = true; return false }
        return true
    }
    private func react(delete: Bool) async {
        guard !busy, signedIn(), let me = library.account else { return }
        busy = true
        defer { busy = false }
        do {
            if delete {
                guard item.mid == me.id else { return }
                let data = try JSONEncoder().encode(["dyn_id_str":item.id])
                _ = try await Service.shared.sendJSON(.deleteDynamic, params: ["platform":"web"], json: data, user: me.id)
                removed()
            } else {
                try await Service.shared.togglePost(item.id, liked: liked, user: me.id)
                like = !liked
            }
        } catch { failure = error.localizedDescription }
    }
}

// DynamicVoteDialog: the poll card loads its own snapshot and re-reads the
// refreshed payload after a successful vote.
struct VoteCard: View {
    let voteID: Int
    @Environment(Library.self) private var library
    @State private var vote: DynamicVote?
    @State private var selected: Set<Int> = []
    @State private var csrf = ""
    @State private var busy = false
    @State private var failure: String?
    private var now: Double { Date.now.timeIntervalSince1970 }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let vote {
                Text(vote.heading).font(.subheadline.bold())
                Text(DynamicVoteRules.statusLine(vote, now: now)).font(.caption).foregroundStyle(.secondary)
                ForEach(vote.options, id:\.index) { option in
                    Button {
                        selected = DynamicVoteRules.toggle(selected, index: option.index, limit: vote.maxChoices)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected.contains(option.index) ? "largecircle.fill.circle" : "circle")
                            Text(option.text).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer()
                            Text(Format.count(option.count)).font(.caption).foregroundStyle(.secondary)
                        }.contentShape(.rect)
                    }.buttonStyle(.plain)
                     .disabled(vote.ended(now: now) || vote.voted || busy)
                }
                if !vote.voted,!vote.ended(now: now) {
                    Button(busy ? "提交中…" : "投票") { Task { await submit(vote) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || !DynamicVoteRules.canSubmit(vote, selected: selected, now: now, csrf: csrf))
                }
            } else {
                ProgressView().task { await load() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(.quaternary, in: .rect(cornerRadius: 12))
        .problem($failure)
    }
    private func load() async {
        do {
            csrf = await Service.shared.csrf
            guard let loaded = try await Service.shared.dynamicVote(voteID: voteID) else {
                failure = "投票信息为空"
                return
            }
            vote = loaded
            selected = DynamicVoteRules.initialSelection(loaded)
        } catch { failure = error.localizedDescription }
    }
    private func submit(_ current: DynamicVote) async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let request = DynamicVoteRequest.make(voteID: current.voteID, options: selected.sorted(),
                voter: library.account?.id ?? 0, dynamicID: "", anonymous: false, csrf: csrf)
            let updated = try await Service.shared.submitVote(request)
            vote = updated
            selected = DynamicVoteRules.initialSelection(updated)
        } catch { failure = error.localizedDescription }
    }
}

// DynamicCreateRepository.edit: a text-only edit keeps the rest of the card.
private struct EditPostSheet: View {
    let id: String
    let original: String
    let pictures: [DynamicPicture]
    let topic: DynamicEditTopic?
    let voteID: Int
    let voteTitle: String
    let onSaved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library
    @State private var text: String
    @State private var privatePub = false
    @State private var replyOption = 0
    @State private var busy = false
    @State private var failure: String?
    init(id:String,original:String,pictures:[DynamicPicture],topic:DynamicEditTopic? = nil,
         voteID:Int = 0,voteTitle:String = "",onSaved:@escaping (String)->Void) {
        self.id = id
        self.original = original
        self.pictures = pictures
        self.topic = topic
        self.voteID = voteID
        self.voteTitle = voteTitle
        self.onSaved = onSaved
        _text = State(initialValue: original)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("正文") {
                    TextField("写点什么",text:$text,axis:.vertical).lineLimit(6...14)
                }
                if !pictures.isEmpty {
                    Section { Text("保存时会保留这 \(pictures.count) 张图片").font(.footnote).foregroundStyle(.secondary) }
                }
                Section("发布选项") {
                    Toggle("仅自己可见", isOn: $privatePub)
                    Picker("评论设置", selection: $replyOption) {
                        Text("开放评论").tag(0)
                        Text("关闭评论").tag(1)
                        Text("精选评论").tag(2)
                    }
                }
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("编辑动态").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement:.confirmationAction) {
                    Button(busy ? "保存中…" : "保存") { Task { await save() } }
                        .disabled(busy || text.trimmed.isEmpty || (text.trimmed == original.trimmed && !privatePub && replyOption == 0))
                }
            }
        }
    }
    private func save() async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let value = text.trimmed
            let option: DynamicEditOption? = (privatePub || replyOption != 0)
                ? DynamicEditOption(privatePub: privatePub ? 1 : nil,
                                    closeComment: replyOption == 1 ? 1 : nil,
                                    upChooseComment: replyOption == 2 ? 1 : nil) : nil
            try await Service.shared.editDynamic(dynamicID:id,text:value,title:"",
                                                 csrf:await Service.shared.csrf,
                                                 mid:library.account?.id ?? 0,
                                                 pictures:pictures,
                                                 topic:topic,option:option,voteID:voteID,voteTitle:voteTitle)
            onSaved(value)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

struct PublishSheet: View {
    var repost: String? = nil
    let done: () -> Void
    @Environment(\.dismiss) private var close
    @Environment(Library.self) private var library
    @State private var draft = ""
    @State private var title = ""
    @State private var pictures = PictureDraft()
    @State private var request:Task<Void,Never>?
    @State private var closed = false
    @State private var sending = false
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if repost == nil {
                        TextField("标题（选填，最多 20 字）",text:$title)
                            .onChange(of:title) { title = String(title.prefix(20)) }
                    }
                    TextField(repost == nil ? "分享新鲜事" : "说说你的想法", text: $draft, axis: .vertical).lineLimit(6...14)
                    if repost == nil {
                        PicturePicker(draft:pictures,use:.dynamic)
                        Toggle("关闭评论", isOn:$closed)
                    }
                    if sending { ProgressView("正在提交") }
                } footer: { Text("将以 \(library.account?.name ?? "") 的身份公开发布。") }
            }.disabled(sending).navigationTitle(repost == nil ? "发布动态" : "转发动态").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { close() }.disabled(sending) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(repost == nil ? "发布" : "转发") {
                            guard let me = library.account, !sending else { return }
                            sending = true
                            request = Task {
                                defer { sending = false }
                                do {
                                    let images = try pictures.snapshot(for:me.id)
                                    try await Service.shared.publish(draft,user:me.id,repost:repost,closed:closed,title:title,photos:images)
                                    guard library.account?.id == me.id,!Task.isCancelled else { return }
                                    pictures.clear()
                                    done(); close()
                                } catch { failure = error.localizedDescription }
                            }
                        }.disabled(sending || pictures.loading || (repost == nil && draft.trimmed.isEmpty && pictures.photos.isEmpty))
                    }
                }.problem($failure)
        }.interactiveDismissDisabled(sending || !draft.isEmpty || !title.isEmpty || !pictures.photos.isEmpty)
        .onChange(of:library.account?.id) { request?.cancel(); pictures.clear(); close() }
        .onDisappear { request?.cancel() }
    }
}
