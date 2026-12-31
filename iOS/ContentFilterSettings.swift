// GPL-3.0 · ContentFilterPreferences, ContentFilterBackup and FeedFilterSettingsContent.
import SwiftUI
import UniformTypeIdentifiers

struct ContentFilterSettings:View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ContentFilterPolicy.storage) private var stored = ""
    @AppStorage(LocalCommentRules.storage) private var comments = Data()
    @State private var baseline:String?
    @State private var originalRepeated = false
    @State private var draft = ContentFilterBackup()
    @State private var enabled = false
    @State private var editing:ContentRuleField?
    @State private var preview:ContentRuleImport?
    @State private var importing = false
    @State private var exporting = false
    @State private var document:ProfileDocument?
    @State private var filename = ""
    @State private var message:String?
    private var repeated:Bool { LocalCommentRules.read(comments).detection.scansRepeated }
    private var stale:Bool { baseline != nil && (baseline != stored || originalRepeated != repeated) }

    var body:some View {
        Form {
            if stale {
                Section {
                    Text("另一个窗口更改了过滤设置。请重新载入，避免覆盖这些更改。")
                    Button("放弃草稿并重新载入",role:.destructive) { load() }
                }
            }
            Section {
                Toggle("启用内容过滤",isOn:$enabled)
            } footer: {
                Text("点击右上角保存后生效。跨页面屏蔽词、视频筛选与弹幕增强随本开关启用。独立的本机 UID、推荐、直播名单和重复长评设置仍可使用。")
            }
            backupControls
            sharedRules
            videoRules
            danmakuRules
            listRules
        }
        .privacySensitive()
        .navigationTitle("内容过滤")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存") { save() }.disabled(baseline == nil || stale || library.privacy.locked)
            }
        }
        .onAppear { if baseline == nil { load() } }
        .onChange(of:library.privacy.locked,initial:true) {
            guard library.privacy.locked else { return }
            editing = nil
            preview = nil
            document = nil
            importing = false
            exporting = false
            dismiss()
        }
        .sheet(item:$editing) { field in
            NavigationStack { ContentRuleEditor(field:field,draft:$draft) }
        }
        .sheet(item:$preview) { imported in
            NavigationStack { ContentRulePreview(imported:imported,draft:$draft) }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json,.plainText]) { result in
            guard !library.privacy.locked else { return }
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom:url)
                defer { try? file.close() }
                let data = try file.read(upToCount:ContentFilterBackup.byteLimit + 1) ?? Data()
                try prepareImport(data)
            } catch { message = error.localizedDescription }
        }
        .fileExporter(isPresented:$exporting,document:document,contentType:.json,defaultFilename:filename) { result in
            document = nil
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .problem($message)
    }

    private func load() {
        do {
            let policy = try ContentFilterPolicy.decoded(stored)
            draft = policy.backup
            originalRepeated = repeated
            draft.sharedRules.filterRepeatedReplies = repeated
            enabled = policy.enabled
            baseline = stored
        } catch {
            message = "无法读取原有内容过滤设置，已保留本机数据。"
        }
    }
    private func save() {
        guard !library.privacy.locked,baseline != nil,!stale else { return }
        do {
            let clean = try checkedDraft()
            let value = try ContentFilterPolicy.encode(clean,enabled:enabled)
            let useRepeated = clean.sharedRules.filterRepeatedReplies
            if originalRepeated != useRepeated {
                // Preserve author exemptions, AI detections and quick blocks made
                // in other windows. Never overwrite malformed local comment data.
                var latest = comments.isEmpty ? LocalCommentRules() : try JSONDecoder().decode(LocalCommentRules.self,from:comments)
                latest.detection.keywordFilteringEnabled = useRepeated
                latest.detection.repeated = useRepeated
                comments = try JSONEncoder().encode(latest)
                originalRepeated = useRepeated
            }
            stored = value
            baseline = value
            dismiss()
        } catch { message = error.localizedDescription }
    }
    private func checkedDraft() throws -> ContentFilterBackup {
        if !draft.sharedRules.keywords.isEmpty,draft.sharedRules.scopes.isEmpty {
            throw Failure("请至少选择一个共享屏蔽词的使用范围")
        }
        return try draft.checked()
    }
    private func prepareImport(_ data:Data) throws {
        guard !library.privacy.locked else { return }
        preview = ContentRuleImport(backup:try ContentFilterBackup.decode(data))
    }
    private func export(copy:Bool) {
        guard !library.privacy.locked else { return }
        do {
            let date = Date()
            let bytes = try checkedDraft().exported(at:date)
            if copy {
                UIPasteboard.general.setItems([["public.utf8-plain-text":String(decoding:bytes,as:UTF8.self)]],
                                             options:[.localOnly:true,.expirationDate:date.addingTimeInterval(120)])
                message = "已复制到本机剪贴板，两分钟后过期"
            } else {
                let format = DateFormatter()
                format.locale = Locale(identifier:"en_US_POSIX")
                format.dateFormat = "yyyyMMdd-HHmm"
                filename = "bilipai-content-filter-" + format.string(from:date)
                document = ProfileDocument(bytes)
                exporting = true
            }
        } catch { message = error.localizedDescription }
    }
    private var backupControls:some View {
        Section {
            Button("选择规则备份文件") { importing = true }
            HStack {
                Text("从剪贴板导入 JSON")
                Spacer()
                PasteButton(payloadType:String.self) { values in
                    guard let first = values.first else { return }
                    do { try prepareImport(Data(first.utf8)) }
                    catch { message = error.localizedDescription }
                }
            }
            Button("导出规则到文件") { export(copy:false) }
            Button("复制规则 JSON") { export(copy:true) }
        } header: { Text("规则备份") } footer: {
            Text("支持 BiliPai 内容过滤备份，最大 1 MB。导出当前草稿，含名单 UID、名称与屏蔽词，不含登录信息、插件总开关和独立 JSON 插件。请谨慎分享。")
        }.disabled(baseline == nil)
    }
    private func field(_ label:String,_ key:WritableKeyPath<ContentFilterBackup,String>,
                       help:String = "每行一条，不区分大小写。") -> some View {
        Button(label) {
            editing = ContentRuleField(title:label,help:help,text:draft[keyPath:key]) { value,text in
                value[keyPath:key] = text.trimmed
            }
        }
    }
    private func list(_ label:String,_ key:WritableKeyPath<ContentFilterBackup.Shared,[String]>,
                      help:String = "每行一个关键词，按包含匹配，不区分大小写。") -> some View {
        let terms = draft.sharedRules[keyPath:key]
        return Button {
            editing = ContentRuleField(title:label,help:help,text:terms.joined(separator:"\n")) { value,text in
                value.sharedRules[keyPath:key] = ContentFilterBackup.lines(text)
            }
        } label: {
            LabeledContent(label,value:String(terms.count))
        }
    }
    private func scope(_ label:String,_ key:String) -> some View {
        Toggle(label,isOn:Binding(get:{ draft.sharedRules.scopes.contains(key) },set:{ use in
            draft.sharedRules.scopes.removeAll { $0 == key }
            if use { draft.sharedRules.scopes.append(key) }
        }))
    }
    private var sharedRules:some View {
        Section("跨页面规则") {
            list("共享屏蔽词",\.keywords,help:"每行一条。例如“剧透”表示包含，“=水军”按词边界匹配，“开箱+推广”要求两词都出现，“regex:^广告”按正则匹配。")
            DisclosureGroup("使用范围") {
                scope("视频标题","VIDEO")
                scope("评论","COMMENT")
                scope("弹幕","DANMAKU")
                scope("动态","DYNAMIC")
            }
            Button("本机屏蔽用户 · \(draft.blockedUsers.count)") {
                let users = draft.blockedUsers
                editing = ContentRuleField(title:"本机屏蔽用户",help:"每行一个正整数 UID。仅保存在本机，保留原有用户的名称。",
                                           text:users.map { String($0.mid) }.joined(separator:"\n")) { value,text in
                    let names = Dictionary(users.map { ($0.mid,$0.name) },uniquingKeysWith:{ a,_ in a })
                    value.blockedUsers = try ContentFilterBackup.lines(text).map { line in
                        guard let mid = Int(line),mid > 0 else { throw Failure("请每行填写一个正整数 UID") }
                        return .init(mid:mid,name:names[mid] ?? "")
                    }
                }
            }
            Toggle("折叠短时间内的重复长评",isOn:$draft.sharedRules.filterRepeatedReplies)
        }
    }
    private func number(_ label:String,_ value:Binding<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("0",value:value,format:.number.grouping(.never))
                .multilineTextAlignment(.trailing).keyboardType(.numberPad)
                .frame(maxWidth:135).accessibilityLabel(label)
        }
    }
    @ViewBuilder private var videoRules:some View {
        Section("视频筛选") {
            Toggle("过滤商业推广",isOn:$draft.feedFilterConfig.filterSponsored)
            Toggle("过滤标题党",isOn:$draft.feedFilterConfig.filterClickbait)
            Toggle("屏蔽课堂视频",isOn:$draft.feedFilterConfig.blockCourseVideos)
            Toggle("屏蔽充电专属视频",isOn:$draft.feedFilterConfig.blockChargingVideos)
            Toggle("按分区过滤",isOn:$draft.feedFilterConfig.enableZoneFilter)
            field("分区关键词",\.feedFilterConfig.banWordForZone,help:"每行一条正则表达式，匹配视频主分区和子分区。")
            field("视频标签关键词",\.feedFilterConfig.banWordForTag)
            field("视频标题正则",\.sharedRules.videoTitlePattern)
            if !draft.sharedRules.adVideoKeywords.isEmpty {
                list("旧版广告关键词",\.adVideoKeywords)
            }
        }
        Section {
            number("最短时长（秒）",$draft.feedFilterConfig.minDurationForRcmd)
            number("最低播放量",$draft.feedFilterConfig.minPlayForRcmd)
            number("最低点赞率（%）",$draft.feedFilterConfig.minLikeRatioForRecommend)
        } header: { Text("视频门槛") } footer: {
            Text("设为 0 可关闭对应门槛。没有提供时长、播放量或点赞数时保留视频。")
        }
        Section {
            Toggle("应用于热门",isOn:$draft.feedFilterConfig.applyToHotVideos)
            Toggle("应用于排行",isOn:$draft.feedFilterConfig.applyToRankVideos)
            Toggle("应用于搜索",isOn:$draft.feedFilterConfig.applyToSearch)
            Toggle("推荐时豁免已关注 UP 主",isOn:$draft.feedFilterConfig.exemptFilterForFollowed)
            Button("视频白名单 · \(draft.feedFilterConfig.whitelistMids.count)") {
                let users = draft.feedFilterConfig.whitelistMids
                let lines = users.keys.sorted().map { String($0) }.joined(separator:"\n")
                editing = ContentRuleField(title:"视频白名单",help:"每行一个正整数 UID。优先保留这些 UP 主的视频，但不会解除本机屏蔽用户。",
                                           text:lines) { value,text in
                    var result = [Int:String]()
                    for line in ContentFilterBackup.lines(text) {
                        guard let mid = Int(line),mid > 0 else { throw Failure("请每行填写一个正整数 UID") }
                        result[mid] = users[mid] ?? line
                    }
                    value.feedFilterConfig.whitelistMids = result
                }
            }
        } header: { Text("筛选范围") } footer: {
            Text("播放页推荐列表会按需向哔哩哔哩查询缺失的分区和标签。查询失败时保留原视频。单独设置的推荐标签仍然生效。")
        }
    }
    private var danmakuRules:some View {
        Section {
            Toggle("弹幕用户与旧版关键词屏蔽",isOn:$draft.feedFilterConfig.enableDanmakuFilter)
            field("屏蔽的用户 ID 或哈希",\.feedFilterConfig.danmakuBlockedUserIds,help:"可用逗号或换行分隔，按包含匹配。")
            if !draft.sharedRules.legacyDanmakuKeywords.isEmpty {
                list("旧版弹幕关键词",\.legacyDanmakuKeywords)
            }
            Toggle("高亮同传与翻译弹幕",isOn:$draft.feedFilterConfig.enableDanmakuHighlight)
            field("高亮关键词",\.feedFilterConfig.danmakuHighlightKeywords,help:"可用逗号或换行分隔，按包含匹配。")
        } header: { Text("弹幕增强") } footer: {
            Text("共享屏蔽词是否用于弹幕由上方使用范围控制。播放器内的独立弹幕屏蔽列表保持原样。")
        }
    }
    private var listRules:some View {
        Section("推荐与直播") {
            list("推荐标题",\.recommendationTitleBlocks)
            list("推荐 UP 主名称",\.recommendationUpNameBlocks)
            list("直播标题",\.liveTitleBlocks)
            list("主播名称",\.liveUpNameBlocks)
            list("直播分区",\.liveAreaBlocks)
            Toggle("直播分区仅用于推荐",isOn:$draft.sharedRules.liveAreaBlocksRecommendOnly)
        }
    }
}

private struct ContentRuleField:Identifiable {
    let id = UUID()
    let title,help,text:String
    let apply:(inout ContentFilterBackup,String) throws -> Void
}

private struct ContentRuleEditor:View {
    @Environment(\.dismiss) private var dismiss
    let field:ContentRuleField
    @Binding var draft:ContentFilterBackup
    @State private var text:String
    @State private var message:String?
    init(field:ContentRuleField,draft:Binding<ContentFilterBackup>) {
        self.field = field
        _draft = draft
        _text = State(initialValue:field.text)
    }
    var body:some View {
        Form {
            Section {
                TextEditor(text:$text).frame(minHeight:190).autocorrectionDisabled()
                    .textInputAutocapitalization(.never).accessibilityLabel(field.title)
            } footer: { Text(field.help) }
        }
        .privacySensitive()
        .navigationTitle(field.title)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement:.confirmationAction) {
                Button("完成") {
                    do {
                        guard text.utf8.count <= ContentFilterBackup.byteLimit else { throw Failure("规则不能超过 1 MB") }
                        var candidate = draft
                        try field.apply(&candidate,text)
                        _ = try candidate.checked()
                        draft = candidate
                        dismiss()
                    } catch { message = error.localizedDescription }
                }
            }
        }
        .problem($message)
    }
}

private struct ContentRuleImport:Identifiable {
    let id = UUID()
    let backup:ContentFilterBackup
}

private struct ContentRulePreview:View {
    @Environment(\.dismiss) private var dismiss
    let imported:ContentRuleImport
    @Binding var draft:ContentFilterBackup
    @State private var replace = false
    @State private var message:String?
    var body:some View {
        let stats = imported.backup.summary
        Form {
            Section("文件内容") {
                LabeledContent("共享屏蔽词",value:String(stats.keywords))
                LabeledContent("分区关键词",value:String(stats.zones))
                LabeledContent("视频标签关键词",value:String(stats.tags))
                LabeledContent("推荐与直播规则",value:String(stats.lists))
                LabeledContent("弹幕规则",value:String(stats.danmaku))
                LabeledContent("视频白名单",value:String(stats.whitelist))
                LabeledContent("本机屏蔽用户",value:String(stats.users))
                LabeledContent("已开启的选项",value:String(stats.switches))
            }
            Section {
                Picker("导入方式",selection:$replace) {
                    Text("合并").tag(false)
                    Text("替换").tag(true)
                }.pickerStyle(.segmented)
            } footer: {
                Text(replace ? "替换当前草稿中的名单、阈值与分项开关，保留本机总开关。返回设置页后点击保存才会生效。" :
                               "合并名单、关键词和范围，保留本机阈值与开关。返回设置页后点击保存才会生效。")
            }
            Button("应用到草稿",role:replace ? .destructive : nil) {
                do {
                    draft = try replace ? imported.backup : draft.merging(imported.backup)
                    dismiss()
                } catch { message = error.localizedDescription }
            }
        }
        .navigationTitle("导入预览")
        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
        .problem($message)
    }
}
