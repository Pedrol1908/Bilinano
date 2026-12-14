// GPL-3.0 · SponsorBlockConfigStore: server, user id and per-category behavior.
import SwiftUI

struct SponsorBlockSettings: View {
    @State private var config = SponsorBlock.config()
    @State private var server = ""
    @State private var userID = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("启用社区片段", isOn: $config.enabled)
            } footer: {
                Text("片段由 SponsorBlock 兼容服务器提供；取段、自动跳过、提示条、投票与投稿都会使用这里的服务器与用户 ID。")
            }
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
            Section {
                ForEach(SponsorBlock.categories, id: \.key) { category in
                    Picker(selection: Binding(get: { config.behavior(category.key) }, set: { value in
                        config.behaviors[category.key] = value.rawValue
                    })) {
                        ForEach(SponsorBehavior.allCases, id: \.self) { value in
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
                Text("“总是跳过”和“跳过一次”会自动跳到片段末尾；“手动跳过”“仅显示”“忽略”只记录或等待操作。")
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
            server = config.serverURL
            userID = config.userID.isEmpty ? SponsorBlock.generateUserID() : config.userID
        }
    }

    private func save() {
        config.serverURL = SponsorBlock.normalizeServerURL(server) ?? SponsorBlock.defaultBase
        config.userID = userID.trimmed
        if config.enabled, SponsorBlock.validateUserID(config.userID) != nil {
            message = "用户 ID 格式不正确，已保存但不会取段"
        } else {
            message = "已保存"
        }
        SponsorBlock.save(config)
    }
}

struct SponsorBlockCompose: View {
    let engine: Transport
    @Environment(\.dismiss) private var dismiss
    @State private var start = ""
    @State private var end = ""
    @State private var category = "sponsor"
    @State private var action = "skip"
    @State private var message: String?
    @State private var busy = false

    private var durationMs: Int { max(1, Int(engine.duration * 1000)) }
    private var actions: [String] { SponsorBlockContribution.actions(category) }
    private var draft: SponsorSegmentDraft? {
        if action == "full" {
            let value = SponsorSegmentDraft(startMs:0,endMs:0,category:category,actionType:action)
            return SponsorBlockContribution.valid(value,durationMs:durationMs) ? value : nil
        }
        guard let startMs = SponsorBlockContribution.parseTime(start) else { return nil }
        let endMs = action == "poi" ? startMs : SponsorBlockContribution.parseTime(end)
        guard let endMs = endMs else { return nil }
        let value = SponsorSegmentDraft(startMs:startMs,endMs:endMs,category:category,actionType:action)
        return SponsorBlockContribution.valid(value,durationMs:durationMs) ? value : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if action == "full" {
                        Text("整个视频会标记为“\(SponsorBlock.category(category)?.title ?? category)”，开始与结束不用填写。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        TextField("开始 00:00.000", text:$start).keyboardType(.numbersAndPunctuation)
                        Button("开始用当前进度") { start = SponsorBlockContribution.formatTime(Int(engine.clock * 1000)) }
                        if action != "poi" {
                            TextField("结束 00:00.000", text:$end).keyboardType(.numbersAndPunctuation)
                            Button("结束用当前进度") { end = SponsorBlockContribution.formatTime(Int(engine.clock * 1000)) }
                        }
                    }
                } header: { Text("时间") } footer: {
                    Text(action == "poi" ? "精彩时刻只需要开始时间。" : "支持 mm:ss.mmm、ss.mmm 或 hh:mm:ss，结束必须晚于开始。")
                }
                Section("类别与动作") {
                    Picker("类别", selection:$category) {
                        ForEach(SponsorBlock.categories,id:\.key) { item in Text(item.title).tag(item.key) }
                    }
                    Picker("动作", selection:$action) {
                        ForEach(actions,id:\.self) { value in Text(SponsorBlockContribution.actionTitle(value)).tag(value) }
                    }
                    .onChange(of:category) {
                        if !actions.contains(action) { action = actions.first ?? "skip" }
                    }
                }
                if let message {
                    Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
                Section {
                    Button(busy ? "提交中…" : "提交片段") { submit() }
                        .disabled(busy || draft == nil || engine.source == nil)
                } footer: {
                    Text("提交到设置里的服务器。用户 ID 与服务器在“我的 → 设置 → 社区片段”修改。")
                }
            }
            .navigationTitle("标记社区片段").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear {
                start = SponsorBlockContribution.formatTime(Int(engine.clock * 1000))
                end = SponsorBlockContribution.formatTime(Int((engine.clock + 10) * 1000))
            }
        }
    }

    private func submit() {
        guard let draft = draft else { message = "请先填写有效的时间"; return }
        guard let item = engine.source, !item.bv.isEmpty, item.cid > 0 else { message = "当前视频缺少 BV 或 CID"; return }
        let config = SponsorBlock.config()
        guard config.enabled, !config.activeServer.isEmpty else { message = "先在设置里启用社区片段"; return }
        guard SponsorBlock.validateUserID(config.userID) == nil else { message = "先在设置里填写用户 ID"; return }
        busy = true; message = nil
        Task {
            let rows = await SponsorBlockClient.submit(base: config.activeServer, bvid: item.bv, cid: item.cid,
                                                       userID: config.userID, duration: engine.duration, drafts: [draft])
            busy = false
            guard let rows = rows else { message = "提交失败，稍后再试"; return }
            engine.notice = "已提交 \(rows.count) 个片段"
            dismiss()
        }
    }
}
