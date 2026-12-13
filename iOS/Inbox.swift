// GPL-3.0 · BiliPai inbox, chat and account records.
import SwiftUI

@MainActor @Observable final class CursorPage<Item: Identifiable> {
    var items: [Item] = []
    var more: [String:String]?
    var busy = false
    var error: String?
    var started = false
    private var version = 0
    func fetch(_ reset: Bool, load: ([String:String]) async throws -> Batch<Item>) async {
        guard reset || (!busy && (!started || more != nil)) else { return }
        let cursor = reset ? [:] : (more ?? [:])
        version += 1
        let token = version
        busy = true; error = nil
        defer { if token == version { busy = false } }
        do {
            let batch = try await load(cursor)
            try Task.checkCancellation()
            guard token == version else { return }
            var seen = Set<Item.ID>()
            let combined = (reset ? [] : items) + batch.items
            items = combined.filter { seen.insert($0.id).inserted }
            more = batch.next != cursor ? batch.next : nil
            started = true
        } catch {
            if token == version && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
struct CursorFooter<Item: Identifiable>: View {
    let page: CursorPage<Item>
    var title = "加载更多"
    var empty = "暂无内容"
    let load: (Bool) async -> Void
    var body: some View {
        if page.busy { ProgressView().frame(maxWidth: .infinity).padding() }
        else if let reason = page.error { Empty(reason, "wifi.exclamationmark") { Task { await load(page.more == nil) } } }
        else if page.more != nil { Button(title) { Task { await load(false) } }.frame(maxWidth: .infinity) }
        else if page.items.isEmpty && page.started { Empty(empty) }
    }
}

struct Inbox: View {
    @Environment(Library.self) private var library
    @State private var page = CursorPage<Conversation>()
    @State private var unread = Wire()
    @State private var filter = ""
    var body: some View {
        Group {
            if library.account == nil { LoginPrompt() }
            else {
                List {
                    Section {
                        ForEach(Mailbox.allCases, id: \.self) { box in
                            NavigationLink { Notices(box: box) } label: {
                                Label(box.rawValue, systemImage: box.icon).badge(unread[box.key].int)
                            }
                        }
                    }
                    Section("私信") {
                        ForEach(page.items.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) || $0.summary.localizedCaseInsensitiveContains(filter) }) { chat in
                            NavigationLink { Chat(chat: chat) } label: {
                                HStack(spacing: 12) {
                                    Cover(chat.face, symbol: "person.fill").frame(width: 46, height: 46).clipShape(Circle())
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(chat.name).lineLimit(1)
                                            Spacer()
                                            Text(Format.age(chat.timestamp)).font(.caption2).foregroundStyle(.secondary)
                                        }
                                        Text(chat.summary).lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }.padding(.vertical, 4).badge(chat.unread)
                            }
                        }
                        CursorFooter(page: page, empty: "暂无私信", load: load)
                    }
                }
                .searchable(text: $filter, prompt: "搜索已加载的会话")
                .task { if !page.started { await load(true) } }
                .refreshable { await load(true) }
            }
        }.navigationTitle("消息中心")
    }
    private func load(_ reset: Bool) async {
        if reset {
            unread = (try? await Service.shared.request(.getFeedUnread, ["build":"0","mobi_app":"web","web_location":"333.1365"])) ?? Wire()
        }
        await page.fetch(reset) { try await Service.shared.conversations($0) }
    }
}

private struct Notices: View {
    let box: Mailbox
    @State private var page = CursorPage<Notice>()
    var body: some View {
        List {
            ForEach(page.items) { row in
                HStack(alignment: .top, spacing: 10) {
                    if !row.face.isEmpty { Cover(row.face).frame(width: 36,height: 36).clipShape(Circle()) }
                    VStack(alignment: .leading, spacing: 7) {
                        if !row.author.isEmpty { Text(row.author).font(.subheadline.bold()) }
                        if !row.title.isEmpty { Text(row.title).font(.headline) }
                        if !row.content.isEmpty { Text(row.content).textSelection(.enabled) }
                        HStack {
                            Text(row.time).foregroundStyle(.secondary)
                            if let url = row.url { Link("查看原文", destination: url) }
                        }.font(.caption)
                    }
                }.padding(.vertical, 5)
            }
            CursorFooter(page: page, load: load)
        }.navigationTitle(box.rawValue).listStyle(.plain)
            .task { await load(true) }.refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset) { try await Service.shared.notifications(box, cursor: $0) }
    }
}

struct Chat: View {
    let chat: Conversation
    @Environment(Library.self) private var library
    @State private var page = CursorPage<Letter>()
    @State private var pictures = PictureDraft()
    @State private var withdrawing:Letter?
    @State private var confirmed = Set<String>()
    @State private var upload:Task<Void,Never>?
    @Environment(\.dismiss) private var closeChat
    @State private var draft = ""
    @State private var sending = false
    @State private var failure: String?
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 14) {
                    CursorFooter(page: page, title: "加载更早的消息", empty: "暂无消息", load: load)
                    ForEach(page.items.reversed()) { row in
                        bubble(row, mine: row.sender == library.account?.id)
                            .contextMenu {
                                if row.mayWithdraw(user:library.account?.id ?? 0) {
                                    Button("撤回消息",role:.destructive) { withdrawing = row }.disabled(sending || page.busy)
                                }
                            }.id(row.id)
                    }
                }.padding()
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load(true) }
            .task { await load(true) }
            .onChange(of: page.items.first?.id) { _, latest in
                if let latest { scroll.scrollTo(latest, anchor: .bottom) }
            }
        }
        .navigationTitle(chat.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            NavigationLink { SessionSettings(chat:chat) } label: { Label("会话设置",systemImage:"gearshape") }
            if chat.unread > 0 && chat.seq > 0 {
                Button("标为已读") {
                    Task {
                        do {
                            guard let user = library.account?.id else { return }
                            _ = try await Service.shared.owned(.updateAck, ["talker_id":String(chat.peer),
                                "session_type":String(chat.type),"ack_seqno":String(chat.seq)],user:user)
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
            Button { Task { await load(true) } } label: { Label("刷新", systemImage: "arrow.clockwise") }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment:.leading,spacing:6) {
                PicturePicker(draft:pictures,use:.letter)
                HStack {
                    if pictures.photos.isEmpty {
                        TextField("写私信", text: $draft, axis: .vertical).lineLimit(1...5).textFieldStyle(.roundedBorder)
                    } else {
                        Text("发送给 \(chat.name)").font(.caption).lineLimit(1)
                        Spacer()
                    }
                    if sending { ProgressView() }
                    Button(pictures.photos.isEmpty ? "发送":"发送图片") {
                        upload = Task { await send() }
                    }.buttonStyle(.borderedProminent)
                        .disabled((draft.trimmed.isEmpty && pictures.photos.isEmpty) || pictures.loading || library.account == nil)
                }
            }.disabled(sending).padding(12).background(.bar)
        }.problem($failure)
        .confirmationDialog("撤回这条消息？",isPresented:Binding(get:{ withdrawing != nil },set:{ if !$0 { withdrawing = nil } }),presenting:withdrawing) { row in
            Button("撤回",role:.destructive) { upload = Task { await withdraw(row) } }
        }
        .onChange(of:library.account?.id) {
            upload?.cancel(); page = CursorPage(); draft = ""; pictures.clear(); closeChat()
        }
        .onDisappear { upload?.cancel() }
    }
    private func bubble(_ row: Letter, mine: Bool) -> some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 5) {
            Text((chat.type == 2 && !mine ? "\(row.sender) · " : "") + Format.age(row.time))
                .font(.caption2).foregroundStyle(.secondary)
            if !row.image.isEmpty {
                Cover(row.image).frame(width: 180,height: 160).clipShape(.rect(cornerRadius: 16))
            } else {
                Text(row.text).textSelection(.enabled).padding(12)
                    .background(mine ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1), in: .rect(cornerRadius: 16))
            }
            if let url = row.url { Link("打开分享内容", destination: url).font(.caption) }
        }
        .frame(maxWidth: 320, alignment: mine ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset) { try await Service.shared.messages(chat, cursor: $0) }
        confirmed.formUnion(page.items.compactMap(\.withdrawnKey))
        page.items = Letter.applyWithdrawals(page.items)
        for index in page.items.indices where confirmed.contains(page.items[index].key) {
            page.items[index].markWithdrawn()
        }
    }
    private func withdraw(_ letter:Letter) async {
        guard let me = library.account,!sending,letter.mayWithdraw(user:me.id),
              let current = page.items.first(where:{ $0.id == letter.id }),!current.withdrawn else { return }
        sending = true
        defer { sending = false }
        do {
            try await Service.shared.withdraw(current,from:chat,user:me.id)
            guard library.account?.id == me.id else { return }
            confirmed.insert(letter.key)
            if let index = page.items.firstIndex(where:{ $0.id == letter.id }) { page.items[index].markWithdrawn() }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
    private func send() async {
        guard let me = library.account, !sending else { return }
        sending = true
        let text = draft
        defer { sending = false }
        do {
            try Task.checkCancellation()
            if let photo = try pictures.snapshot(for:me.id).first {
                try await Service.shared.send(photo,to:chat,from:me.id)
                pictures.clear()
            } else {
                try await Service.shared.send(text,to:chat,from:me.id)
                if text == draft { draft = "" }
            }
            await load(true)
        } catch { failure = error.localizedDescription }
    }
}

struct LedgerPage: View {
    enum Kind: String, CaseIterable {
        case coins = "硬币", experience = "经验", login = "登录记录"
        var api: Endpoint {
            switch self {
            case .coins: return .getAccountCoinLedger
            case .experience: return .getAccountExperienceLedger
            case .login: return .getAccountLoginRecords
            }
        }
    }
    @State private var kind: Kind = .coins
    @State private var items: [Wire] = []
    @State private var message: String?
    @State private var loading = false
    var body: some View {
        List {
            Picker("记录", selection: $kind) {
                ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if kind == .login { NavigationLink("登录设备与记录") { PrivacyGate { LoginActivityPage() } } }
            if loading { ProgressView() }
            else if let message { Empty(message) { Task { await refresh() } } }
            else if items.isEmpty { Empty("暂无记录") }
            else {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.first("reason","geo").or("登录")).font(.headline)
                            Text(item.first("time","time_at")).foregroundStyle(.secondary).font(.caption)
                        }
                        Spacer()
                        Text(item.first("delta","ip")).monospacedDigit().privacySensitive()
                    }
                }
            }
        }.navigationTitle("账号记录").task(id: kind) { await refresh() }.refreshable { await refresh() }
    }
    private func refresh() async {
        let selection = kind
        items = []; loading = true; message = nil
        defer { if selection == kind { loading = false } }
        do {
            let data = try await Service.shared.request(selection.api, ["jsonp":"jsonp","web_location":"333.33"])
            try Task.checkCancellation()
            guard kind == selection else { return }
            items = try Passport.activityRows(data,devices:false)
        } catch { if selection == kind && !Task.isCancelled { message = error.localizedDescription } }
    }
}
