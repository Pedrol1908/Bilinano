// GPL-3.0 · LiveDanmakuClient, LiveDanmakuConnectionHealthPolicy and LiveChatSection
import SwiftUI

@MainActor @Observable final class LiveChat {
    private(set) var room = 0
    private(set) var inputRoom = 0
    private(set) var session:HistoryScope?
    private(set) var resolved = 0
    private(set) var anchor = 0
    private(set) var online = 0
    private(set) var title = ""
    private(set) var removed = Set<String>()
    private(set) var lines:[LiveLine] = []
    private(set) var status = ""
    private(set) var connected = false
    private(set) var viewers = ""
    private(set) var liveVote: LiveVoteInfo?
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private var lastFrame = Date.distantPast

    func run(room input:Int,owner:Int,enabled:Bool,scope:HistoryScope) async {
        session = scope
        inputRoom = input
        let current = UUID()
        token = current
        room = 0; connected = false; lines = []; status = ""; viewers = ""; liveVote = nil
        resolved = 0; anchor = 0; online = 0; title = ""; removed = []
        guard input > 0 else { return }
        let details = try? await Service.shared.request(.getLiveRoomInit,["id":String(input)])
        guard token == current,!Task.isCancelled else { return }
        resolved = max(0,details?["room_id"].int ?? 0)
        anchor = max(0,details?["uid"].int ?? 0)
        room = resolved > 0 ? resolved : input
        await history()
        guard enabled else { return }
        while token == current && !Task.isCancelled {
            status = "正在连接实时弹幕"
            do {
                let info = try await Service.shared.request(.getDanmuInfoWbi,["id":String(room),"type":"0","web_location":"444.8"],signed:true)
                guard token == current,!Task.isCancelled else { return }
                let key = info["token"].text
                let urls = LivePacket.servers(info["host_list"].list)
                guard !key.isEmpty,!urls.isEmpty else { throw Failure("直播弹幕服务器暂不可用") }
                let data = try JSONSerialization.data(withJSONObject:["uid":max(0,owner),"roomid":room,"protover":3,
                    "platform":"web","type":2,"key":key] as [String:Any])
                for server in urls.prefix(5) {
                    guard token == current,!Task.isCancelled else { return }
                    do { try await listen(server,auth:data,current:current) }
                    catch {
                        guard token == current,!Task.isCancelled else { return }
                        if connected { break }
                    }
                }
            } catch { if Task.isCancelled { return } }
            guard token == current,!Task.isCancelled else { return }
            connected = false
            status = "实时连接暂不可用，显示近期弹幕并稍后重连"
            await history()
            do { try await Task.sleep(for:.seconds(10)) } catch { return }
        }
    }

    func history() async {
        let current = token
        guard room > 0 else { return }
        do {
            let data = try await Service.shared.request(.getLiveDanmakuHistory,["roomid":String(room)])
            guard token == current,!Task.isCancelled else { return }
            var ids = Set<String>()
            lines = data["room"].list.compactMap(LiveLine.init).filter { ids.insert($0.id).inserted }.suffix(120).map { $0 }
        } catch { if !Task.isCancelled && current == token && status.isEmpty { status = "近期弹幕不可用" } }
    }

    private func listen(_ url:URL,auth:Data,current:UUID) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.timeoutIntervalForRequest = 90
        let session = URLSession(configuration:config,delegate:NoExternalRedirect(),delegateQueue:nil)
        var request = URLRequest(url:url)
        request.setValue("https://live.bilibili.com",forHTTPHeaderField:"Origin")
        request.setValue(Service.ua,forHTTPHeaderField:"User-Agent")
        let socket = session.webSocketTask(with:request)
        socket.maximumMessageSize = 2 * 1024 * 1024
        socket.resume()
        lastFrame = .now
        let started = Date.now
        let heartbeat = Task { [weak self] in
            var lastBeat = Date.distantPast
            while !Task.isCancelled {
                guard let self,current == self.token else { break }
                self.lines.removeAll { ($0.expiry ?? Int.max) <= Int(Date.now.timeIntervalSince1970) }
                if (!self.connected && -started.timeIntervalSinceNow > 15) || -self.lastFrame.timeIntervalSinceNow > 75 { break }
                do {
                    if self.connected && -lastBeat.timeIntervalSinceNow >= 30 {
                        try await socket.send(.data(LivePacket.encode(2,body:Data("[object Object]".utf8))))
                        lastBeat = .now
                    }
                    try await Task.sleep(for:.seconds(5))
                } catch { break }
            }
            socket.cancel(with:.goingAway,reason:nil)
        }
        defer { heartbeat.cancel(); socket.cancel(with:.normalClosure,reason:nil); session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            try await socket.send(.data(LivePacket.encode(7,body:auth)))
            while !Task.isCancelled && token == current {
                let message = try await socket.receive()
                guard case .data(let bytes) = message else { continue }
                let packets = try await Self.decode(bytes)
                guard !Task.isCancelled,token == current else { return }
                lastFrame = .now
                for packet in packets {
                    if packet.op == 8 {
                        guard (try Wire(data:packet.body))["code"].text == "0" else { throw Failure("实时弹幕认证失败") }
                        connected = true; status = "实时弹幕已连接"
                    } else if packet.op == 5 && connected,let event = try? Wire(data:packet.body) { append(event) }
                }
            }
        } onCancel: { socket.cancel(with:.goingAway,reason:nil) }
    }

    nonisolated private static func decode(_ frame:Data) async throws -> [LivePacket] {
        try LivePacket.decode(frame)
    }
    private func remove(_ ids:Set<String>) {
        lines.removeAll { ids.contains($0.id) }
        if removed.count > 512 { removed.removeAll(keepingCapacity:true) }
        removed.formUnion(ids)
    }
    private func appendNotice(_ text:String,_ username:String) {
        lines.append(LiveLine(notice:text,username:username))
        if lines.count > 120 { lines.removeFirst(lines.count - 120) }
    }
    private func append(_ event:Wire) {
        let cmd = event["cmd"].text
        if cmd == "DM_INTERACTION" {
            if let vote = LiveVoteRules.interaction(event) {
                liveVote = vote
                appendNotice(LiveVoteRules.announcement(vote), "投票")
            } else if let count = LiveVoteRules.followCount(event) {
                appendNotice("已有 " + String(count) + " 人关注了主播", "关注")
            }
        } else if cmd == "RECALL_DANMU_MSG" {
            let id = event["data"]["target_id"].text.trimmed
            guard !id.isEmpty else { return }
            remove([id])
        } else if cmd == "ONLINE_RANK_COUNT" {
            if let count = Int(event["data"]["count"].text),count >= 0 { online = count }
        } else if cmd == "ROOM_CHANGE" || cmd == "ROOM_REAL_TIME_MESSAGE_UPDATE" {
            let name = event["data"]["title"].text.trimmed
            if !name.isEmpty { title = name }
        } else if cmd == "SUPER_CHAT_MESSAGE_DELETE" {
            let ids = Set(event["data"]["ids"].list.map { "sc-" + $0.text })
            remove(ids)
        } else if cmd == "WATCHED_CHANGE" { viewers = event["data"].first("text_large","text_small") }
        else if let line = LiveLine(message:event), !removed.contains(line.id),!lines.contains(where:{ $0.id == line.id }) {
            lines.append(line)
            if lines.count > 120 { lines.removeFirst(lines.count - 120) }
        }
    }
}

struct LiveMessages: View {
    let chat:LiveChat
    @Environment(Library.self) private var library
    @AppStorage("realTimeLive") private var refresh = true
    @AppStorage("liveDanmaku") private var overlayEnabled = true
    @AppStorage("dmWords") private var words = ""
    @AppStorage private var level:Int
    @AppStorage private var members:Bool
    @AppStorage private var hideImages:Bool
    @AppStorage private var blocked:String
    @State private var draft = ""
    @State private var error:String?
    @State private var sending = false
    @State private var votes = false
    @State private var paused:[LiveLine]?
    let landscape:Bool
    init(chat:LiveChat,owner:Int,landscape:Bool = false) {
        self.landscape = landscape
        self.chat = chat
        _level = AppStorage(wrappedValue:0,"liveLevel-\(owner)")
        _members = AppStorage(wrappedValue:false,"liveMembers-\(owner)")
        _hideImages = AppStorage(wrappedValue:false,"liveHideImages-\(owner)")
        _blocked = AppStorage(wrappedValue:"","liveBlocked-\(owner)")
    }
    private var feed:[LiveLine] {
        let filter = BulletFilter(words,top:false,bottom:false,scroll:false,color:false)
        let excluded = Set(blocked.split(separator:",").compactMap { Int($0) })
        let owner = library.account?.id ?? 0
        let now = Int(Date.now.timeIntervalSince1970)
        return (paused ?? chat.lines).filter {
            !chat.removed.contains($0.id) && ($0.expiry ?? Int.max) > now &&
                $0.allows(owner:owner,words:filter,blocked:excluded,minLevel:level,formal:members,hideImages:hideImages)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if !chat.title.isEmpty { Text(chat.title).font(.headline).lineLimit(2) }
            HStack {
                Toggle("实时直播弹幕",isOn:$refresh).font(.subheadline.bold())
                let target = LiveLikeTarget(room:chat.resolved,anchor:chat.anchor,scope:library.historyScope)
                LiveLikeButton(target:target,message:$error).id(target)
                Button { votes = true } label: {
                    Label("投票",systemImage:"chart.bar.xaxis")
                }.disabled(chat.room == 0)
            }
            HStack {
                Text([chat.status,chat.viewers,chat.online > 0 ? "在线榜 \(chat.online)" : ""].filter { !$0.isEmpty }.joined(separator:" · ")).foregroundStyle(.secondary)
                Spacer()
                Button(paused == nil ? "暂停滚动" : "回到最新") { paused = paused == nil ? chat.lines : nil }
            }.font(.caption)
            DisclosureGroup("画面弹幕") {
                Toggle("在直播画面显示弹幕",isOn:$overlayEnabled)
                    .accessibilityIdentifier("live-danmaku-enabled")
                if !refresh {
                    Text("开启实时直播弹幕后，新的文字消息才会出现在画面中。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if overlayEnabled { LiveBulletControls(landscape:landscape) }
            }
            DisclosureGroup("弹幕过滤") {
                Stepper("最低等级 \(level)",value:$level,in:0...60)
                Toggle("仅正式会员",isOn:$members)
                Toggle("屏蔽纯表情弹幕",isOn:$hideImages)
                TextField("关键词（与普通视频共用）",text:$words)
                if !blocked.isEmpty { Button("清空本机直播屏蔽名单") { blocked = "" } }
            }.font(.footnote)
            HStack {
                TextField("发送直播弹幕",text:$draft).textFieldStyle(.roundedBorder)
                Button("发送") { Task { await send() } }.disabled(draft.trimmed.isEmpty || chat.room == 0 || sending)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            if feed.isEmpty && error == nil { Text("暂无弹幕").font(.footnote).foregroundStyle(.secondary) }
            LazyVStack(alignment:.leading,spacing:8) {
                ForEach(feed.reversed()) { line in
                    HStack(alignment:.firstTextBaseline,spacing:7) {
                        if let amount = line.amount { Text("¥\(amount)").font(.caption.bold()).foregroundStyle(.orange) }
                        if !line.medal.isEmpty { Text(line.medal).font(.caption2).foregroundStyle(.secondary) }
                        Text(line.username).font(.footnote.bold()).foregroundStyle(.tint)
                        Text(line.text).font(.subheadline).textSelection(.enabled)
                    }.contextMenu {
                        if line.uid > 0 && line.uid != library.account?.id {
                            Button("本机屏蔽该用户",role:.destructive) { blocked += ",\(line.uid)" }
                        }
                        if !line.system { Button("回复") { draft = "@" + line.username + " " } }
                    }
                }
            }
        }.onChange(of:refresh) { paused = nil }
        .onChange(of:chat.room) { paused = nil; draft = ""; error = nil }
        .onChange(of:chat.removed) {
            if paused != nil { paused?.removeAll { chat.removed.contains($0.id) } }
        }
        .sheet(isPresented:$votes) { LiveVotePanel(room:chat.room,live:chat.liveVote) }
    }
    private func send() async {
        guard let me = library.account else { library.showLogin = true; return }
        guard !sending, !draft.trimmed.isEmpty, chat.room > 0 else { return }
        let text = draft
        sending = true; error = nil; defer { sending = false }
        do {
            let fields = ["roomid":String(chat.room),"msg":text,"color":"16777215","fontsize":"25","mode":"1","bubble":"0","rnd":String(Int(Date.now.timeIntervalSince1970))]
            _ = try await Service.shared.owned(.sendLiveDanmaku,fields,user:me.id)
            if text == draft { draft = "" }
            if !chat.connected { await chat.history() }
        } catch { self.error = error.localizedDescription }
    }
}
