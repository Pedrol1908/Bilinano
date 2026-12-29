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
    var visibility:CommentVisibilityPolicy.Status? = nil
    var checkedAt:Int? = nil
}
struct CommentLog: View {
    @Environment(Library.self) private var library
    @AppStorage("logComments") private var enabled = false
    @AppStorage("privateMode") private var hidden = false
    @State private var target:CommentVisibilityPolicy.Target?
    @State private var confirm = false
    var body: some View {
        List {
            Section {
                Toggle("保存本机发布的评论",isOn:$enabled)
            } footer: { Text("仅保留本账号最近 150 条发布记录。手动查询会先查看访客结果，必要时再以作者身份查看。隐私模式下不保存或查询。") }
            ForEach(library.posted) { receipt in
                VStack(alignment:.leading,spacing:8) {
                    Text(receipt.text).lineLimit(5)
                    Text(Format.age(receipt.when)).font(.caption).foregroundStyle(.secondary)
                    if let status = receipt.visibility,let stamp = receipt.checkedAt {
                        Text(status.title+" · "+Format.age(stamp)).foregroundStyle(.secondary).font(.footnote)
                    }
                    if let key = CommentVisibilityPolicy.Target(subject:Subject(id:receipt.oid,type:receipt.type),
                        reply:receipt.id,parent:receipt.root,scope:library.historyScope,author:library.account?.id ?? 0) {
                        Button("查看访客可见性") { target = key }.disabled(hidden)
                    }
                }
            }
            if !library.posted.isEmpty { Button("清空本机评论记录",role:.destructive) { confirm = true } }
        }.navigationTitle("评论可见性").confirmationDialog("只清空本机记录？",isPresented:$confirm) {
            Button("清空本机记录",role:.destructive) { library.clearReceipts() }
        }.sheet(item:$target) { key in
            CommentVisibilitySheet(key:key,current:{
                target == key && library.posted.contains { $0.id == String(key.reply) && $0.oid == String(key.oid) && $0.type == key.type }
            })
        }
    }
}
