// GPL-3.0 · AiSkillStore / AiSkillSettingsComponents. Only app-owned skill preferences.
import SwiftUI

@MainActor enum CompanionSkillStore {
    static let changed = Notification.Name("BiliPai.CompanionSkills.changed")
    private static func key(_ scope:HistoryScope) -> String { "companion.skills.v1.\(scope.primary)" }
    static func read(_ scope:HistoryScope) -> CompanionSkillPolicy? {
        CompanionSkillPolicy.decode(UserDefaults.standard.data(forKey:key(scope)))
    }
    static func save(_ value:CompanionSkillPolicy,scope:HistoryScope) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        UserDefaults.standard.set(data,forKey:key(scope))
        NotificationCenter.default.post(name:changed,object:scope.primary)
        return true
    }
}

struct CompanionSkillControls:View {
    @Bindable var chat:VideoCompanionSession
    let authorized:@MainActor () -> Bool
    @State private var managing = false
    private var canEdit:Bool { authorized() && chat.currentTurn == nil }
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            if let config = chat.skillConfig {
                let pin = config.pinned(chat.pinnedSkillID)
                HStack {
                    Menu {
                        Button("自动匹配") { if canEdit { chat.pinnedSkillID = nil } }
                        ForEach(config.skills.filter(\.enabled)) { entry in
                            Button {
                                guard canEdit,chat.skillConfig?.pinned(entry.id) != nil else { return }
                                chat.pinnedSkillID = chat.pinnedSkillID == entry.id ? nil : entry.id
                            } label: {
                                if pin?.id == entry.id { Label(entry.name,systemImage:"checkmark") }
                                else { Text(verbatim:entry.name) }
                            }
                        }
                    } label: {
                        Label(pin?.name ?? "技能自动匹配",systemImage:pin == nil ? "wand.and.stars" : "pin")
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("管理技能") { if canEdit { managing = true } }
                }.buttonStyle(.borderless)
                if let selected = config.select(question:chat.question,pin:chat.pinnedSkillID) {
                    Text("提问时会附上「\(selected.name)」的文字指令。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("无法读取当前账号的技能，已暂停附加技能。").font(.footnote)
            }
        }
        .disabled(!canEdit)
        .sheet(isPresented:$managing) {
            if authorized() {
                NavigationStack { CompanionSkillSettings(chat:chat,authorized:authorized) }
            }
        }
    }
}

private struct CompanionSkillSettings:View {
    typealias Skill = CompanionSkillPolicy.Skill
    @Bindable var chat:VideoCompanionSession
    let authorized:@MainActor () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var markdown = ""
    @State private var issue = ""
    @State private var deleting:Skill?
    @State private var replacing:Skill?
    private var current:Bool { authorized() && chat.currentTurn == nil }

    private func apply(_ config:CompanionSkillPolicy) -> Bool {
        guard current,let visit = chat.visit else { return false }
        guard chat.reloadSkillsIfChanged() == false else {
            issue = "技能已变更，请确认最新内容后重试。"
            return false
        }
        guard CompanionSkillStore.save(config,scope:visit.scope) else {
            issue = "未能保存技能，请稍后重试。"
            return false
        }
        chat.useSkills(config)
        issue = ""
        return true
    }
    private func save(_ value:Skill,confirm:Bool) {
        guard current,var config = chat.skillConfig else { return }
        if !confirm,config.custom.contains(where:{ $0.id == value.id }) {
            replacing = value
            return
        }
        guard config.save(value) else {
            issue = "请检查内容与技能 ID。内置技能不可覆盖，最多保存 24 个自定义技能。"
            return
        }
        if apply(config) { markdown = "" }
    }
    @ViewBuilder private func entry(_ value:Skill,custom:Bool) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Toggle(isOn:Binding(get:{ value.enabled },set:{ flag in
                guard current,var next = chat.skillConfig else { return }
                next.setEnabled(flag,id:value.id)
                _ = apply(next)
            })) { Text(verbatim:value.name) }
            Text(verbatim:value.summary).font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("查看指令") {
                VStack(alignment:.leading,spacing:6) {
                    Text(verbatim:value.id).font(.caption.monospaced()).textSelection(.enabled)
                    if !value.triggers.isEmpty { Text("触发词　" + value.triggers.joined(separator:"、")) }
                    Text(verbatim:value.instructions).textSelection(.enabled)
                    if custom {
                        Button("删除技能",role:.destructive) { deleting = value }.buttonStyle(.borderless)
                    }
                }.font(.footnote).frame(maxWidth:.infinity,alignment:.leading)
            }.font(.footnote)
        }
    }
    private var importSection:some View {
        Section {
            TextField("粘贴 SKILL.md 或输入 # 标题和正文",text:$markdown,axis:.vertical)
                .lineLimit(4...12).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            Button("保存技能") {
                guard let value = CompanionSkillPolicy.parse(markdown) else {
                    issue = "请填写名称与正文，去掉 API 密钥、Cookie 或登录凭据。"
                    return
                }
                save(value,confirm:false)
            }.disabled(markdown.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        } header: { Text("新建或导入") } footer: {
            Text("可用两行 --- 包围 id、name、description、triggers 字段。触发词用逗号分隔。指令最多保留 4,000 字。相同 ID 可更新原技能。")
        }
    }
    var body:some View {
        Form {
            if current,let config = chat.skillConfig {
                Section {
                    Text("技能按当前账号保存在本机。提问时优先使用指定技能，否则按问题自动匹配一个已启用的技能。仅将命中技能的名称与指令附在问题中，不执行代码或更改系统设置。")
                        .font(.footnote)
                }
                importSection
                if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
                Section("自定义技能 \(config.custom.count)/24") {
                    ForEach(config.custom) { value in entry(value,custom:true) }
                }
                Section("内置技能") {
                    ForEach(config.skills.prefix(CompanionSkillPolicy.builtin.count)) { value in entry(value,custom:false) }
                }
            }
        }
        .navigationTitle("伴读技能")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
        }
        .onChange(of:current,initial:true) {
            if !current { markdown = ""; replacing = nil; deleting = nil; dismiss() }
        }
        .confirmationDialog("确认删除自定义技能？",isPresented:Binding(get:{ deleting != nil },set:{
            if !$0 { deleting = nil }
        }),titleVisibility:.visible,presenting:deleting) { value in
            Button("删除「\(value.name)」",role:.destructive) {
                guard current,var config = chat.skillConfig else { return }
                config.remove(value.id)
                _ = apply(config)
            }
        }
        .confirmationDialog("替换同 ID 的自定义技能？",isPresented:Binding(get:{ replacing != nil },set:{
            if !$0 { replacing = nil }
        }),titleVisibility:.visible,presenting:replacing) { value in
            Button("替换为「\(value.name)」",role:.destructive) { save(value,confirm:true) }
        }
    }
}
