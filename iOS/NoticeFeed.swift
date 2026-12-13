// GPL-3.0 · BiliPai message center, received likes and contact pages
import SwiftUI

private enum MailRoute:Hashable {
    case likes(Notice), profile(Media), comment(CommentAnchor), video(NoticeDestination), message(Conversation)
    @ViewBuilder func page(owner:Int) -> some View {
        switch self {
        case .likes(let notice): LikeDetail(row:notice,owner:owner)
        case .comment(let anchor): LocatedDiscussion(anchor:anchor)
        case .profile(let person): CatalogPage(parent:person)
        case .video(let destination): NoticeVideo(destination:destination)
        case .message(let chat): Chat(chat:chat)
        }
    }
}

struct Notices:View {
    let box:Mailbox
    let owner:Int
    @Environment(Library.self) private var library
    @State private var page = CursorPage<Notice>()
    @State private var route:MailRoute?
    @State private var pending:Notice?
    @State private var toggle = false
    @State private var working = false
    @State private var failure:String?
    @State private var unreadCursor:Int?

    var body:some View {
        List {
            if let cursor = unreadCursor {
                Button("未能同步已读，点此重试") { Task { await mark(cursor) } }.disabled(working || page.busy)
            }
            if box == .like {
                let latest = page.items.filter(\.latest)
                let total = page.items.filter { !$0.latest }
                if !latest.isEmpty { Section("最新") { rows(latest) } }
                if !total.isEmpty { Section("累计") { rows(total) } }
            } else { rows(page.items) }
            CursorFooter(page:page,load:load).disabled(working)
        }
        .navigationTitle(box.rawValue).listStyle(.plain)
        .navigationDestination(item:$route) { $0.page(owner:owner) }
        .task { if !page.started { await load(true) } }
        .refreshable { await load(true) }
        .problem($failure)
        .confirmationDialog(toggle ? "更改此条内容的点赞提醒？" : "删除这条通知？",
                            isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),
                            titleVisibility:.visible,presenting:pending) { row in
            if toggle {
                Button(row.muted ? "开启提醒":"关闭提醒") { Task { await change(row,preference:true) } }
            } else {
                Button("删除通知",role:.destructive) { Task { await change(row,preference:false) } }
            }
        } message: { row in Text(row.title.or(row.content).or(row.author)) }
    }
    private func rows(_ items:[Notice]) -> some View {
        ForEach(items) { row in
            NoticeCell(row:row,route:$route)
                .swipeActions(allowsFullSwipe:false) { actions(row) }
                .contextMenu { actions(row) }
        }
    }
    @ViewBuilder private func actions(_ row:Notice) -> some View {
        if row.serverID > 0 {
            Button("删除",role:.destructive) { toggle = false; pending = row }.disabled(working || page.busy)
            if row.box == .like {
                Button(row.muted ? "开启提醒":"关闭提醒") { toggle = true; pending = row }
                    .tint(.orange).disabled(working || page.busy)
            }
        }
    }
    private func load(_ reset:Bool) async {
        guard !working,!page.busy,library.account?.id == owner else { return }
        await page.fetch(reset) { try await Service.shared.notifications(box,cursor:$0,user:owner) }
        guard !Task.isCancelled,reset,page.started,page.error == nil else { return }
        if box == .system {
            unreadCursor = nil
            if let cursor = page.items.first?.cursor,cursor > 0 { await mark(cursor) }
        }
    }
    private func mark(_ cursor:Int) async {
        guard !working,!page.busy,library.account?.id == owner else { return }
        working = true
        defer { working = false }
        do {
            try await Service.shared.readNotices(to:cursor,user:owner)
            unreadCursor = nil
        } catch { unreadCursor = cursor }
    }
    private func change(_ row:Notice,preference:Bool) async {
        guard !working,!page.busy,library.account?.id == owner,
              let current = page.items.first(where:{ $0.id == row.id }),current.muted == row.muted else { return }
        working = true
        defer { working = false }
        do {
            if preference {
                let fields = try row.preference(mute:!row.muted)
                _ = try await Service.shared.owned(.setFeedNotice,fields,user:owner)
                guard library.account?.id == owner else { return }
                for index in page.items.indices where page.items[index].serverID == row.serverID {
                    page.items[index].muted = !row.muted
                }
            } else {
                try await Service.shared.deleteNotice(row,user:owner)
                if library.account?.id == owner { page.items.removeAll { $0.id == row.id } }
            }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct NoticeCell:View {
    let row:Notice
    @Binding var route:MailRoute?
    var body:some View {
        HStack(alignment:.top,spacing:10) {
            if let person = row.profile {
                Button { route = .profile(person) } label: {
                    Cover(row.face,symbol:"person.fill").frame(width:40,height:40).clipShape(Circle())
                }.buttonStyle(.plain).accessibilityLabel("查看\(person.name)的空间")
            }
            VStack(alignment:.leading,spacing:7) {
                if !row.author.isEmpty {
                    HStack {
                        Text(row.author).font(.subheadline.bold())
                        if row.muted { Image(systemName:"bell.slash").accessibilityLabel("已关闭提醒") }
                    }
                }
                if !row.title.isEmpty { Text(row.title).font(.headline) }
                if !row.content.isEmpty {
                    if row.box == .system { Text(NoticeText.parse(row.content)).textSelection(.enabled) }
                    else { Text(row.content).textSelection(.enabled) }
                }
                if !row.quote.isEmpty {
                    Text(row.quote).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                        .padding(.horizontal,10).padding(.vertical,6).background(.quaternary,in:.rect(cornerRadius:8))
                }
                Text(row.time).font(.caption).foregroundStyle(.secondary)
                HStack(spacing:14) {
                    if row.box == .like { Button("点赞详情") { route = .likes(row) } }
                    if let anchor = row.destination.comment { Button("定位评论") { route = .comment(anchor) } }
                    if row.destination.canPlay {
                        Button(row.destination.second != nil ? "定位弹幕":"打开视频") { route = .video(row.destination) }
                    } else if let url = row.url { Link("查看原文",destination:url) }
                }.font(.subheadline).buttonStyle(.borderless)
            }
        }.padding(.vertical,5)
    }
}

private struct LikeDetail:View {
    let row:Notice
    let owner:Int
    @State private var page = CursorPage<LikeRecord>()
    var body:some View {
        List {
            if let anchor = row.destination.comment {
                NavigationLink("定位评论") { LocatedDiscussion(anchor:anchor) }
            }
            if let url = row.url { Link(row.title.or("查看原文"),destination:url) }
            else if !row.title.isEmpty { Text(row.title).font(.headline) }
            ForEach(page.items) { user in
                NavigationLink { CatalogPage(parent:user.profile) } label: {
                    HStack(spacing:12) {
                        Cover(user.profile.avatar,symbol:"person.fill").frame(width:42,height:42).clipShape(Circle())
                        VStack(alignment:.leading,spacing:4) {
                            Text(user.profile.name).font(.body)
                            Text(user.time).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            CursorFooter(page:page,empty:"暂无点赞记录",load:load)
        }.navigationTitle("点赞详情")
        .task { if !page.started { await load(true) } }.refreshable { await load(true) }
    }
    private func load(_ reset:Bool) async {
        guard !page.busy else { return }
        let count = page.items.count
        await page.fetch(reset) { try await Service.shared.likes(row.serverID,cursor:$0,user:owner) }
        if !reset,page.error == nil,page.items.count == count { page.more = nil }
    }
}

struct MailContacts:View {
    let owner:Int
    @State private var route:MailRoute?
    @State private var kind = PeopleKind.following
    @State private var search = ""
    @State private var query = ""
    var body:some View {
        List {
            Section {
                Picker("来源",selection:$kind) {
                    Text("关注").tag(PeopleKind.following)
                    Text("粉丝").tag(PeopleKind.fans)
                }.pickerStyle(.segmented)
                NavigationLink("黑名单") { BrowsePage(source:.people(owner,.blocked)) }
            }
            Section(query.isEmpty ? kind.rawValue : "搜索关注的人 · " + query) {
                ContactRows(owner:owner,kind:kind,query:query,route:$route).id(kind.rawValue + "-" + query)
            }
        }.navigationTitle("通讯录")
        .navigationDestination(item:$route) { $0.page(owner:owner) }
        .searchable(text:$search,prompt:"搜索关注的人")
        .onSubmit(of:.search) { query = search.trimmed; kind = .following }
        .onChange(of:search) { if search.trimmed.isEmpty { query = "" } }
        .onChange(of:kind) { if kind == .fans { query = ""; search = "" } }
    }
}

private struct ContactRows:View {
    let owner:Int
    let kind:PeopleKind
    let query:String
    @Binding var route:MailRoute?
    @State private var page = CursorPage<Media>()
    var body:some View {
        ForEach(page.items) { person in
            HStack(spacing:10) {
                Button { route = .profile(person) } label: {
                    Cover(person.avatar,symbol:"person.fill").frame(width:44,height:44).clipShape(Circle())
                    VStack(alignment:.leading,spacing:4) {
                        Text(person.name.or("UID \(person.mid)")).lineLimit(1)
                        if !person.details.isEmpty { Text(person.details).lineLimit(1).font(.caption).foregroundStyle(.secondary) }
                    }
                }.buttonStyle(.plain)
                Spacer()
                if let chat = Conversation(contact:person) {
                    Button("私信") { route = .message(chat) }.buttonStyle(.borderless)
                }
            }.padding(.vertical,3)
        }
        VStack {
            CursorFooter(page:page,empty:"暂无匹配的用户",load:load)
        }.task { if !page.started { await load(true) } }
    }
    private func load(_ reset:Bool) async {
        guard !page.busy else { return }
        let count = page.items.count
        await page.fetch(reset) { try await Service.shared.contacts(kind,query:query,cursor:$0,user:owner) }
        if !reset,page.error == nil,page.items.count == count { page.more = nil }
    }
}

#if DEBUG && targetEnvironment(simulator)
struct NoticePreview:View {
    @State private var route:MailRoute?
    var body:some View {
        let user:[String:Any] = ["mid":123,"nickname":"示例用户"]
        let video:[String:Any] = ["business":"视频","subject_id":555,"target_id":91,"title":"上游播放示例"]
        let reply:[String:Any] = ["business":"动态","subject_id":777,"target_id":66,"root_id":44,
                                  "source_content":"可以在这里查看回复。","target_reply_content":"之前的评论"]
        let now = Int(Date.now.timeIntervalSince1970)
        let rows:[Notice] = [
            Notice(Wire(["id":1,"user":user,"reply_time":now-120,"item":reply]),box:.reply),
            Notice(Wire(["id":2,"user":user,"at_time":now-240,"item":video]),box:.at),
            Notice(Wire(["id":3,"users":[user],"like_time":now-360,"item":video,"counts":4,"notice_state":1]),box:.like),
            Notice(Wire(["id":4,"title":"系统通知","content":"查看 #{示例链接}{https://www.bilibili.com/}","time_at":"今天"]),box:.system)
        ].compactMap { $0 }
        List(rows) { row in
            Section(row.box.rawValue) { NoticeCell(row:row,route:$route) }
        }.navigationTitle("通知预览").allowsHitTesting(false)
    }
}
#endif
