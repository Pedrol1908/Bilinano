// GPL-3.0 · BiliPai CommentRepository and CommentDetailScreen.
import SwiftUI

struct PictureStrip: View {
    let images: [String]
    @State private var selection: Int?
    var body: some View {
        if !images.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: min(3,images.count)), spacing: 4) {
                ForEach(images.indices, id: \.self) { index in
                    Button { selection = index } label: {
                        Cover(images[index], symbol: "photo").aspectRatio(images.count == 1 ? 1.6 : 1, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 9))
                    }.buttonStyle(.plain)
                }
            }.fullScreenCover(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    TabView(selection: Binding(get: { selection ?? 0 }, set: { selection = $0 })) {
                        ForEach(images.indices, id: \.self) { index in
                            AsyncImage(url: images[index].secureURL) { phase in
                                switch phase {
                                case .success(let image): image.resizable().scaledToFit()
                                case .failure: Image(systemName: "exclamationmark.triangle")
                                default: ProgressView().tint(.white)
                                }
                            }.tag(index)
                        }
                    }.tabViewStyle(.page)
                    Button { selection = nil } label: { Image(systemName: "xmark.circle.fill").font(.title).padding() }
                        .accessibilityLabel("关闭")
                }.foregroundStyle(.white)
            }
        }
    }
}

// One hot-comment cursor per confirmed video and account. The initial request
// can outlive a tab change, but never feeds a reply thread or a different sort.
@MainActor final class VideoCommentPage {
    let subject:Subject
    let session:HistoryScope
    let page = CursorPage<Remark>()
    init(aid:Int,session:HistoryScope) {
        self.subject = Subject(id:String(aid),type:1)
        self.session = session
    }
    func load() async {
        guard !Task.isCancelled,!page.started,!page.busy,page.error == nil else { return }
        await page.fetch(false) { try await Service.shared.comments(subject,root:nil,sort:1,cursor:$0) }
    }
}

struct Discussion: View {
    let subject: Subject
    var root: Remark? = nil
    var highlighted: Remark? = nil
    @State private var removedHighlight = false
    var seek: ((Double)->Void)? = nil
    var initial:VideoCommentPage? = nil
    @AppStorage("commentRep") private var rep = false
    @State private var pins: [Wire] = []
    @State private var hiddenIDs = Set<String>()
    @State private var expanded = false
    @Environment(Library.self) private var library
    @State private var page = CursorPage<Remark>()
    @State private var sort = 1
    @State private var target: Remark?
    @State private var draft = ""
    @State private var pictures = PictureDraft()
    @State private var syncDynamic = false
    @State private var publishing:Task<Void,Never>?
    @State private var working = false
    @State private var failure: String?
    @State private var removing: Remark?
    @FocusState private var editing: Bool
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if let root {
                Text(root.name).font(.subheadline.bold())
                Text(root.text).textSelection(.enabled)
                PictureStrip(images: root.pictures)
                Divider()
            }
            HStack {
                Text(root == nil ? "评论" : "回复").font(.headline)
                Spacer()
                Picker("排序", selection: $sort) {
                    Text("最热").tag(1); Text("最新").tag(0)
                    if root == nil { Text("回复最多").tag(2) }
                }.pickerStyle(.menu)
            }
            composer
            if let highlighted,!removedHighlight {
                VStack(alignment:.leading,spacing:8) {
                    Label("定位到的回复",systemImage:"scope").font(.caption).foregroundStyle(.tint)
                    row(page.items.first(where:{ $0.id == highlighted.id }) ?? highlighted)
                }.padding(12).background(Color.accentColor.opacity(0.09),in:.rect(cornerRadius:12))
            }
            if rep && !pins.isEmpty, let seek {
                GroupBox("热评指路速览") {
                    ForEach(pins.indices,id:\.self) { idx in
                        let second = max(0,pins[idx]["timeSec"].int)
                        Button { seek(Double(second)) } label: {
                            HStack { Text(Format.clock(second)).monospacedDigit(); Text(pins[idx]["label"].text).lineLimit(1); Spacer() }
                        }.font(.subheadline)
                    }
                }
            }
            if rep && !hiddenIDs.isEmpty {
                Button(expanded ? "收起抽奖评论" : "展开 \(hiddenIDs.count) 条折叠评论") { expanded.toggle() }.font(.caption)
            }
            ForEach(page.items.filter { $0.id != highlighted?.id && (!rep || expanded || !hiddenIDs.contains($0.id)) }) { item in
                row(item)
                Divider()
            }
            CursorFooter(page: page, empty: "暂无评论", load: load)
        }
        .padding(14)
        .task(id: "\(subject.type)-\(subject.id)-\(sort)-\(root?.id ?? "")") {
            if let initial,sort == 1,root == nil,highlighted == nil,
               initial.subject == subject,initial.session == library.historyScope {
                page = initial.page
                await initial.load()
            } else {
                page = CursorPage()
                await load(true)
            }
        }
        .task(id: rep && root == nil ? page.items.map(\.id) : []) {
            pins = []; hiddenIDs = []; expanded = false
            guard rep, root == nil, !page.items.isEmpty else { return }
            let items = page.items.prefix(250).map { ["rpid":$0.id,"content":String($0.text.prefix(1500))] }
            if let result = try? await ScriptRuntime.cookbook("comment-rep",handler:"enhanceComments",input:["comments":items]), !Task.isCancelled {
                pins = result["pinnedCard"]["timestamps"].list
                hiddenIDs = Set(result["foldRpids"].list.map(\.text))
            }
        }
        .problem($failure)
        .onChange(of:library.account?.id) {
            publishing?.cancel(); pictures.clear(); syncDynamic = false; draft = ""; target = nil
        }
        .onDisappear { publishing?.cancel() }
        .confirmationDialog("删除这条评论？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("删除评论", role: .destructive) { Task { await change(item, action: .deleteReply) } }
        }
    }
    private var composer: some View {
        VStack(alignment: .leading) {
            if let target {
                HStack {
                    Text("回复 @\(target.name)").lineLimit(1).font(.caption)
                    Spacer()
                    Button("取消回复") { self.target = nil }.font(.caption)
                }
            }
            if library.account != nil {
                PicturePicker(draft:pictures,use:.comment)
                if root == nil && target == nil && (editing || !draft.trimmed.isEmpty || !pictures.photos.isEmpty) {
                    Toggle("同时公开发布到动态",isOn:$syncDynamic).font(.footnote)
                }
            }
            HStack(alignment: .bottom) {
                TextField("写下评论", text: $draft, axis: .vertical).lineLimit(1...6)
                    .textFieldStyle(.roundedBorder).focused($editing)
                Button("发布") { publishing = Task { await post() } }.buttonStyle(.borderedProminent)
                    .disabled(working || pictures.loading || (draft.trimmed.isEmpty && pictures.photos.isEmpty))
            }
        }.disabled(working)
    }
    private func row(_ item: Remark) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let profile = Media.author(item.mid, item.name, item.face) {
                NavigationLink(value: profile) {
                    Cover(item.face, symbol: "person.fill").frame(width: 36, height: 36).clipShape(Circle())
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(item.name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(item.text).font(.body).textSelection(.enabled)
                PictureStrip(images: item.pictures)
                HStack(spacing: 15) {
                    Text(item.date).lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    Button { Task { await change(item, action: .likeReply) } } label: {
                        Label(Format.count(item.likes), systemImage: item.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                    Button { Task { await change(item, action: .hateReply) } } label: {
                        Image(systemName: item.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    }.accessibilityLabel("踩")
                    if root != nil {
                        Button("回复") { target = item; editing = true }
                    } else {
                        NavigationLink("回复") { thread(item) }
                    }
                    if item.mid == library.account?.id {
                        Button(role: .destructive) { removing = item } label: { Image(systemName: "trash") }.accessibilityLabel("删除")
                    }
                }.font(.caption).disabled(working)
                if root == nil && (item.replies > 0 || !item.snippets.isEmpty) {
                    NavigationLink {
                        thread(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(item.snippets.enumerated()), id: \.offset) { _, snippet in
                                Text(snippet).lineLimit(2).foregroundStyle(.primary)
                            }
                            Text("查看 \(max(item.replies,item.snippets.count)) 条回复 ›").foregroundStyle(.tint)
                        }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10).background(.quaternary, in: .rect(cornerRadius: 10))
                    }.buttonStyle(.plain)
                }
            }
        }
    }
    private func thread(_ item: Remark) -> some View {
        ScrollView { Discussion(subject: subject, root: item) }
            .navigationTitle("评论详情").navigationBarTitleDisplayMode(.inline)
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset) { try await Service.shared.comments(subject, root: root?.id, sort: sort, cursor: $0) }
    }
    private func post() async {
        guard let me = library.account else { library.showLogin = true; return }
        guard !working,!pictures.loading, !draft.trimmed.isEmpty || !pictures.photos.isEmpty else { return }
        working = true
        let message = draft
        defer { working = false }
        do {
            let imageList = try pictures.snapshot(for:me.id)
            let uploads = try await Service.shared.upload(imageList,for:.comment,user:me.id)
            try Task.checkCancellation()
            let params = subject.post(message,root:root?.id,parent:target?.id ?? root?.id,
                                      pictures:try UploadedPicture.comments(uploads),sync:syncDynamic)
            let data = try await Service.shared.owned(.addReply,params,user:me.id)
            guard library.account?.id == me.id,!Task.isCancelled else { return }
            pictures.clear(); syncDynamic = false
            if draft == message { draft = "" }
            editing = false; target = nil
            if let fresh = Remark(data["reply"]) {
                if fresh.mid == library.account?.id && UserDefaults.standard.bool(forKey:"logComments") {
                    library.saveReceipt(PostReceipt(id:fresh.id,oid:subject.id,type:subject.type,root:root?.id ?? fresh.id,
                                                    text:fresh.text,when:Int(Date.now.timeIntervalSince1970)))
                }
                page.items.removeAll { $0.id == fresh.id }; page.items.insert(fresh, at: 0)
            } else { await load(true) }
        } catch { failure = error.localizedDescription }
    }
    private func change(_ item: Remark, action: Endpoint) async {
        guard let me = library.account else { library.showLogin = true; return }
        guard !working else { return }
        working = true
        defer { working = false }
        let deleting = action.url == Endpoint.deleteReply.url
        let positive = action.url == Endpoint.likeReply.url
        let enable = positive ? !item.liked : !item.disliked
        var params = subject.fields
        params["rpid"] = item.id
        if !deleting { params["action"] = enable ? "1" : "0" }
        do {
            _ = try await Service.shared.owned(action,params,user:me.id)
            guard library.account?.id == me.id else { return }
            if deleting {
                if highlighted?.id == item.id { removedHighlight = true }
                page.items.removeAll { $0.id == item.id }
                if target?.id == item.id { target = nil }
                return
            }
            var copy = item
            if positive { copy.liked = enable; copy.disliked = false }
            else { copy.disliked = enable; copy.liked = false }
            copy.likes = max(0, item.likes + (copy.liked ? 1 : 0) - (item.liked ? 1 : 0))
            if let i = page.items.firstIndex(where:{ $0.id == item.id }) { page.items[i] = copy }
            else if highlighted?.id == item.id { page.items.insert(copy,at:0) }
        } catch { failure = error.localizedDescription }
    }
}
