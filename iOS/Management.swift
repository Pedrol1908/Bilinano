// GPL-3.0 · FavoriteManagementPolicy, MessageRepository and CommentFraudRepository.
import SwiftUI

struct FolderEditor: View {
    let folder: CollectionFolder
    var done: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var name = ""
    @State private var intro = ""
    @State private var hidden = true
    @State private var cover = ""
    @State private var busy = false
    @State private var ready = false
    @State private var message: String?
    var body: some View {
        NavigationStack {
            Form {
                if busy { ProgressView() }
                TextField("收藏夹名称",text:$name)
                TextField("简介",text:$intro,axis:.vertical).lineLimit(2...6)
                Toggle("私密收藏夹",isOn:$hidden)
                if let message { Text(message).foregroundStyle(.red) }
            }.disabled(!ready || busy)
                .navigationTitle(folder.id == 0 ? "新建收藏夹" : "编辑收藏夹")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { close() }.disabled(busy) }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("保存") { Task { await save() } }.disabled(busy || !ready || name.trimmed.isEmpty)
                    }
                }
        }.interactiveDismissDisabled(busy).task {
            if folder.id == 0 { ready = true; return }
            busy = true; defer { busy = false }
            do {
                let data = try await Service.shared.request(.getFavFolderInfo,["media_id":String(folder.id)])
                guard data["attr"].exists, !data["title"].text.isEmpty else { throw Failure("无法读取原收藏夹权限") }
                name = data["title"].text; intro = data["intro"].text
                hidden = data["attr"].int & 1 != 0
                cover = data["cover"].text; ready = true
            } catch { message = error.localizedDescription }
        }
    }
    private func save() async {
        guard let me = library.account, !busy, ready else { return }
        busy = true; defer { busy = false }
        var fields = ["title":name.trimmed,"intro":intro,"privacy":hidden ? "1":"0","cover":cover]
        if folder.id > 0 { fields["media_id"] = String(folder.id) }
        do {
            _ = try await Service.shared.owned(folder.id == 0 ? .createFavFolder : .editFavFolder,fields,user:me.id)
            done(); close()
        } catch { message = error.localizedDescription }
    }
}

struct SessionSettings: View {
    let chat: Conversation
    @Environment(Library.self) private var library
    @State private var mute: Bool?
    @State private var push: Bool?
    @State private var pinned = false
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        Form {
            Section(chat.name) {
                if let mute {
                    Toggle("消息免打扰",isOn:Binding(get:{ mute },set:{ value in self.update(.setMsgDnd,value) }))
                }
                if let push {
                    Toggle("关闭会话推送",isOn:Binding(get:{ push },set:{ value in self.update(.setPushSetting,value) }))
                }
                Toggle("置顶会话",isOn:Binding(get:{ pinned },set:{ value in update(.setTop,value) }))
            }
            if busy { ProgressView() }
            if let message { Text(message).foregroundStyle(.secondary) }
        }.disabled(busy).navigationTitle("会话设置").task { await load() }
    }
    private func load() async {
        guard let me = library.account else { return }
        busy = true; defer { busy = false }
        pinned = chat.pinned
        let peer = String(chat.peer), type = String(chat.type)
        if let detail = try? await Service.shared.request(.getSessionDetail,["talker_id":peer,"session_type":type,"mobi_app":"web","build":"0"]) {
            pinned = detail["top_ts"].int > 0
            if detail["is_dnd"].exists { mute = detail["is_dnd"].yes }
        }
        let fields = ["own_uid":String(me.id),(chat.type == 1 ? "uids":"group_ids"):peer,"mobi_app":"web","build":"0"]
        if let result = try? await Service.shared.request(.getMsgDnd,fields) {
            let rows = result[chat.type == 1 ? "uid_settings":"group_settings"].list
            mute = rows.first { $0["id"].int == chat.peer }?["setting"].int == 1
        }
        if chat.type == 1,let data = try? await Service.shared.request(.getSessionPushSetting,["talker_uid":peer,"mobi_app":"web","build":"0"]),
           data["show_push_setting"].yes { push = data["push_setting"].int == 1 }
    }
    private func update(_ api:Endpoint,_ enabled:Bool) {
        guard let me = library.account, !busy else { return }
        let peer = String(chat.peer)
        var fields = ["setting":enabled ? "1":"0"]
        if api.url == Endpoint.setMsgDnd.url {
            fields["uid"] = String(me.id)
            fields[chat.type == 1 ? "dnd_uid":"dnd_group_id"] = peer
        } else if api.url == Endpoint.setPushSetting.url { fields["talker_uid"] = peer }
        else { fields = ["talker_id":peer,"session_type":String(chat.type),"op_type":enabled ? "0":"1"] }
        busy = true; message = nil
        Task {
            defer { busy = false }
            do {
                _ = try await Service.shared.owned(api,fields,user:me.id)
                if api.url == Endpoint.setMsgDnd.url { mute = enabled }
                else if api.url == Endpoint.setPushSetting.url { push = enabled }
                else { pinned = enabled }
            } catch { message = error.localizedDescription }
        }
    }
}

struct PostReceipt: Codable,Identifiable {
    let id,oid: String
    let type: Int
    let root,text: String
    let when: Int
}
struct CommentLog: View {
    @Environment(Library.self) private var library
    @AppStorage("logComments") private var enabled = false
    @State private var result: [String:String] = [:]
    @State private var confirm = false
    var body: some View {
        List {
            Section {
                Toggle("保存本机发布的评论",isOn:$enabled)
            } footer: { Text("仅记录本账号此后发布的最近 150 条评论，隐私模式除外。访客查询仅检查接口返回的当前评论页，查不到并不代表评论被删除。") }
            ForEach(library.posted) { receipt in
                VStack(alignment:.leading,spacing:8) {
                    Text(receipt.text).lineLimit(5)
                    Text(Format.age(receipt.when)).font(.caption).foregroundStyle(.secondary)
                    Button("查看访客可见性") { Task { await check(receipt) } }
                        .disabled(result[receipt.id] == "查询中")
                    if let value = result[receipt.id] { Text(value).foregroundStyle(.secondary).font(.footnote) }
                }
            }
            if !library.posted.isEmpty { Button("清空本机评论记录",role:.destructive) { confirm = true } }
        }.navigationTitle("评论可见性").confirmationDialog("只清空本机记录？",isPresented:$confirm) {
            Button("清空本机记录",role:.destructive) { library.clearReceipts() }
        }
    }
    private func check(_ entry:PostReceipt) async {
        result[entry.id] = "查询中"
        do {
            let data = try await Service.shared.guestComment(["oid":entry.oid,"type":String(entry.type),"root":entry.root])
            let values = [data["root"]] + data["root"]["replies"].list + data["replies"].list
            let found = values.contains { $0.first("rpid_str","rpid") == entry.id }
            result[entry.id] = found ? "访客接口可见" : "当前返回页未包含此条评论"
        } catch { result[entry.id] = error.localizedDescription }
    }
}
