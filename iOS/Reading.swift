// GPL-3.0 · BiliPai SearchRepository, ArticleRepository, ArticleCollectionScreen.
import SwiftUI
import SafariServices

struct ReadingSearch: View {
    var initial = ""
    @State private var input = ""
    @State private var query = ""
    @State private var topic = false
    var body: some View {
        VStack {
            Picker("搜索类型",selection:$topic) {
                Text("专栏").tag(false); Text("话题").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal)
            if query.isEmpty { ContentUnavailableView("搜索专栏与话题",systemImage:"magnifyingglass") }
            else { ReadingFeed(source:.search(query,topic)).id("\(query)-\(topic)") }
        }
        .navigationTitle("专栏与话题").navigationBarTitleDisplayMode(.inline).toolbar(.visible,for:.navigationBar)
        .searchable(text:$input,placement:.navigationBarDrawer(displayMode:.always), prompt:"输入关键词")
        .onSubmit(of:.search) { query = input.trimmed }
        .task { if query.isEmpty { input = initial; query = initial } }
    }
}

struct ReadingFeed: View {
    enum Source { case search(String,Bool), author(Int), songs(Int), collection(Int) }
    let source: Source
    private struct Entry: Identifiable {
        let id: Int
        let title,cover,subtitle: String
        init?(_ data: Wire) {
            id = Int(data.first("tp_id","id")) ?? 0
            guard id > 0 else { return nil }
            title = data["title"].text.plain
            cover = data.first("cover","banner_url").or(data["cover"]["url"].text).or(data["image_urls"].list.first?.text ?? "")
            subtitle = data.first("description","desc","intro","summary","author","uname").plain
        }
    }
    @State private var page = CursorPage<Entry>()
    var body: some View {
        List {
            ForEach(page.items) { row in
                NavigationLink {
                    switch source {
                    case .search(_,true): Timeline(source:.topic(row.id)).navigationTitle(row.title)
                    case .songs: SongPage(id:row.id)
                    default: ArticlePage(id:row.id)
                    }
                } label: {
                    HStack(spacing:10) {
                        if !row.cover.isEmpty { Cover(row.cover,symbol:"photo").frame(width:80,height:66).clipShape(.rect(cornerRadius:10)) }
                        VStack(alignment:.leading,spacing:5) {
                            Text(row.title).font(.headline).lineLimit(2)
                            if !row.subtitle.isEmpty { Text(row.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                    }.padding(.vertical,6)
                }
            }
            CursorFooter(page:page,load:load)
        }.listStyle(.plain).task { if !page.started { await load(true) } }.refreshable { await load(true) }
    }
    private func load(_ reset:Bool) async {
        await page.fetch(reset) { cursor in
            let n = Int(cursor["pn"] ?? "1") ?? 1
            var next: [String:String]? = ["pn":String(n+1)]
            let items: [Wire]
            switch source {
            case .search(let word,let topic):
                let data = try await Service.shared.request(topic ? .searchTopic : .searchArticle,
                    ["search_type":topic ? "topic" : "article","keyword":word,"page":String(n),"page_size":"20","order":""],signed:true)
                items = data["result"].list
                if data["numPages"].int <= n { next = nil }
            case .author(let id):
                let data = try await Service.shared.request(.getSpaceArticleList,
                    ["mid":String(id),"pn":String(n),"ps":"30","sort":"publish_time","offset":cursor["offset"] ?? ""],signed:true)
                items = data["lists"].list
                if data["has_more"].yes { next?["offset"] = data["offset"].text } else { next = nil }
            case .songs(let id):
                let data = try await Service.shared.request(.getSpaceAudioList,["uid":String(id),"pn":String(n),"ps":"30","order":"1","jsonp":"jsonp"])
                items = data["data"].list
                if n >= data["pageCount"].int { next = nil }
            case .collection(let id):
                items = try await Service.shared.request(.getCollection,["id":String(id),"web_location":"333.1400"])["articles"].list
                next = nil
            }
            return Batch(items:items.compactMap(Entry.init), next:items.isEmpty ? nil : next)
        }
    }
}
struct WebPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context:Context) -> SFSafariViewController { SFSafariViewController(url:url) }
    func updateUIViewController(_ uiViewController:SFSafariViewController,context:Context) {}
}

struct ArticlePage: View {
    let id: Int
    @Environment(Library.self) private var library
    @State private var web = false
    @State private var liked = false
    @State private var favorite = false
    @State private var ready = false
    @State private var busy = false
    @State private var message: String?
    private var link: URL { URL(string:"https://www.bilibili.com/read/cv\(id)")! }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:15) {
                RemoteBlock(api:.getArticleView,params:["id":String(id),"gaia_source":"main_web","web_location":"333.976"],signed:true) { item in
                    bodyContent(item)
                }
                Button("在官方网页阅读完整排版") { web = true }
                HStack(spacing:24) {
                    Button { Task { await act(like:true) } } label: {
                        Label(liked ? "已赞" : "点赞",systemImage:liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                    Button { Task { await act(like:false) } } label: {
                        Label(favorite ? "已收藏" : "收藏",systemImage:favorite ? "star.fill" : "star")
                    }
                }.disabled(busy || (!ready && library.account != nil))
                Divider()
                Discussion(subject:Subject(id:String(id),type:12))
            }.padding().frame(maxWidth:760)
        }.navigationTitle("专栏").navigationBarTitleDisplayMode(.inline)
            .avoidAudioBar()
            .toolbar { ShareLink(item:link) }
            .sheet(isPresented:$web) { WebPage(url:link).ignoresSafeArea() }
            .problem($message)
            .task {
                guard library.account != nil else { return }
                if let data = try? await Service.shared.request(.getArticleInfo,["id":String(id),"mobi_app":"pc","from":"web","gaia_source":"main_web"],signed:true) {
                    liked = data["like"].yes; favorite = data["favorite"].yes; ready = true
                }
            }
    }
    @ViewBuilder private func bodyContent(_ data: Wire) -> some View {
        let author = data["author"]
        Text(data["title"].text.plain).font(.title2.bold())
        if let user = Media.author(author["mid"].int,author["name"].text,author["face"].text) {
            NavigationLink(user.name,value:user)
        }
        if data["list"]["id"].int > 0 {
            let title = data["list"]["name"].text.or("文集")
            NavigationLink(title) { ReadingFeed(source:.collection(data["list"]["id"].int)).navigationTitle(title) }
        }
        let gallery = data["image_urls"].list.map(\.text)
        PictureStrip(images:Array(gallery.prefix(9)))
        let article = data["content"].text.replacingOccurrences(of:"</p>",with:"\n\n")
            .replacingOccurrences(of:"<br>",with:"\n").plain
        let blocks = data["ops"].list.map { $0["insert"].text }.joined().trimmed
        Text(blocks.or(article).or(data["summary"].text.plain)).lineSpacing(7).textSelection(.enabled)
    }
    private func act(like:Bool) async {
        guard let me = library.account else { library.showLogin = true; return }
        guard !busy && ready else { return }
        busy = true; defer { busy = false }
        do {
            if like {
                _ = try await Service.shared.owned(.likeArticle,["id":String(id),"type":liked ? "2" : "1"],user:me.id)
                liked.toggle()
            } else {
                _ = try await Service.shared.owned(favorite ? .removeFavorite : .addFavorite,["id":String(id)],user:me.id)
                favorite.toggle()
            }
        } catch { message = error.localizedDescription }
    }
}
