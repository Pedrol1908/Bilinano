// GPL-3.0 · BpxSettingsRenderer, BpxInstallAuditSheet and iptv-live-template.bpx.js.
import SwiftUI

enum BpxMediaPermissionLabels {
    static let slots = ["channel.feed","search.source","media.detail","media.resolve"]
    static func title(_ slot:String) -> String {
        switch slot {
        case "channel.feed":return "频道列表"
        case "search.source":return "扩展搜索"
        case "media.detail":return "剧集详情"
        case "media.resolve":return "播放地址解析"
        default:return slot
        }
    }
    static func context(_ slot:String) -> String {
        switch slot {
        case "channel.feed":return "频道标识、筛选条件和分页信息"
        case "search.source":return "你提交的搜索词、筛选条件和分页信息"
        case "media.detail":return "剧集标识、标题和来源返回的媒体信息"
        case "media.resolve":return "媒体和分集标识、标题、清晰度偏好和来源返回的媒体信息"
        default:return ""
        }
    }
}

struct BpxMediaPermissions:View {
    private typealias Labels = BpxMediaPermissionLabels
    private typealias Grants = [String:Set<String>]
    let row:BpxMediaAccess
    let revision:String
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BpxMediaStore.revisionKey) private var liveRevision = ""
    @AppStorage("privateMode") private var privateMode = false
    @State private var values:[String:String]
    @State private var grants:Grants
    @State private var changedSettings = false
    @State private var editing = UUID()
    @State private var problem:String?
    @State private var pending:Change?
    @State private var saved = false

    private struct Change:Identifiable {
        let id = UUID()
        let editing:UUID
        let values:[String:String]
        let grants:Grants
        let settings:Bool
    }
    init(row:BpxMediaAccess,revision:String) {
        self.row = row
        self.revision = revision
        _values = State(initialValue:row.source.form.resolved(row.values))
        _grants = State(initialValue:row.grants)
    }
    private var source:BpxMediaSource { row.source }
    private var valid:Bool {
        !saved && library.ready && !library.showLogin && !library.privacy.locked && !privateMode &&
            row.scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
            revision == liveRevision && (UserDefaults.standard.string(forKey:BpxMediaStore.revisionKey) ?? "") == revision &&
            !UserDefaults.standard.bool(forKey:"privateMode")
    }
    private var slots:[String] {
        Labels.slots.filter { slot in source.mounts.contains { $0.slot == slot } }
    }
    private var changed:Bool { changedSettings || row.grants != grants }
    private var editableFields:[BpxForm.Field] {
        source.form.fields.filter { source.usesHTTP || !source.urlKeys.contains($0.key) }
    }
    private var problemWithFields:String? {
        do { _ = try source.validatedValues(values); return nil }
        catch { return (error as? Failure)?.message ?? "请检查设置内容。" }
    }
    private func edit(_ next:[String:String]) {
        guard valid,phase == .active,pending == nil,values != next else { return }
        values = next
        // A different path on the same host, a cache setting and even a
        // reverted edit require a fresh grant after the settings save.
        changedSettings = true
        grants.removeAll()
        editing = UUID()
    }
    private func text(_ field:BpxForm.Field) -> Binding<String> {
        Binding(get:{ values[field.key] ?? field.initial },set:{ new in
            var next = values
            next[field.key] = new
            edit(next)
        })
    }
    private func number(_ field:BpxForm.Field) -> Binding<Double> {
        let raw = text(field)
        return Binding(get:{ Double(raw.wrappedValue) ?? field.low },set:{ new in
            let snapped = field.low + ((new-field.low)/field.step).rounded()*field.step
            raw.wrappedValue = BpxForm.format(min(field.high,max(field.low,snapped)))
        })
    }
    @ViewBuilder private func control(_ field:BpxForm.Field) -> some View {
        let raw = text(field)
        let title = field.title + (field.required ? " *" : "")
        switch field.type {
        case "header":Text(verbatim:title).font(.headline)
        case "divider":Divider()
        case "switch":
            Toggle(isOn:Binding(get:{ raw.wrappedValue == "true" },
                                set:{ raw.wrappedValue = $0 ? "true" : "false" })) {
                Text(verbatim:title)
            }
        case "slider":
            VStack(alignment:.leading,spacing:6) {
                LabeledContent(title,value:raw.wrappedValue + " " + field.unit)
                Slider(value:number(field),in:field.low...field.high)
                    .accessibilityLabel(title).accessibilityValue(raw.wrappedValue + field.unit)
            }
        case "select","segment":
            let picker = Picker(title,selection:raw) {
                ForEach(field.options,id:\.value) { choice in Text(verbatim:choice.label).tag(choice.value) }
            }
            if field.type == "segment",field.options.count <= 4 {
                VStack(alignment:.leading) {
                    Text(verbatim:title)
                    picker.pickerStyle(.segmented)
                }
            } else { picker.pickerStyle(.menu) }
        case "text","stringList","url":
            let url = source.urlKeys.contains(field.key)
            VStack(alignment:.leading,spacing:5) {
                Text(verbatim:title)
                TextField(field.hint.or(url ? "https://" : (field.type == "stringList" ? "每行一项，或用逗号分隔" : "请输入内容")),
                          text:raw,axis:.vertical)
                    .lineLimit(1...(field.multiline ? 6 : 3)).textFieldStyle(.roundedBorder)
                    .keyboardType(url ? .URL : .default).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().privacySensitive()
                    .accessibilityIdentifier("bpx-media-field-" + field.key)
            }
        default:EmptyView()
        }
        if !field.detail.isEmpty { Text(verbatim:field.detail).font(.caption).foregroundStyle(.secondary) }
    }
    @ViewBuilder private var configuration:some View {
        if editableFields.contains(where:\.editable) {
            Section {
                ForEach(Array(editableFields.enumerated()),id:\.offset) { _,field in
                    if field.visible(values) { control(field) }
                }
                Button("恢复默认设置") { edit(source.form.resolved()) }
                if let issue = problemWithFields { Text(verbatim:issue).font(.footnote).foregroundStyle(.red) }
            } header: {
                Text(source.officialIPTV ? "直播订阅与缓存" : "来源设置")
            } footer: {
                if source.usesHTTP {
                    Text("仅填写公开的 HTTPS 地址。不要输入账号、密钥或带凭据的链接。修改设置后保存会撤销原有查询授权。")
                }
                if source.officialIPTV {
                    Text("两项地址都留空时只展示演示频道。设置变更或停用会清除频道缓存。选择不缓存后，每次查询都需重新获取。")
                }
            }
        }
    }
    private func permission(_ slot:String,_ host:String) -> Binding<Bool> {
        Binding(get:{ grants[slot]?.contains(host) == true },set:{ grant in
            guard valid,phase == .active,row.enabled,!changedSettings,pending == nil,
                  slots.contains(slot),(try? source.allowedDomains(row.values))?.contains(host) == true else { return }
            if grant { grants[slot,default:[]].insert(host) }
            else {
                grants[slot]?.remove(host)
                if grants[slot]?.isEmpty == true { grants.removeValue(forKey:slot) }
            }
            editing = UUID()
        })
    }
    @ViewBuilder private func choices(_ hosts:[String]) -> some View {
        ForEach(slots,id:\.self) { slot in
            Section {
                ForEach(hosts,id:\.self) { host in
                    Toggle(isOn:permission(slot,host)) {
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:host).font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
                            Text(source.networkDomains.contains(host) ? "清单声明" : "来自填写的地址")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("bpx-media-grant-" + slot + "-" + host)
                }
            } header: {
                Text(verbatim:Labels.title(slot) + " · " + slot)
            } footer: {
                Text(verbatim:"此类入口可读取" + Labels.context(slot) + "。同类入口共用上方选择。")
            }
        }
        if !grants.isEmpty {
            Section {
                Button("取消全部勾选",role:.destructive) { grants.removeAll(); editing = UUID() }
            } footer: { Text("勾选或取消勾选后，请点「保存」确认变更。返回将放弃未保存的修改。") }
        }
    }
    @ViewBuilder private var permissions:some View {
        if source.usesHTTP {
            let hosts = (try? source.allowedDomains(row.values))?.sorted() ?? []
            Section("按入口授权 HTTPS 查询") {
                if changedSettings {
                    Text("请先保存设置，再重新进入此页选择授权主机。本次保存不会授予查询权限。")
                } else if !row.enabled {
                    Text("来源已停用。可先保存设置，启用后再按入口选择主机。")
                } else if hosts.isEmpty {
                    Text("暂无可授权的主机。填写订阅地址并保存后，再回到此页授权。")
                } else {
                    Text("勾选后点「保存」确认。每个入口只可向所选主机发送 HTTPS GET 请求。改变授权后，已打开的来源页面会失效。")
                }
            }
            if !changedSettings,row.enabled,!hosts.isEmpty { choices(hosts) }
        }
    }
    private func review() {
        guard valid,phase == .active,pending == nil,changed else { return }
        do {
            let checked = try source.validatedValues(values)
            let allowed = try source.allowedDomains(checked)
            let selected:Grants = changedSettings ? [:] : grants
            guard selected.isEmpty || (row.enabled && source.usesHTTP && selected.allSatisfy({ pair in
                slots.contains(pair.key) && pair.value.isSubset(of:allowed)
            })) else { throw Failure("主机或入口已变化，请重新打开设置。") }
            pending = Change(editing:editing,values:checked,grants:selected,settings:changedSettings)
        } catch { problem = (error as? Failure)?.message ?? "无法保存此来源的设置。" }
    }
    private func apply(_ change:Change) {
        guard valid,phase == .active,change.id == pending?.id,editing == change.editing else { return }
        do {
            try BpxMediaStore.configure(row,values:change.values,grants:change.grants,revision:revision)
            saved = true
            pending = nil
            dismiss()
        } catch {
            pending = nil
            problem = (error as? Failure)?.message ?? "来源状态已变化，请重新打开设置。"
        }
    }
    private func confirmation(_ change:Change) -> some View {
        NavigationStack {
            Form {
                if valid,change.id == pending?.id,change.editing == editing {
                    Section {
                        Text(verbatim:source.title).font(.headline)
                        Text(verbatim:source.id + " · " + source.version).font(.caption.monospaced())
                        if change.settings {
                            Text("保存会替换本机设置。")
                            if source.usesHTTP { Text("所有入口原有的查询授权都会撤销。请在保存后重新选择主机。") }
                            if source.officialIPTV { Text("原频道缓存也会清除。") }
                        } else if change.grants.isEmpty {
                            Text("本次将撤销此来源所有入口的查询权限。")
                        } else {
                            Text("脚本可以把已填写的设置、订阅地址和各入口收到的信息发给下列主机。对方可以看到你的网络地址和请求内容。请求不会附带 B 站登录信息。")
                        }
                    }
                    if !change.settings {
                        ForEach(slots,id:\.self) { slot in
                            Section(Labels.title(slot)) {
                                let hosts = (change.grants[slot] ?? []).sorted()
                                if hosts.isEmpty { Text("不授权").foregroundStyle(.secondary) }
                                ForEach(hosts,id:\.self) { host in
                                    Text(verbatim:host).font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
                                }
                                Text(verbatim:Labels.context(slot)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section {
                        Button(change.settings ? "确认保存设置" : "确认保存授权") { apply(change) }
                            .disabled(phase != .active)
                    } footer: {
                        Text("仅对当前账号下的这次安装生效。保存不会运行脚本。")
                    }
                }
            }.privacySensitive().navigationTitle("确认变更").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("返回编辑") { pending = nil } } }
        }
    }
    var body:some View {
        Form {
            if valid {
                configuration
                permissions
            } else { Text("来源或账号已发生变化，请重新进入。") }
        }
        .privacySensitive().navigationTitle("设置与查询授权").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存",action:review).disabled(!valid || !changed || phase != .active || problemWithFields != nil)
            }
        }
        .sheet(item:$pending) { change in confirmation(change) }
        .onChange(of:valid) { if !valid && !saved { pending = nil; dismiss() } }
        .onChange(of:phase) { if phase != .active { pending = nil } }
        .problem($problem)
    }
}
