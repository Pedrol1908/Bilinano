// GPL-3.0 · BiliPai CommentRepository and CommentDetailScreen.
import SwiftUI

struct PictureStrip: View {
    let images: [String]
    var replyAspect: Double? = nil
    @State private var selection: Int?
    var body: some View {
        if !images.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: replyAspect == nil ? min(3,images.count) : ReplyMedia.columns(images.count)), spacing: 4) {
                ForEach(images.indices, id: \.self) { index in
                    Button { selection = index } label: {
                        Cover(images[index], symbol: "photo").aspectRatio(images.count == 1 ? (replyAspect ?? 1.6) : 1, contentMode: .fit)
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
    var duration = 0
    @State private var openedThread: Remark?
    @AppStorage("commentRep") private var rep = false
    @AppStorage(LocalCommentRules.storage) private var commentRules = Data()
    @State private var undo: LocalCommentRules.Edit?
    @State private var showRules = false
    @State private var keyword: String?
    @State private var showKeyword = false
    @State private var enhancedIDs: [String] = []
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
        let filter = LocalCommentFilter(LocalCommentRules.read(commentRules))
        let visible = page.items.filter { !filter.blocks($0.content) }
        let ids = rep && root == nil ? visible.map(\.id) : []
        let hidden = page.items.count - visible.count
        LazyVStack(alignment: .leading, spacing: 16) {
            if let root {
                if filter.blocks(root.content,root:true) {
                    placeholder
                } else {
                    Text(root.name).font(.subheadline.bold())
                    ReplyMessage(content:root.text,duration:duration,seek:seek)
                    PictureStrip(images:root.pictures,replyAspect:root.singleAspect)
                }
                Divider()
            }
            HStack {
                Text(root == nil ? "评论" : "回复").font(.headline)
                Spacer()
                Button { showRules = true } label: {
                    Image(systemName:"line.3.horizontal.decrease.circle").frame(width:34,height:34)
                }.accessibilityLabel("评论屏蔽")
                Picker("排序", selection: $sort) {
                    Text("最热").tag(1); Text("最新").tag(0)
                    if root == nil { Text("回复最多").tag(2) }
                }.pickerStyle(.menu)
            }
            if hidden > 0 {
                Button("本页隐藏了 \(hidden) 条评论，管理规则") { showRules = true }
                    .font(.footnote).foregroundStyle(.secondary)
            }
            composer
            if let highlighted,!removedHighlight {
                VStack(alignment:.leading,spacing:8) {
                    Label("定位到的回复",systemImage:"scope").font(.caption).foregroundStyle(.tint)
                    let match = page.items.first(where:{ $0.id == highlighted.id }) ?? highlighted
                    if filter.blocks(match.content) { placeholder }
                    else { row(match,filter:filter) }
                }.padding(12).background(Color.accentColor.opacity(0.09),in:.rect(cornerRadius:12))
            }
            if rep && enhancedIDs == ids && !pins.isEmpty, let seek {
                GroupBox("热评指路速览") {
                    ForEach(pins.indices,id:\.self) { idx in
                        let second = max(0,pins[idx]["timeSec"].int)
                        Button { seek(Double(second)) } label: {
                            HStack { Text(Format.clock(second)).monospacedDigit(); Text(pins[idx]["label"].text).lineLimit(1); Spacer() }
                        }.font(.subheadline)
                    }
                }
            }
            if rep && enhancedIDs == ids && !hiddenIDs.isEmpty {
                Button(expanded ? "收起抽奖评论" : "展开 \(hiddenIDs.count) 条折叠评论") { expanded.toggle() }.font(.caption)
            }
            ForEach(visible.filter { $0.id != highlighted?.id && (!rep || enhancedIDs != ids || expanded || !hiddenIDs.contains($0.id)) }) { item in
                row(item,filter:filter)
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
        .task(id:ids) {
            pins = []; hiddenIDs = []; expanded = false; enhancedIDs = []
            guard rep,root == nil,!visible.isEmpty else { return }
            let items = visible.prefix(250).map { ["rpid":$0.id,"content":String($0.text.prefix(1500))] }
            if let result = try? await ScriptRuntime.cookbook("comment-rep",handler:"enhanceComments",input:["comments":items]), !Task.isCancelled {
                pins = result["pinnedCard"]["timestamps"].list
                hiddenIDs = Set(result["foldRpids"].list.map(\.text))
                enhancedIDs = ids
            }
        }
        .sheet(item:$openedThread) { item in
            NavigationStack {
                ScrollView {
                    Discussion(subject:subject,root:item,seek:{ time in
                        openedThread = nil
                        seek?(time)
                    },duration:duration)
                }
                .navigationTitle("评论详情").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("完成") { openedThread = nil } }
                }.destinations()
            }
            .presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$showRules) {
            NavigationStack {
                CommentBlockSettings().toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("完成") { showRules = false } }
                }
            }
        }
        .onChange(of:commentRules) {
            if let target,LocalCommentFilter(LocalCommentRules.read(commentRules)).blocks(target.content) { self.target = nil }
        }
        .alert("屏蔽正文关键词",isPresented:$showKeyword) {
            TextField("按原文匹配",text:Binding(get:{keyword ?? ""},set:{keyword = $0}))
            Button("取消",role:.cancel) { keyword = nil }
            Button("添加") { add(.keyword,keyword ?? ""); keyword = nil }
        }
        .alert("已添加本地评论规则",isPresented:Binding(get:{undo != nil},set:{ if !$0 { undo = nil } }),presenting:undo) { change in
            Button("撤销") {
                var current = LocalCommentRules.read(commentRules)
                if current.undo(change),let bytes = try? JSONEncoder().encode(current) { commentRules = bytes }
            }
            Button("好",role:.cancel) {}
        } message: { change in
            Text(change.added.kind.title + " · " + change.added.value)
        }
        .problem($failure)
        .onChange(of:library.account?.id) {
            publishing?.cancel(); pictures.clear(); syncDynamic = false; draft = ""; target = nil; openedThread = nil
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
    private var placeholder:some View {
        Button("此评论已在本机屏蔽，管理规则") { showRules = true }
            .font(.footnote).foregroundStyle(.secondary)
    }
    private func add(_ kind:CommentMatch,_ value:String) {
        var current = LocalCommentRules.read(commentRules)
        guard let edit = current.add(kind,value),let bytes = try? JSONEncoder().encode(current) else {
            failure = "规则已存在或格式不正确"
            return
        }
        commentRules = bytes
        undo = edit
    }
    @ViewBuilder private func blockActions(_ item:Remark) -> some View {
        if item.mid > 0 { Button("屏蔽该 UID") { add(.author,String(item.mid) + " " + item.name) } }
        if !item.content.name.trimmed.isEmpty {
            Button("屏蔽完整昵称") { add(.exactNickname,item.content.name) }
            Button("屏蔽昵称包含该名称的用户") { add(.nickname,item.content.name) }
        }
        Button("屏蔽正文关键词…") { keyword = String(item.text.prefix(160)); showKeyword = true }
        Button("管理屏蔽规则") { showRules = true }
    }
    private func row(_ item:Remark,filter:LocalCommentFilter) -> some View {
        let snippets = item.snippets.filter { !filter.blocks($0) }.prefix(2)
        return HStack(alignment: .top, spacing: 10) {
            if let profile = Media.author(item.mid, item.name, item.face) {
                NavigationLink(value: profile) {
                    Cover(item.face, symbol: "person.fill").frame(width: 36, height: 36).clipShape(Circle())
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(item.name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Menu { blockActions(item) } label: {
                        Image(systemName:"ellipsis").frame(width:30,height:24)
                    }.accessibilityLabel("评论屏蔽操作")
                }
                ReplyMessage(content:item.text,duration:duration,seek:seek).font(.body)
                PictureStrip(images:item.pictures,replyAspect:item.singleAspect)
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
                        replies(item) { Text("回复") }
                    }
                    if item.mid == library.account?.id {
                        Button(role: .destructive) { removing = item } label: { Image(systemName: "trash") }.accessibilityLabel("删除")
                    }
                }.font(.caption).disabled(working)
                if root == nil && (item.replies > 0 || !item.snippets.isEmpty) {
                    replies(item) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(snippets.enumerated()), id: \.offset) { _, snippet in
                                Text(snippet.name + "  " + snippet.body).lineLimit(2).foregroundStyle(.primary)
                            }
                            Text("查看 \(max(item.replies,item.snippets.count)) 条回复 ›").foregroundStyle(.tint)
                        }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10).background(.quaternary, in: .rect(cornerRadius: 10))
                    }.buttonStyle(.plain)
                }
            }
        }.contextMenu { blockActions(item) }
    }
    @ViewBuilder private func replies<Label:View>(_ item:Remark,@ViewBuilder label:() -> Label) -> some View {
        if seek != nil { Button { openedThread = item } label: { label() } }
        else { NavigationLink { thread(item) } label: { label() } }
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

private struct ReplyMessage: View {
    let content:String
    let duration:Int
    let seek:((Double)->Void)?
    private var linked:AttributedString {
        var result = AttributedString()
        var from = content.startIndex
        for marker in ReplyMedia.moments(content,limit:duration) {
            result.append(AttributedString(String(content[from..<marker.range.lowerBound])))
            var segment = AttributedString(String(content[marker.range]))
            segment.link = URL(string:"bilipai-time://seek/" + String(marker.seconds))
            result.append(segment)
            from = marker.range.upperBound
        }
        result.append(AttributedString(String(content[from...])))
        return result
    }
    var body: some View {
        if let seek,duration > 0 {
            Text(linked).textSelection(.enabled)
                .environment(\.openURL,OpenURLAction { url in
                    guard url.scheme == "bilipai-time",url.host == "seek",
                          let seconds = Int(url.lastPathComponent),(0...duration).contains(seconds) else { return .discarded }
                    seek(Double(seconds))
                    return .handled
                })
        } else { Text(content).textSelection(.enabled) }
    }
}
