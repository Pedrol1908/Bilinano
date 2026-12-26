// GPL-3.0 · CommentBlockPreference, local-only rule editor
import SwiftUI

struct CommentBlockSettings: View {
    @AppStorage("commentPreviewVisible") private var previewVisible = true
    @AppStorage("subReplyThreadedEnabled") private var replyTree = false
    @AppStorage("showVideoDetailCommentCount") private var showCommentTotal = true
    @AppStorage("videoBackToTop") private var backEnabled = true
    @AppStorage("commentPreviewLimit") private var previewLimit = 3
    @AppStorage(LocalCommentRules.storage) private var stored = Data()
    @State private var kind: CommentMatch = .author
    @State private var input = ""
    @State private var message: String?
    @State private var search = ""
    @State private var edit: LocalCommentRules.Edit?
    private var rules: LocalCommentRules { LocalCommentRules.read(stored) }
    private func commit(_ value:LocalCommentRules) {
        if let bytes = try? JSONEncoder().encode(value) { stored = bytes }
        else { message = "规则未保存" }
    }
    private func setting<T>(_ key:WritableKeyPath<LocalCommentRules,T>) -> Binding<T> {
        Binding(get:{rules[keyPath:key]},set:{ next in
            var result = rules
            result[keyPath:key] = next
            commit(result)
        })
    }
    var body: some View {
        let current = rules
        Form {
            Section("视频详情") {
                Toggle("显示评论数量",isOn:$showCommentTotal)
                Toggle("显示回到顶部按钮",isOn:$backEnabled)
            }
            Section("楼中楼") {
                Toggle("树状显示回复",isOn:$replyTree)
                Toggle("显示回复预览",isOn:$previewVisible)
                if previewVisible {
                    Stepper("最多显示 \(previewLimit) 条",value:$previewLimit,in:1...10)
                }
            }
            Section {
                Toggle("启用本地屏蔽",isOn:setting(\.enabled))
                Picker("提及用户",selection:setting(\.mentions)) {
                    ForEach(CommentMentionMode.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                Toggle("隐藏纯表情评论",isOn:setting(\.pureEmotes))
            } footer: {
                Text("仅影响这台设备上的评论显示。提及筛选会忽略回复前缀和邮箱，含图片或投票的评论不会按纯表情隐藏。")
            }
            Section {
                Toggle("屏蔽带货评论",isOn:setting(\.blockGoods))
            } footer: {
                Text("此项单独启用，根据商品链接和平台商品标记识别。")
            }
            Section("添加规则") {
                Picker("匹配方式",selection:$kind) {
                    ForEach(CommentMatch.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                TextField(kind == .author ? "UID，可在空格后备注昵称" : "输入文字",text:$input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("添加并保存") {
                    var value = rules
                    guard let result = value.add(kind,input) else {
                        message = "该规则已存在或格式不正确"
                        return
                    }
                    commit(value)
                    edit = result
                    message = value.enabled ? "已添加" : "已添加，启用本地屏蔽后生效"
                    input = ""
                }.disabled(kind.key(input) == nil)
                if let message {
                    HStack {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        if let edit {
                            Button("撤销") {
                                var value = rules
                                if value.undo(edit) { commit(value); self.message = "已撤销" }
                                else { self.message = "该规则已更改" }
                                self.edit = nil
                            }.font(.footnote).buttonStyle(.borderless)
                        }
                    }
                }
            }
            ForEach(CommentMatch.allCases,id:\.self) { type in
                let rows = current.entries.filter { $0.kind == type &&
                    (search.isEmpty || $0.value.localizedCaseInsensitiveContains(search)) }
                if !rows.isEmpty {
                    Section(type.title + " · " + String(rows.count)) {
                        ForEach(rows) { rule in
                            Text(rule.value).textSelection(.enabled)
                                .swipeActions {
                                    Button("删除",role:.destructive) {
                                        var next = rules
                                        next.entries.removeAll { $0.id == rule.id }
                                        if edit?.id == rule.id { edit = nil; message = nil }
                                        commit(next)
                                    }
                                }
                        }
                    }
                }
            }
        }
        .navigationTitle("评论屏蔽")
        .searchable(text:$search,prompt:"搜索规则")
    }
}
