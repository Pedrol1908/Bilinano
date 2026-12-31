// GPL-3.0 · SponsorBlockConfigStore: server, user id and per-category behavior.
import SwiftUI

enum SponsorMarkerPaint {
    static func color(_ category:String,_ colors:[String:String]) -> Color {
        if let hex = colors[category] { return Color(paiHex:hex) }
        if let definition = SponsorBlock.category(category) { return Color(paiHex:definition.color) }
        return Color(paiHex:"#FDE68A").opacity(0.72)
    }
}

private struct SponsorColors:View {
    @Binding var config:SponsorBlockConfig
    @Environment(\.self) private var environment
    private func binding(_ category:SponsorCategoryInfo) -> Binding<Color> {
        Binding(get:{ Color(paiHex:config.markerColors[category.key] ?? category.color) },
                set:{ color in
            let rgb = color.resolve(in:environment)
            func channel(_ component:Float) -> Int { Int((min(1,max(0,component))*255).rounded()) }
            let value = String(format:"#%02X%02X%02X",channel(rgb.red),channel(rgb.green),channel(rgb.blue))
            var custom = config.markerColors
            custom[category.key] = value
            config.categoryColorHex = custom
        })
    }
    var body:some View {
        Form {
            Section {
                ForEach(SponsorBlock.categories,id:\.key) { category in
                    let selected = config.markerColors[category.key]
                    HStack {
                        ColorPicker(selection:binding(category),supportsOpacity:false) {
                            VStack(alignment:.leading,spacing:3) {
                                Text(category.title)
                                Text(selected ?? "跟随默认颜色").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if selected != nil {
                            Button {
                                config.categoryColorHex?.removeValue(forKey:category.key)
                            } label: { Image(systemName:"arrow.counterclockwise") }
                            .buttonStyle(.borderless).accessibilityLabel("还原" + category.title + "颜色")
                        }
                    }
                }
                Button("还原全部颜色") { config.categoryColorHex = nil }.disabled(config.markerColors.isEmpty)
            } footer: {
                Text("返回空降助手设置并保存后生效。更改颜色不会改变跳过规则。整段标签只在片段列表中显示。")
            }
        }.navigationTitle("片段标记颜色")
    }
}

struct SponsorBlockSettings: View {
    @State private var config = SponsorBlock.config()
    @State private var server = ""
    @State private var backups = ""
    @State private var userID = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("启用空降助手", isOn:$config.enabled)
                Toggle("在视频列表标记「恰饭」",isOn:Binding(get:{config.feedBadgeEnabled != false},
                                                       set:{config.feedBadgeEnabled = $0}))
                    .accessibilityIdentifier("sponsor-feed-badges")
                    .disabled(!config.enabled)
                Picker("片段来源",selection:Binding(get:{config.mode},set:{config.dataSourceMode = $0})) {
                    ForEach(SponsorMode.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                if config.mode != .localOnly {
                    Toggle("允许向社区投稿",isOn:Binding(get:{config.contributionEnabled == true},
                                                         set:{config.contributionEnabled = $0}))
                }
                NavigationLink("跳过统计与最近记录") { SponsorInsightView() }
                NavigationLink("本地片段库、UP 主规则与白名单") { SponsorLibraryView() }
                if config.localEnabled {
                    Toggle("本地自动识别",isOn:Binding(get:{
                        config.localAutoDetectEnabled != false
                    },set:{ config.localAutoDetectEnabled = $0 }))
                    if config.localAutoDetectEnabled != false {
                        Toggle("根据视频章节识别",isOn:Binding(get:{
                            config.localDetectChaptersEnabled != false
                        },set:{ config.localDetectChaptersEnabled = $0 }))
                        .accessibilityIdentifier("sponsor-offline-chapters")
                        Toggle("根据在线 AI 总结识别",isOn:Binding(get:{
                            config.localDetectAiSummaryEnabled != false
                        },set:{ config.localDetectAiSummaryEnabled = $0 }))
                        Toggle("根据在线字幕识别",isOn:Binding(get:{
                            config.localDetectSubtitlesEnabled != false
                        },set:{ config.localDetectSubtitlesEnabled = $0 }))
                        Toggle("根据在线评论指路识别",isOn:Binding(get:{
                            config.localDetectCommentsEnabled != false
                        },set:{ config.localDetectCommentsEnabled = $0 }))
                        Toggle("根据在线弹幕指路识别",isOn:Binding(get:{
                            config.localDetectDanmakuEnabled != false
                        },set:{ config.localDetectDanmakuEnabled = $0 }))
                        Toggle("低置信度结果仅手动跳过",isOn:Binding(get:{
                            config.localLowConfidenceManualOnly != false
                        },set:{config.localLowConfidenceManualOnly = $0}))
                    }
                }
                Picker("进度条标记",selection:Binding(get:{config.progressMode},set:{config.markerMode = $0})) {
                    Text("全部片段").tag("all")
                    Text("仅赞助").tag("sponsor")
                    Text("隐藏").tag("off")
                }
                NavigationLink("片段标记颜色") { SponsorColors(config:$config) }
                Toggle("显示跳过提示",isOn:Binding(get:{config.skipToast != false},set:{config.skipToast = $0}))
                Toggle("自动跳过后显示 5 秒撤销条",isOn:Binding(
                    get:{config.skipUndoBannerEnabled == true},set:{config.skipUndoBannerEnabled = $0}))
                    .accessibilityIdentifier("sponsor-enable-undo")
                Stepper("最短跳过时长 \(config.minimumSeconds ?? 0) 秒",
                        value:Binding(get:{Int(config.minimum)},set:{config.minimumSeconds = $0}),in:0...300)
            } footer: {
                Text("仅本地时不连接社区服务器。远程优先会用本地标注和 UP 主规则补充未覆盖区间。选择社区来源后，新下载会保存当前分 P 的片段。离线播放仅使用相同服务器的缓存。没有可用的社区片段时，可根据章节识别。开启在线 AI 总结识别后，登录用户播放普通视频时可能请求哔哩哔哩的总结。字幕识别优先使用已加载的中文字幕，缺少时可下载官方字幕。评论识别会读取第一页热评与置顶内容。弹幕识别独立于弹幕显示开关，最多抽取 6 段。识别可能有误。打开列表标记后，会按片段来源查询可见视频是否含赞助片段。旧版自定义服务器需要发送 BV 号。")
            }
            SponsorDailySettings(config:$config)
            if config.mode != .localOnly {
                Section("服务器") {
                    TextField("服务器地址", text: $server).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("恢复默认") { server = SponsorBlock.defaultBase }
                    if let hint = SponsorBlock.normalizeServerURL(server) {
                        Text("实际使用 " + SponsorBlock.resolveServerURL(server)).font(.caption).foregroundStyle(.secondary)
                        if hint != SponsorBlock.resolveServerURL(server) {
                            Text("旧地址会回落到默认服务器").font(.caption2).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("需要 http(s) 地址，不能带查询、锚点或账号").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    TextField("每行一个服务器地址",text:$backups,axis:.vertical)
                        .lineLimit(2...8).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("清空自定义备用地址") { backups = "" }.disabled(backups.isEmpty)
                } header: {
                    Text("空降助手备用服务器")
                } footer: {
                    Text("最多 8 个，按顺序尝试。默认主站未指定备用地址时使用上游内置备站。备用查询只发送视频哈希前缀。")
                }
                Section {
                    Toggle("允许社区统计跳过次数",isOn:Binding(
                        get:{ config.communityTrackingEnabled == true },
                        set:{ config.communityTrackingEnabled = $0 }))
                    if config.communityTrackingEnabled == true {
                        ForEach(trackingServers,id:\.self) { value in
                            Text(verbatim:value).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("独立于本机统计和投稿。保存后，跳过社区片段时只向提供该片段的 HTTPS 服务器发送片段编号。无痕、离线和本地片段不发送。")
                }
                Section("用户 ID") {
                    TextField("至少 30 位字母数字", text: $userID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("随机生成") { userID = SponsorBlock.generateUserID() }
                    if let problem = SponsorBlock.validateUserID(userID) {
                        Text(problem).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("格式正确").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                ForEach(SponsorBlock.categories, id: \.key) { category in
                    Picker(selection: Binding(get: { config.behavior(category.key) }, set: { value in
                        config.behaviors[category.key] = value.rawValue
                    })) {
                        ForEach(category.actions.contains("skip") || category.actions.contains("mute") ?
                                SponsorBehavior.allCases : [.marker,.disabled], id: \.self) { value in
                            Text(value.label).tag(value)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.title)
                            Text(category.detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("片段类别")
            } footer: {
                Text("手动跳过提示出现时，后续重叠的自动操作会等到你选择或片段结束。拖回重播不会重置“跳过一次”。")
                if config.localEnabled {
                    Text("本地片段冲突时，先保留达到最短时长的片段，再按手动标记、UP 规则、章节、AI 总结、评论、弹幕和字幕的顺序取舍。")
                }
                Text("静音片段只临时降低应用音量，整段标签和精彩时刻不会自动跳转。")
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                Button("保存设置") { save() }
            }
        }
        .navigationTitle("社区片段")
        .onAppear {
            if server.isEmpty {
                server = config.serverURL
                backups = (config.fallbackServerBaseUrls ?? []).joined(separator:"\n")
            }
            if userID.isEmpty { userID = config.userID.isEmpty ? SponsorBlock.generateUserID() : config.userID }
        }
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("保存") { save() } } }
    }

    private var trackingServers:[String] {
        SponsorBlockConfig.readPool(primary:server,backups:backups.components(separatedBy:.newlines))
            .filter { URL(string:$0)?.scheme?.lowercased() == "https" }
    }
    private func save() {
        let candidates = backups.components(separatedBy:.newlines).map(\.trimmed).filter { !$0.isEmpty }
        guard candidates.allSatisfy({ SponsorBlock.normalizeServerURL($0) != nil }) else {
            message = "备用地址无效，请每行填写一个完整的服务器地址。"
            return
        }
        let primary = SponsorBlock.normalizeServerURL(server) ?? SponsorBlock.defaultBase
        let distinct = Set(candidates.map { SponsorBlock.resolveServerURL($0) }).subtracting([SponsorBlock.resolveServerURL(primary)])
        guard distinct.count <= 8 else { message = "最多可设置 8 个不同的备用服务器。"; return }
        config.serverURL = primary
        config.fallbackServerBaseUrls = SponsorBlockConfig.normalizedFallbacks(candidates,primary:primary)
        backups = (config.fallbackServerBaseUrls ?? []).joined(separator:"\n")
        config.userID = userID.trimmed
        if config.enabled, config.mode != .localOnly, SponsorBlock.validateUserID(config.userID) != nil {
            message = "用户 ID 格式不正确，已保存但不启用服务器"
        } else {
            message = "已保存"
        }
        let previous = SponsorBlock.config()
        config.categoryColorHex = config.markerColors
        if config.mode == .localOnly { config.communityTrackingEnabled = false }
        if previous.communityTrackingEnabled == true,previous.readServers != config.readServers {
            config.communityTrackingEnabled = false
            message = "服务器已更改，社区跳过统计已关闭。可确认新地址后重新开启。"
        }
        config.communityTrackingServers = config.communityTrackingEnabled == true ? trackingServers : nil
        SponsorBlock.save(config)
        Task {
            if previous.readServers != config.readServers {
                await SponsorSegmentLoader.shared.clear()
            }
            NotificationCenter.default.post(name:.sponsorChanged,object:nil)
        }
    }
}

private struct SponsorRowEditor: View {
    @Binding var fields: SponsorFields
    let engine: Transport
    let defaultEnd: String
    private var now: String { SponsorBlockContribution.formatTime(SponsorBlockContribution.ms(engine.clock) ?? 0) }
    private var actions: [String] { SponsorBlockContribution.actions(fields.category) }
    var body: some View {
        Picker("类别",selection:$fields.category) {
            ForEach(SponsorBlock.categories,id:\.key) { item in Text(item.title).tag(item.key) }
        }
        .onChange(of:fields.category) {
            if !actions.contains(fields.action) { fields.action = actions.first ?? "skip" }
        }
        Picker("动作",selection:$fields.action) {
            ForEach(actions,id:\.self) { value in Text(SponsorBlockContribution.actionTitle(value)).tag(value) }
        }
        if fields.action != "full" {
            HStack {
                Text("开始")
                TextField("00:00.000",text:Binding(get:{fields.start ?? "00:00.000"},set:{fields.start = $0}))
                    .monospacedDigit().keyboardType(.numbersAndPunctuation)
                Button("用当前进度") { fields.start = now }.buttonStyle(.borderless)
            }
            if fields.action != "poi" {
                HStack {
                    Text("结束")
                    TextField("00:00.000",text:Binding(get:{fields.end ?? defaultEnd},set:{fields.end = $0}))
                        .monospacedDigit().keyboardType(.numbersAndPunctuation)
                    Button("用当前进度") { fields.end = now }.buttonStyle(.borderless)
                }
            }
        }
    }
}

// The creator toggle also works before a remote catalog has arrived and
// when the current part has no segments. Read the store independently.
private struct SponsorCreatorToggle:View {
    let item:Media
    @State private var enabled:Bool?
    @State private var busy = false
    @State private var errorMessage:String?
    @State private var refresh = UUID()

    var body:some View {
        Toggle(isOn:Binding(get:{ enabled == true },set:set)) {
            VStack(alignment:.leading,spacing:4) {
                Text("加入 UP 主白名单")
                Text(verbatim:item.name.or(String(item.mid)) + " · 仅手动跳过")
                    .font(.caption).foregroundStyle(.secondary)
                if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
            }
        }
        .disabled(busy || enabled == nil)
        .accessibilityIdentifier("sponsor-current-whitelist")
        .onReceive(NotificationCenter.default.publisher(for:.sponsorChanged)) { _ in refresh = UUID() }
        .task(id:refresh) {
            do {
                let value = try await SponsorStore.shared.read()
                guard !Task.isCancelled else { return }
                enabled = value.isWhitelisted(item.mid)
                errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                enabled = nil
                errorMessage = "无法读取白名单"
            }
        }
    }
    private func set(_ value:Bool) {
        guard !busy,enabled != nil,item.mid > 0 else { return }
        let mid = item.mid,name = item.name
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await SponsorStore.shared.edit {
                    $0.setWhitelisted(value,mid:mid,name:name,now:$1)
                }
                enabled = result.isWhitelisted(mid)
                errorMessage = nil
                NotificationCenter.default.post(name:.sponsorChanged,object:nil)
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

struct SponsorBlockCompose: View {
    let engine: Transport
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SponsorFields] = []
    @State private var original: [SponsorFields] = []
    @State private var preview:SponsorPreviewPolicy?
    @Environment(\.scenePhase) private var phase
    private func previewPlan(_ row:SponsorFields) -> SponsorPreviewPolicy? {
        guard let target,target == engine.draftTarget,let duration = SponsorBlockContribution.ms(engine.duration),
              let draft = row.draft(defaultEnd:defaultEnd,duration:duration) else { return nil }
        return SponsorPreviewPolicy(draft,duration:duration,target:target)
    }
    @State private var restored = false
    @State private var target: SponsorDraftTarget?
    @State private var supplement:UUID?
    @State private var supplementMessage:String?
    @AppStorage("privateMode") private var privateMode = false
    @State private var defaultEnd = ""
    @State private var message: String?
    @State private var busy = false
    @State private var submitted = false
    @State private var config = SponsorBlock.config()
    @State private var confirming = false
    @State private var pending:SponsorSubmission?
    @State private var localReceipt:SponsorSubmission?
    @State private var editorVisit:UUID?
    @State private var unconfirmed = false
    private var drafts: [SponsorSegmentDraft]? {
        guard let duration = SponsorBlockContribution.ms(engine.duration),duration > 0,!entries.isEmpty else { return nil }
        let rows = entries.compactMap { $0.draft(defaultEnd:defaultEnd,duration:duration) }
        var seen = Set<SponsorSegmentDraft>()
        return rows.count == entries.count ? rows.filter { seen.insert($0).inserted } : nil
    }
    private var remote: Bool { !privateMode && config.sends(offline:engine.offline) }
    private var submitTitle: String {
        if busy { return "处理中…" }
        if remote { return config.localEnabled ? "保存到本地并提交社区" : "提交到社区" }
        if privateMode && !config.localEnabled { return "无痕模式下不向社区投稿" }
        return config.localEnabled ? "保存到本地" : "请先启用本地标注或允许社区投稿"
    }
    private var submission:SponsorSubmission? {
        guard let target,target == engine.draftTarget,let drafts else { return nil }
        return SponsorSubmission(target:target,settings:config,duration:engine.duration,
                                 drafts:drafts,offline:engine.offline,privateMode:privateMode)
    }
    private func accepts(_ plan:SponsorSubmission) -> Bool {
        editorVisit == engine.sponsorEditorVisit &&
        plan.accepts(engine.draftTarget,settings:SponsorBlock.config(),offline:engine.offline,
                     privateMode:UserDefaults.standard.bool(forKey:"privateMode"))
    }
    private func request(_ plan:SponsorSubmission) {
        guard !busy,phase == .active,preview == nil,supplement == nil,
              accepts(plan) else { message = "播放或设置已变化，请重新确认"; return }
        if plan.sends { pending = plan; confirming = true }
        else { submit(plan) }
    }
    @ViewBuilder private func savedSection(_ saved:SponsorSubmission) -> some View {
        Section {
            Label("已保存到本地 · \(saved.drafts.count) 个片段",systemImage:"checkmark.circle")
            Text(message ?? "社区提交未确认").foregroundStyle(.secondary)
            if accepts(saved) {
                if unconfirmed { refreshAfterSubmission }
                if !engine.sponsorSegments.isEmpty {
                    NavigationLink("查看本集片段") { segmentList }
                }
                Button(busy ? "提交中…" : "仅重试社区提交") { request(saved) }
                    .accessibilityIdentifier("sponsor-retry-remote")
            } else {
                Text("播放或设置已变更，请关闭后重新打开空降助手。").font(.caption)
            }
            Button("完成") { dismiss() }
        } footer: {
            Text("重试仅发送原来的标注。网络中断时服务器可能已经收到，可先关闭并查看本集片段。")
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                if let saved = localReceipt {
                    savedSection(saved)
                } else {
                    editor
                }
            }
            .disabled(busy || preview != nil)
            .navigationTitle("空降助手").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) } }
            .confirmationDialog(unconfirmed ? "上次投稿可能已送达，仍向 \(pending?.settings.activeServer ?? "") 提交？" :
                                "向 \(pending?.settings.activeServer ?? "") 提交本视频的标注？",
                                isPresented:$confirming,titleVisibility:.visible,presenting:pending) { plan in
                Button(localReceipt == nil ? "确认提交" : "确认仅重试社区提交") { submit(plan) }
                Button("取消",role:.cancel) { pending = nil }
            }
        }
        .opacity(preview == nil ? 1 : 0)
        .allowsHitTesting(preview == nil)
        .accessibilityHidden(preview != nil)
        .overlay(alignment:.bottom) {
            if let plan = preview {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text("正在预览跳过效果").font(.headline)
                        Text(SponsorBlockContribution.formatTime(plan.start) + " → " +
                             SponsorBlockContribution.formatTime(plan.end)).font(.caption.monospacedDigit())
                    }
                    Spacer()
                    Button("结束预览") { preview = nil }.buttonStyle(.bordered)
                }.padding().background(.regularMaterial,in:.rect(cornerRadius:18)).padding(.horizontal,8)
            }
        }
        .presentationDetents(preview == nil ? [.large] : [.height(106)])
        .presentationBackground(preview == nil ? Color.paper : Color.clear)
        .interactiveDismissDisabled(busy || preview != nil)
        .task(id:preview?.id) {
            guard let plan = preview else { return }
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            guard !Task.isCancelled,preview?.id == plan.id else { return }
            let result = await engine.previewSponsor(plan)
            if !Task.isCancelled,preview?.id == plan.id {
                preview = nil
                message = result
            }
        }
        .onChange(of:phase) { if phase != .active { preview = nil } }
        .onReceive(NotificationCenter.default.publisher(for:.sponsorChanged)) { _ in config = SponsorBlock.config() }
        .onAppear {
            guard entries.isEmpty else { return }
            target = engine.draftTarget
            editorVisit = engine.sponsorEditorVisit
            let saved = target.flatMap { engine.restoreSponsor($0) }
            restored = saved != nil
            entries = saved ?? [SponsorFields()]
            original = entries
            defaultEnd = SponsorBlockContribution.formatTime(SponsorBlockContribution.ms(engine.clock) ?? 0)
        }
        .onChange(of:engine.draftTarget) { if engine.draftTarget != target { dismiss() } }
        .onDisappear {
            if editorVisit == engine.sponsorEditorVisit,!submitted,let target,restored || entries != original {
                engine.rememberSponsor(entries,target:target)
            }
            editorVisit = nil
        }
    }

    @ViewBuilder private var editor:some View {
        Section {
            NavigationLink("空降助手设置") { SponsorBlockSettings() }
            NavigationLink("跳过统计与最近记录") { SponsorInsightView() }
            NavigationLink("本地片段库、UP 主规则与白名单") { SponsorLibraryView(current:engine.source) }
            if let item = engine.source,item.mid > 0,target != nil,target == engine.draftTarget {
                SponsorCreatorToggle(item:item).id(item.mid)
            }
            if !engine.sponsorSegments.isEmpty {
                NavigationLink("本集片段 · \(engine.sponsorSegments.count)") { segmentList }
            }
            if engine.offline,!config.activeServer.isEmpty,!privateMode,let target {
                Button {
                    supplementMessage = nil
                    supplement = UUID()
                } label: {
                    HStack {
                        Text("联网补齐本集空降片段")
                        if supplement != nil { ProgressView() }
                    }
                }
                .accessibilityIdentifier("offline-sponsor-supplement")
                .disabled(supplement != nil)
                .task(id:supplement) {
                    guard let request = supplement else { return }
                    defer { if supplement == request { supplement = nil } }
                    do {
                        let result = try await engine.supplementSponsor(for:target,config:config)
                        if !Task.isCancelled { supplementMessage = result }
                    } catch is CancellationError {
                        if !Task.isCancelled { supplementMessage = "播放或设置已变化，未写入" }
                    } catch {
                        if !Task.isCancelled { supplementMessage = "补齐失败，已保留原缓存。 " + error.localizedDescription }
                    }
                }
                Text(supplementMessage ?? "沿用下载网络设置，仅补齐片段。默认服务器不可用时可能访问备用服务器。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            Text("同一账号、视频与分 P 内，关闭后 5 分钟可继续编辑。未手动设置的结束时间随重开时的进度更新。")
        }
        ForEach($entries) { $entry in
            Section {
                SponsorRowEditor(fields:$entry,engine:engine,defaultEnd:defaultEnd)
                if entry.action == "skip" {
                    let choice = previewPlan(entry)
                    Button("预览跳过效果",systemImage:"play.rectangle") {
                        if !busy,phase == .active,preview == nil,engine.canPreviewSponsor {
                            message = nil
                            preview = choice
                        }
                    }.disabled(choice == nil || !engine.canPreviewSponsor || supplement != nil)
                    .accessibilityIdentifier("sponsor-draft-preview")
                }
                if entries.count > 1 {
                    Button("移除此段",role:.destructive) {
                        let id = entry.id
                        entries.removeAll { $0.id == id }
                    }
                }
            } header: { Text("标记片段") }
        }
        Section {
            Button("添加片段") { entries.append(SponsorFields()) }
            if unconfirmed,remote { refreshAfterSubmission }
            if privateMode,config.localEnabled {
                Text("无痕模式下只保存到本地，不向社区投稿。").font(.caption)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            Button(submitTitle) {
                if let submission { request(submission) }
            }.disabled(busy || supplement != nil || drafts == nil || target == nil || (!remote && !config.localEnabled))
        } footer: {
            Text("输入秒数、分:秒.毫秒或时:分:秒。普通片段结束必须晚于开始，精彩时刻只填开始。")
        }
    }

    private var refreshAfterSubmission:some View {
        Button("重新读取本集片段",systemImage:"arrow.clockwise") {
            guard phase == .active,!busy,editorVisit == engine.sponsorEditorVisit,
                  target == engine.draftTarget,config == SponsorBlock.config(),
                  !UserDefaults.standard.bool(forKey:"privateMode"),remote else { return }
            engine.refreshSponsor(reloadRemote:true)
        }
        .disabled(privateMode || !remote)
        .accessibilityHint("只刷新片段列表，不重新投稿")
    }
    private struct Correction:Identifiable {
        let id = UUID()
        let selection:UUID
        let category:SponsorCategoryInfo
    }
    private typealias Feedback = SponsorSegmentInfo.Feedback
    @State private var selectedFeedback:Feedback?
    @State private var feedbackFailure:String?
    @State private var correction:Correction?
    @State private var segmentNotice:String?
    private var segmentList: some View {
        let settings = config.applyingWhitelist(engine.sponsorWhitelisted)
        return List {
            if let item = engine.source,item.mid > 0,target != nil,target == engine.draftTarget {
                SponsorCreatorToggle(item:item).id(item.mid)
            }
            ForEach(engine.sponsorSegments,id:\.identity) { row in
                segmentEntry(SponsorSegmentInfo(row:row,behavior:settings.behavior(row)))
            }
        }.navigationTitle("本集片段")
        .alert("片段操作未完成",isPresented:Binding(get:{ segmentNotice != nil },set:{ if !$0 { segmentNotice = nil } })) {
            Button("知道了",role:.cancel) {}
        } message: { Text(segmentNotice ?? "") }
        .navigationDestination(isPresented:Binding(get:{ selectedFeedback != nil },set:{ visible in
            if !visible { selectedFeedback = nil; correction = nil; feedbackFailure = nil }
        })) {
            if let selectedFeedback { voteOptions(selectedFeedback) }
        }
    }
    private func segmentSummary(_ info:SponsorSegmentInfo,expanded:Bool) -> some View {
        let row = info.row
        return VStack(alignment:.leading,spacing:8) {
            HStack(spacing:8) {
                Circle().fill(SponsorMarkerPaint.color(row.category,config.markerColors))
                    .frame(width:11,height:11).accessibilityHidden(true)
                Text(info.title).font(.headline)
            }
            Text(info.range).font(.subheadline.monospacedDigit())
            Text(info.detail(offline:engine.offline))
                .font(.caption).foregroundStyle(.secondary)
            if let note = info.explanation(offline:engine.offline,privateMode:privateMode) {
                Text(verbatim:note).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 2).privacySensitive()
                    .accessibilityIdentifier("sponsor-source-note")
            }
            if !privateMode,let receipt = engine.sponsorFeedback.receipt,receipt.row == row {
                Text(receipt.message).font(.caption).accessibilityIdentifier("sponsor-feedback-receipt")
            }
        }
    }
    private func segmentEntry(_ info:SponsorSegmentInfo) -> some View {
        let row = info.row
        let revision = engine.sponsorFeedback.revision
        let settings = config
        let selection = Feedback(info,target:target,revision:revision,settings:settings,
                                 offline:engine.offline,privacy:privateMode)
        return VStack(alignment:.leading,spacing:8) {
            if let selection {
                Button {
                    guard canAct(selection),selectedFeedback == nil else {
                        segmentNotice = "片段或播放设置已变化，请重新选择。"
                        return
                    }
                    feedbackFailure = nil
                    correction = nil
                    selectedFeedback = selection
                } label: {
                    HStack(alignment:.center,spacing:8) {
                        segmentSummary(info,expanded:false)
                        Spacer(minLength:4)
                        Label("反馈",systemImage:"chevron.forward").font(.footnote)
                            .labelStyle(.titleAndIcon).foregroundStyle(.tint).fixedSize()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(engine.sponsorFeedback.busy)
                    .accessibilityHint("查看此片段的来源、投票和类别选项")
                    .accessibilityIdentifier("sponsor-segment-feedback")
            } else {
                segmentSummary(info,expanded:false)
            }
            HStack {
                if settings.enabled,let jump = info.jump {
                    Button(jump.label,systemImage:jump == .skip ? "forward.end" : "scope") {
                        let effective = config.applyingWhitelist(engine.sponsorWhitelisted)
                        guard phase == .active,let target,target == engine.draftTarget,
                              settings == SponsorBlock.config(),revision == engine.sponsorFeedback.revision,
                              info.acceptsJump(rows:engine.sponsorSegments,effective:effective) else {
                            segmentNotice = "片段或播放设置已变化，请重新选择。"
                            return
                        }
                        if engine.jumpToSponsor(row,for:target) { dismiss() }
                        else { segmentNotice = "当前无法调整播放位置，请等待播放器就绪后重试。" }
                    }
                    .frame(minHeight:44)
                    .accessibilityLabel(Text(jump.label + " · " + info.title + " · " + info.range))
                    .accessibilityHint(Text(jump == .skip ? "跳到片段结束位置" : "定位到片段开始位置"))
                    .accessibilityIdentifier("sponsor-segment-" + (jump == .skip ? "skip" : "locate"))
                }
                Spacer()
                if !row.local && !engine.offline && privateMode {
                    Text("无痕模式下不发送社区反馈").font(.caption).foregroundStyle(.secondary)
                } else if row.canHideCached(config,offline:engine.offline) {
                    Button("本机屏蔽") { engine.hideCachedSponsor(row,for:target,revision:revision) }
                        .disabled(engine.sponsorFeedback.busy)
                        .accessibilityHint("仅在本机隐藏，可在本地片段库恢复")
                }
            }.buttonStyle(.borderless)
        }.padding(.vertical,4)
    }
    private func current(_ choice:Feedback) -> Bool {
        editorVisit == engine.sponsorEditorVisit && choice.target == target &&
            choice.valid(target:engine.draftTarget,revision:engine.sponsorFeedback.revision,settings:config,
                         whitelisted:engine.sponsorWhitelisted,offline:engine.offline,
                         privacy:privateMode,rows:engine.sponsorSegments)
    }
    private func canAct(_ choice:Feedback) -> Bool {
        current(choice) && phase == .active && !busy && !engine.sponsorFeedback.busy &&
            choice.settings == SponsorBlock.config() &&
            choice.privacy == UserDefaults.standard.bool(forKey:"privateMode")
    }
    private func vote(_ choice:Feedback,up:Bool) {
        guard selectedFeedback?.id == choice.id,canAct(choice) else { return }
        if engine.voteSponsor(up,row:choice.info.row,revision:choice.revision) { dismiss() }
        else { feedbackFailure = "本次操作未发出，请返回片段列表重新选择。" }
    }
    private func voteOptions(_ choice:Feedback) -> some View {
        let local = choice.info.row.local
        return List {
            if selectedFeedback?.id == choice.id,current(choice) {
                Section { segmentSummary(choice.info,expanded:true) }
                Section {
                    Button(local ? "确认本地片段" : "赞",systemImage:"hand.thumbsup") { vote(choice,up:true) }
                    Button(local ? "本机屏蔽" : "踩",systemImage:"hand.thumbsdown") { vote(choice,up:false) }
                    if !choice.info.categories(offline:choice.offline).isEmpty {
                        NavigationLink(local ? "更改类别" : "建议更改类别") { categoryOptions(choice) }
                    }
                } footer: {
                    Text(local ? "确认、屏蔽和更改类别只在本机生效。" : "投票或类别建议会发送给此片段所属的社区服务器。")
                }.disabled(engine.sponsorFeedback.busy || phase != .active)
                if let feedbackFailure { Text(feedbackFailure).foregroundStyle(.secondary) }
            } else { staleFeedback }
        }.navigationTitle("片段反馈").navigationBarTitleDisplayMode(.inline)
    }
    private var staleFeedback:some View {
        ContentUnavailableView("片段已变化",systemImage:"arrow.clockwise",
                               description:Text("请返回本集片段，重新选择需要反馈的时间段。"))
    }
    private func categoryOptions(_ choice:Feedback) -> some View {
        let local = choice.info.row.local
        return List {
            if selectedFeedback?.id == choice.id,current(choice) {
                Section { segmentSummary(choice.info,expanded:true) }
                Section("选择新类别") {
                    ForEach(choice.info.categories(offline:choice.offline),id:\.key) { category in
                        Button {
                            guard selectedFeedback?.id == choice.id,canAct(choice),choice.accepts(category) else { return }
                            correction = Correction(selection:choice.id,category:category)
                        } label: {
                            HStack(spacing:10) {
                                Circle().fill(SponsorMarkerPaint.color(category.key,choice.settings.markerColors))
                                    .frame(width:11,height:11).accessibilityHidden(true)
                                Text(SponsorSegmentInfo.categoryTitle(category.key))
                            }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                        }
                    }
                }.disabled(engine.sponsorFeedback.busy || phase != .active)
                if let feedbackFailure { Text(feedbackFailure).foregroundStyle(.secondary) }
            } else { staleFeedback }
        }.navigationTitle(local ? "更改类别" : "建议更改类别").navigationBarTitleDisplayMode(.inline)
        .alert(item:$correction) { change in
            Alert(title:Text(local ? "修改本地类别" : "向社区建议修改类别"),
                  message:Text(choice.info.range + "\n" + choice.info.title + " → " +
                               SponsorSegmentInfo.categoryTitle(change.category.key)),
                  primaryButton:.default(Text(local ? "保存" : "提交建议")) {
                      guard selectedFeedback?.id == choice.id,change.selection == choice.id,
                            canAct(choice),choice.accepts(change.category) else { return }
                      if engine.changeSponsorCategory(choice.info.row,to:change.category.key,for:choice.target,
                                                     settings:choice.settings,revision:choice.revision) { dismiss() }
                      else { feedbackFailure = "本次修改未发出，请返回片段列表重新选择。" }
                  },secondaryButton:.cancel())
        }
        .onDisappear { correction = nil }
    }

    private func submit(_ plan:SponsorSubmission) {
        guard !busy,phase == .active,preview == nil,supplement == nil,
              let operation = plan.operation(after:localReceipt),
              localReceipt != nil || submission == plan,
              let item = engine.source,
              accepts(plan)
        else { message = "播放或设置已变化，请重新确认"; return }
        pending = nil
        busy = true
        message = nil
        Task { @MainActor in
            defer { busy = false }
            func stillCurrent() -> Bool {
                !Task.isCancelled && accepts(plan)
            }
            guard stillCurrent(),phase == .active else { return }
            if operation.local {
                do {
                    try await SponsorStore.shared.edit { value,now in
                        try value.save(plan.drafts,for:item,duration:plan.duration,now:now)
                    }
                } catch { message = "本地保存失败，草稿已保留。 " + error.localizedDescription; return }
                guard stillCurrent() else { message = "已保存到本地，播放或设置已变化，未向社区投稿"; return }
                submitted = true
                if operation.remote {
                    localReceipt = plan
                    engine.submittedSponsor(plan.target,posted:[])
                }
            }
            guard stillCurrent() else { message = "播放或设置已改变，已停止提交"; return }
            var posted:[SponsorSegment] = []
            if operation.remote {
                guard phase == .active else { message = "应用已离开前台，未发起社区提交"; return }
                do {
                    posted = try await SponsorBlockClient.submit(base:plan.settings.activeServer,
                        bvid:plan.target.bv,cid:plan.target.cid,userID:plan.settings.userID,
                        duration:plan.duration,drafts:plan.drafts)
                } catch {
                    guard stillCurrent() else { message = "播放或设置已变化，无法确认社区投稿结果"; return }
                    unconfirmed = SponsorFeedbackAction.unconfirmed(error)
                    message = SponsorBlockContribution.failure(error) + (localReceipt == nil ? "草稿已保留。" : "")
                    return
                }
                guard stillCurrent() else { message = "播放或设置已变化，无法确认社区投稿结果"; return }
            }
            submitted = true
            engine.submittedSponsor(plan.target,posted:posted)
            engine.notice = !operation.remote ? "已保存到本地空降库" :
                (plan.settings.localEnabled ? "已提交到社区并保存本地副本" : "已提交到社区")
            dismiss()
        }
    }
}
