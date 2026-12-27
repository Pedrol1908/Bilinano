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
        } catch is CancellationError {
            // The view may have changed subject or account while a page was in flight.
            return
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
    var body:some View {
        if let owner = library.account?.id {
            InboxHome(owner:owner).id(owner)
        } else { LoginPrompt().navigationTitle("消息中心") }
    }
}
private struct InboxHome:View {
    let owner:Int
    @Environment(Library.self) private var library
    @State private var removing:Conversation?
    @State private var working = false
    @State private var failure:String?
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
                            NavigationLink { Notices(box:box,owner:owner) } label: {
                                Label(box.rawValue, systemImage: box.icon).badge(unread[box.key].int)
                            }
                        }
                    }
                    Section {
                        NavigationLink { MailContacts(owner:owner) } label: {
                            Label("通讯录",systemImage:"person.crop.rectangle.stack")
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
                            .swipeActions(allowsFullSwipe:false) {
                                Button("移除",role:.destructive) { removing = chat }.disabled(working || page.busy)
                            }
                        }
                        CursorFooter(page: page, empty: "暂无私信", load: load).disabled(working)
                    }
                }
                .searchable(text: $filter, prompt: "搜索已加载的会话")
                .task {
                    if !page.started { await load(true) }
                    else { await counts() }
                }
                .refreshable { await load(true) }
            }
        }.navigationTitle("消息中心")
        .problem($failure)
        .confirmationDialog("从会话列表移除？",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { chat in
            Button("移除会话",role:.destructive) { Task { await remove(chat) } }
        } message: { chat in Text(chat.name) }
    }
    private func remove(_ chat:Conversation) async {
        guard library.account?.id == owner,!working,!page.busy,page.items.contains(where:{ $0.id == chat.id }) else { return }
        working = true
        defer { working = false }
        do {
            _ = try await Service.shared.owned(.removeSession,chat.sessionFields,user:owner)
            guard library.account?.id == owner else { return }
            page.items.removeAll { $0.id == chat.id }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
    private func counts() async {
        if let current = try? await Service.shared.owned(.getFeedUnread,["build":"0","mobi_app":"web","web_location":"333.1365"],user:owner),
           library.account?.id == owner { unread = current }
    }
    private func load(_ reset: Bool) async {
        guard !working,library.account?.id == owner else { return }
        await page.fetch(reset) { try await Service.shared.conversations($0,user:owner) }
        if reset { await counts() }
    }
}

struct Chat: View {
    let chat: Conversation
    @Environment(Library.self) private var library
    @State private var page = CursorPage<Letter>()
    @State private var pictures = PictureDraft()
    @State private var withdrawing:Letter?
    @State private var reporting:Letter?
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
                            .contextMenu { letterActions(row) }
                            .id(row.id)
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
        .avoidAudioBar()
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
        .sheet(item:$reporting) { row in
            ReportSheet(mid:row.sender,messageKey:Int(row.key)).presentationDetents([.medium,.large])
        }
        .confirmationDialog("撤回这条消息？",isPresented:Binding(get:{ withdrawing != nil },set:{ if !$0 { withdrawing = nil } }),presenting:withdrawing) { row in
            Button("撤回",role:.destructive) { upload = Task { await withdraw(row) } }
        }
        .onChange(of:library.account?.id) {
            upload?.cancel(); page = CursorPage(); draft = ""; pictures.clear(); closeChat()
        }
        .onDisappear { upload?.cancel() }
    }
    @ViewBuilder private func letterActions(_ row: Letter) -> some View {
        if row.mayWithdraw(user:library.account?.id ?? 0) {
            Button("撤回消息",role:.destructive) { withdrawing = row }.disabled(sending || page.busy)
        } else if row.sender > 0, row.sender != library.account?.id, !row.withdrawn {
            Button("举报这条私信",role:.destructive) { reporting = row }
        }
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

// MessageReportDialog: the reason list, the required note for “其他问题”, and the
// trimmed fallback to the reason's own label.
struct ReportSheet: View {
    let mid: Int
    let messageKey: Int?
    @Environment(\.dismiss) private var dismiss
    @State private var reason = MessageReport.initial
    @State private var note = ""
    @State private var busy = false
    @State private var failure: String?
    private var report: MessageReport {
        MessageReport(mid: mid, messageKey: messageKey, reason: reason, description: note)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("举报原因") {
                    ForEach(MessageReport.reasons) { row in
                        Button {
                            reason = row.id
                        } label: {
                            HStack {
                                Text(row.label)
                                Spacer()
                                if reason == row.id { Image(systemName: "checkmark") }
                            }.contentShape(.rect)
                        }.buttonStyle(.plain).disabled(busy)
                    }
                }
                Section(reason == 0 ? "请填写说明（必填）" : "补充说明（可选）") {
                    TextField("说明", text: $note, axis: .vertical).lineLimit(3...6).disabled(busy)
                }
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("举报私信").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "提交中…" : "提交") { Task { await submit() } }
                        .disabled(busy || !report.canSubmit)
                }
            }
        }
    }
    private func submit() async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            try await Service.shared.reportMessage(report, csrf: await Service.shared.csrf)
            dismiss()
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
