// GPL-3.0 · CommentBlockPreference, local-only rule editor
import SwiftUI

// AiReplyFilterPreference. Edit a delta so another window's changes survive.
private struct CommentAIAllowlist:View {
    let scope:HistoryScope
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage(LocalCommentRules.storage) private var stored = Data()
    @State private var original:Set<Int>?
    @State private var draft = ""
    @State private var message:String?
    private var available:Bool {
        !privateMode && phase == .active && CommentHitHistory.allowed(scope,library:library)
    }
    private func discard() {
        draft = ""
        original = nil
        dismiss()
    }
    private func save() {
        guard available,let original,let desired = CommentProjectionPolicy.Options.parseAllowed(draft) else { return }
        var value = LocalCommentRules.read(stored)
        value.detection.editAllowed(from:original,to:desired)
        do {
            stored = try JSONEncoder().encode(value)
            discard()
        } catch { message = "排除设置未保存" }
    }
    var body:some View {
        let valid = CommentProjectionPolicy.Options.parseAllowed(draft) != nil
        Form {
            if available {
                Section {
                    TextEditor(text:$draft).frame(minHeight:144)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("每行一个排除 UID").privacySensitive()
                    if !valid { Text("请在每行填写一个有效的正整数 UID。").foregroundStyle(.red) }
                } header: {
                    Text("不作 AI 识别的 UID")
                } footer: {
                    Text("每行一个 UID，留空可移除原列表。新增排除会取消对该 UID 的手动 AI 标记，不影响本地屏蔽和重复长评规则。")
                }
            }
        }
        .navigationTitle("编辑 AI 排除名单")
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存") { save() }.disabled(!available || !valid || original == nil)
            }
        }
        .onChange(of:available,initial:true) {
            guard available,original == nil else { return }
            let existing = LocalCommentRules.read(stored).detection.allowed
            original = existing
            draft = existing.sorted().map { String($0) }.joined(separator:"\n")
        }
        .onChange(of:library.historyScope) { if scope != library.historyScope { discard() } }
        .onChange(of:privateMode) { if privateMode { discard() } }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { discard() } }
        .problem($message)
    }
}

struct CommentBlockSettings: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("commentPreviewVisible") private var previewVisible = true
    @AppStorage("commentIpLocationEnabled") private var showIP = true
    @AppStorage("commentSexEnabled") private var showSex = false
    @AppStorage("subReplyPreviewLikesEnabled") private var previewLikes = true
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
    private func authorList(_ title:String,_ authors:Set<Int>,scope:HistoryScope,allowed:Bool) -> some View {
        DisclosureGroup(title + " · \(authors.count)") {
            ForEach(authors.sorted(),id:\.self) { mid in
                HStack {
                    Text(verbatim:"UID \(mid)").textSelection(.enabled)
                    Spacer()
                    Button("移除") {
                        guard !privateMode,phase == .active,CommentHitHistory.allowed(scope,library:library) else { return }
                        var next = rules
                        guard (allowed ? next.detection.allowed.contains(mid) : next.detection.confirmed.contains(mid)) else { return }
                        next.detection.set(.reset,for:mid)
                        commit(next)
                    }.buttonStyle(.borderless)
                }
            }
        }
    }
    @ViewBuilder private func detectionSettings(_ options:CommentProjectionPolicy.Options) -> some View {
        let scope = library.historyScope
        let available = phase == .active && !privateMode && CommentHitHistory.allowed(scope,library:library)
        Section {
            Toggle("识别疑似 AI 评论",isOn:setting(\.detection.ai))
            if options.ai {
                Picker("识别方式",selection:setting(\.detection.perReply)) {
                    Text("作者规则（默认）").tag(false)
                    Text("逐条评分（仅规则）").tag(true)
                }.accessibilityIdentifier("comment-ai-engine")
                Picker("处理方式",selection:setting(\.detection.hide)) {
                    Text("折叠").tag(false)
                    Text("隐藏").tag(true)
                }
            }
            if available {
                NavigationLink("编辑 AI 排除名单") { CommentAIAllowlist(scope:scope) }
                    .accessibilityIdentifier("comment-ai-allowlist")
                if !options.allowed.isEmpty {
                    authorList("不作 AI 识别",options.allowed,scope:scope,allowed:true)
                }
                if !options.confirmed.isEmpty {
                    authorList("手动标记",options.confirmed,scope:scope,allowed:false)
                }
            }
        } header: {
            Text("视频评论识别")
        } footer: {
            if options.ai && options.perReply {
                Text("按每条评论的正文、排版、作者资料和点赞数在本机评分。此版本未提供离线模型，只有达到规则阈值的评论才会自动标记，其余不做模型判断。")
            } else {
                Text("在本机结合昵称、签名、正文与楼内回复判断，可能误判。")
            }
            Text("可在评论菜单中按 UID 标记或排除。隐藏时仍保留已打开的楼中楼根评论。")
        }
        Section {
            Toggle("折叠短时间内的重复长评",isOn:Binding(get:{ rules.detection.scansRepeated },set:{ enabled in
                var next = rules
                next.detection.keywordFilteringEnabled = enabled
                next.detection.repeated = enabled
                commit(next)
            }))
        } footer: {
            Text("同一视频中，15 分钟内至少 3 位作者发布相同或高度相似的长评时折叠。两种识别都只处理已加载的评论，跳过当前账号和视频 UP 主。")
        }
        Section {
            NavigationLink("评论命中记录") { CommentHitList(scope:scope) }
                .disabled(!available)
                .accessibilityIdentifier("comment-filter-history")
        } footer: {
            Text("仅保留当前会话最近 100 条，退出账号、切换账号、进入无痕或隐私锁定时清除。无痕期间不记录。")
        }
    }
    var body: some View {
        let current = rules
        Form {
            Section("视频详情") {
                Toggle("显示评论数量",isOn:$showCommentTotal)
                Toggle("显示评论 IP 归属地",isOn:$showIP)
                Toggle("显示评论者公开性别",isOn:$showSex)
                Toggle("显示回到顶部按钮",isOn:$backEnabled)
            }
            Section("楼中楼") {
                Toggle("树状显示回复",isOn:$replyTree)
                Toggle("显示回复预览",isOn:$previewVisible)
                if previewVisible {
                    Stepper("最多显示 \(previewLimit) 条",value:$previewLimit,in:1...10)
                    Toggle("楼中楼预览点赞数",isOn:$previewLikes)
                        .accessibilityIdentifier("comment-preview-likes-enabled")
                }
            }
            detectionSettings(current.detection)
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
