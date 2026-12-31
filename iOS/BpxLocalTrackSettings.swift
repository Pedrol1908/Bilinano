// GPL-3.0 · BpxInstaller, BpxInstallAuditSheet and BpxSandboxRuntime
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum BpxLocalTrackStore {
    nonisolated static let revisionKey = "bpxLocalTrackRevision"
    static var revision:String { UserDefaults.standard.string(forKey:revisionKey) ?? "" }
    private static let file = "bpx-local-tracks.json"
    private struct Record:Codable {
        let source,digest:String
        var enabled:Bool
        var values:[String:String]?
        var installation:UUID?
        // Older records have no pending notification. Never infer an install
        // from a missing field, including after a disable/enable cycle.
        var pending:BpxLocalTrack.FirstActivation?
        // Legacy image permissions are not consent to script requests.
        var authorizedHTTPDomains:[String]?
    }
    struct Installed:Identifiable {
        let script:BpxLocalTrack
        var enabled:Bool
        var values:[String:String] = [:]
        var installation = UUID()
        var pending:BpxLocalTrack.FirstActivation?
        var authorizedHTTPDomains:Set<String> = []
        var id:String { script.id }
    }
    private static var cache:(revision:String,rows:[Installed])?
    static func installed() throws -> [Installed] {
        if let cache,cache.revision == revision { return cache.rows }
        guard FileManager.default.fileExists(atPath:LibraryFiles.folder.appendingPathComponent(file).path)
        else { cache = (revision,[]); return [] }
        guard let records = LibraryFiles.read([Record].self,name:file) else { throw Failure("本机扩展列表无法读取。") }
        var seen = Set<String>()
        var namespaces = Set<UUID>()
        let rows = try records.map { record -> Installed in
            let script = try BpxLocalTrack(record.source)
            guard script.digest == record.digest,seen.insert(script.id).inserted else {
                throw Failure("扩展内容与安装时不一致，已停止加载。")
            }
            let values = script.form.resolved(record.values ?? [:])
            let space = record.installation ?? UUID()
            guard namespaces.insert(space).inserted else { throw Failure("本机扩展的数据目录冲突。") }
            let active = record.enabled && script.form.issue(values) == nil
            let grants = script.restoredHTTPDomains(record.authorizedHTTPDomains,enabled:active,
                                                     installation:record.installation)
            return Installed(script:script,enabled:active,values:values,installation:space,
                             pending:record.enabled ? nil : record.pending,authorizedHTTPDomains:grants)
        }
        cache = (revision,rows)
        return rows
    }
    static var enabled:[BpxLocalTrack] {
        guard !UserDefaults.standard.bool(forKey:"privateMode"),let rows = try? installed() else { return [] }
        return rows.filter(\.enabled).map(\.script)
    }
    static var panels:[BpxLocalTrack] {
        enabled.filter { $0.panel != nil }.sorted { ($0.panel?.priority ?? 0) > ($1.panel?.priority ?? 0) }
    }
    struct Shortcut:Identifiable {
        let script:BpxLocalTrack
        let action:BpxLocalTrack.Action?
        var id:String { script.id + "/" + (action.map { "menu/" + $0.id } ?? "panel") }
        var title:String { action?.title ?? script.panel?.name ?? script.title }
        var priority:Int { action?.priority ?? script.panel?.priority ?? 0 }
    }
    static func shortcuts(_ target:BpxMenuPolicy.Target) -> [Shortcut] {
        var options:[Shortcut] = []
        for script in enabled {
            if target == .detail,script.panel != nil { options.append(.init(script:script,action:nil)) }
            for action in script.actions where action.target == target {
                options.append(.init(script:script,action:action))
            }
        }
        return options.sorted { lhs,rhs in
            if lhs.priority == rhs.priority { return lhs.script.id < rhs.script.id }
            return lhs.priority > rhs.priority
        }
    }
    static var hasEnabled:Bool { enabled.contains { $0.trackEntry != nil } }
    static var controllers:[BpxLocalTrack] { enabled.filter { $0.subscription != nil } }
    static func httpAccess(for script:BpxLocalTrack,mount:BpxLocalTrack.Mount) throws -> BpxHTTPPolicy.Access? {
        guard !script.httpDomains.isEmpty else { return nil }
        guard mount == .detail,script.panel != nil,!UserDefaults.standard.bool(forKey:"privateMode"),
              let row = try installed().first(where:{
                  $0.enabled && $0.id == script.id && $0.script.digest == script.digest
              }) else { throw CancellationError() }
        guard !row.authorizedHTTPDomains.isEmpty else {
            throw Failure("请先在「本机播放器扩展」中为此面板授权查询主机，再重新打开。")
        }
        return try BpxHTTPPolicy.Access(declared:row.script.httpDomains,authorized:row.authorizedHTTPDomains)
    }
    static func changeHTTP(_ approved:Installed,domain:String,grant:Bool,revision expected:String) throws {
        var rows = try installed()
        guard revision == expected,let index = rows.firstIndex(where:{ $0.installation == approved.installation }),
              approved.enabled,rows[index].enabled,rows[index].id == approved.id,
              rows[index].script.digest == approved.script.digest,rows[index].values == approved.values,
              rows[index].authorizedHTTPDomains == approved.authorizedHTTPDomains,
              rows[index].script.httpDomains.contains(domain) else {
            throw Failure("扩展或授权已变化，请重新查看主机列表。")
        }
        if grant {
            guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
            let allowed = try BpxHTTPPolicy.Access(declared:rows[index].script.httpDomains,
                                                   authorized:approved.authorizedHTTPDomains.union([domain]))
            rows[index].authorizedHTTPDomains = allowed.domains
        } else {
            rows[index].authorizedHTTPDomains.remove(domain)
        }
        // Invalidate all in-flight invocations, including a revoke/regrant
        // of the same domain. Never launch a handler on a permission change.
        try save(rows)
    }
    private static func save(_ rows:[Installed]) throws {
        let persisted = rows.map {
            Record(source:$0.script.source,digest:$0.script.digest,enabled:$0.enabled,
                   values:$0.values,installation:$0.installation,pending:$0.pending,
                   authorizedHTTPDomains:$0.enabled && !$0.authorizedHTTPDomains.isEmpty
                       ? $0.authorizedHTTPDomains.sorted() : nil)
        }
        try LibraryFiles.write(persisted,name:file)
        let next = UUID().uuidString
        cache = (next,rows)
        UserDefaults.standard.set(next,forKey:revisionKey)
    }
    static func install(_ script:BpxLocalTrack) throws {
        let current = try installed()
        guard !current.contains(where:{ $0.id == script.id }) else {
            throw Failure("此扩展已安装。请先移除旧版，再确认新版的来源和权限。")
        }
        try save(current + [Installed(script:script,enabled:false,values:script.form.resolved(),pending:.installed)])
    }
    static func change(_ approved:Installed,enabled:Bool?) throws -> [String]? {
        var rows = try installed()
        guard let index = rows.firstIndex(where:{ $0.installation == approved.installation && $0.id == approved.id }),
              rows[index].script.digest == approved.script.digest,
              rows[index].values == approved.values,rows[index].enabled == approved.enabled,
              rows[index].authorizedHTTPDomains == approved.authorizedHTTPDomains,
              rows[index].pending == approved.pending
        else { throw Failure("扩展已变化，请重新查看清单。") }
        let row = rows[index]
        var events:[String] = []
        if let enabled {
            guard enabled != row.enabled else { return nil }
            if enabled,let message = row.script.form.issue(row.values) { throw Failure(message) }
            rows[index].enabled = enabled
            rows[index].authorizedHTTPDomains = []
            if enabled {
                events = row.script.activationEvents(row.pending)
                // Consume together with the user-approved state change. Never
                // retry a handler after cancellation, a failure or a restart.
                rows[index].pending = nil
            }
        } else { rows.remove(at:index) }
        try save(rows)
        if enabled == nil { BpxSummarySession.shared.log.remove(row.installation) }
        if enabled != true { try BpxStorage.revoke(installation:row.installation,erase:enabled == nil) }
        return events
    }
    static func replace(_ script:BpxLocalTrack,approved old:Installed,revision expected:String) throws {
        var rows = try installed()
        guard revision == expected,let index = rows.firstIndex(where:{ $0.id == script.id }),
              rows[index].installation == old.installation,rows[index].script.digest == old.script.digest,
              rows[index].values == old.values,rows[index].enabled == old.enabled,
              rows[index].authorizedHTTPDomains == old.authorizedHTTPDomains,
              let update = BpxUpdatePolicy(previous:old.script,incoming:script,saved:old.values) else {
            throw Failure("扩展或设置已变化，请重新导入并确认更新。")
        }
        guard !update.identical else { return }
        guard update.newer else { throw Failure("更新文件的版本必须高于已安装版本。") }
        // One atomic LibraryFiles write replaces the source and its options.
        // Only after this succeeds may the old installation lose its storage.
        rows[index] = Installed(script:script,enabled:false,values:update.values,pending:.updated)
        try save(rows)
        BpxSummarySession.shared.log.remove(old.installation)
        do { try BpxStorage.revoke(installation:old.installation,erase:true) }
        catch { throw Failure("新版已安装并关闭。旧版数据清理未完成，新版无法访问该存储。") }
    }
    static func configure(_ original:Installed,values:[String:String]) throws {
        var rows = try installed()
        guard let index = rows.firstIndex(where:{ $0.script.digest == original.script.digest && $0.id == original.id }),
              rows[index].installation == original.installation,rows[index].values == original.values,
              rows[index].authorizedHTTPDomains == original.authorizedHTTPDomains,
              rows[index].enabled == original.enabled else { throw Failure("配置已变化，请重新打开设置。") }
        let form = rows[index].script.form
        if let message = form.issue(values) { throw Failure(message) }
        let resolved = form.resolved(values)
        guard rows[index].values != resolved else { return }
        rows[index].values = resolved
        try save(rows)
    }
    static func options(for script:BpxLocalTrack) throws -> [String:Any] {
        guard let row = try installed().first(where:{ $0.enabled && $0.script.digest == script.digest }),
              row.script.form.issue(row.values) == nil else { throw CancellationError() }
        return row.script.form.typed(row.values)
    }
    static func run(input:[String:Any],owner:@MainActor () -> HistoryScope?) async -> [Wire] {
        let start = ProcessInfo.processInfo.systemUptime
        let token = revision
        var results:[Wire] = []
        for script in enabled where script.trackEntry != nil {
            guard token == revision,!Task.isCancelled,!UserDefaults.standard.bool(forKey:"privateMode")
            else { return [] }
            let remaining = 18 - (ProcessInfo.processInfo.systemUptime - start)
            guard remaining > 0 else { break }
            do {
                let output = try await ScriptRuntime.offlinePlayerTrack(script,mount:.track,input:input,budget:remaining,owner:owner)
                results.append(output)
            } catch is CancellationError { return [] }
            catch { continue }
        }
        guard token == revision,!Task.isCancelled,!UserDefaults.standard.bool(forKey:"privateMode")
        else { return [] }
        return results
    }
}

private struct BpxPlayerOptions:View {
    @Environment(Library.self) private var library
    let row:BpxLocalTrackStore.Installed
    @Environment(\.dismiss) private var dismiss
    @State private var values:[String:String]
    @State private var error:String?
    init(row:BpxLocalTrackStore.Installed) {
        self.row = row
        _values = State(initialValue:row.values)
    }
    private var form:BpxForm { row.script.form }
    private func text(_ field:BpxForm.Field) -> Binding<String> {
        Binding(get:{ values[field.key] ?? field.initial },set:{ values[field.key] = $0 })
    }
    private func number(_ field:BpxForm.Field) -> Binding<Double> {
        let raw = text(field)
        return Binding(get:{ Double(raw.wrappedValue) ?? field.low },set:{ new in
            let snapped = field.low + ((new-field.low)/field.step).rounded()*field.step
            raw.wrappedValue = BpxForm.format(min(field.high,max(field.low,snapped)))
        })
    }
    @ViewBuilder private func item(_ field:BpxForm.Field) -> some View {
        let raw = text(field)
        switch field.type {
        case "header": Text(verbatim:field.title).font(.headline)
        case "divider": Divider()
        case "switch":
            Toggle(field.title,isOn:Binding(get:{ raw.wrappedValue == "true" },
                                             set:{ raw.wrappedValue = $0 ? "true" : "false" }))
        case "slider":
            VStack(alignment:.leading,spacing:6) {
                LabeledContent(field.title,value:raw.wrappedValue + " " + field.unit)
                Slider(value:number(field),in:field.low...field.high)
                    .accessibilityLabel(field.title).accessibilityValue(raw.wrappedValue + field.unit)
            }
        case "segment","select":
            let picker = Picker(field.title,selection:raw) {
                ForEach(field.options,id:\.value) { choice in
                    Text(verbatim:choice.label).tag(choice.value)
                }
            }
            if field.type == "segment",field.options.count <= 4 {
                VStack(alignment:.leading) {
                    Text(verbatim:field.title)
                    picker.pickerStyle(.segmented)
                }
            } else { picker.pickerStyle(.menu) }
        case "text","stringList":
            VStack(alignment:.leading,spacing:6) {
                Text(verbatim:field.title + (field.required ? " *" : ""))
                TextField(field.hint.or(field.type == "stringList" ? "每行一项，或用逗号分隔" : "请输入内容"),
                          text:raw,axis:field.multiline ? .vertical : .horizontal)
                    .lineLimit(field.multiline ? 6 : 1).textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
        default:EmptyView()
        }
        if !field.detail.isEmpty {
            Text(verbatim:field.detail).font(.caption).foregroundStyle(.secondary)
        }
    }
    var body:some View {
        Form {
            Section {
                ForEach(Array(form.fields.enumerated()),id:\.offset) { _,field in
                    if field.visible(values) { item(field) }
                }
            } header: {
                Text(verbatim:row.script.title)
            } footer: {
                Text("配置保存在本机，运行时只传入可见字段。请勿填写密码、密钥或账号信息。保存后，播放轨道在下次打开视频时生效。")
                if !row.script.httpDomains.isEmpty {
                    Text("详情面板查询时可以把这些设置发送给已授权的主机。")
                }
            }
            Section {
                Button("恢复默认值") { values = form.resolved() }
                if let message = form.issue(values) { Text(verbatim:message).font(.caption).foregroundStyle(.red) }
            }
        }.navigationTitle("扩展设置")
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存") {
                    do {
                        try BpxLocalTrackStore.configure(row,values:values)
                        if row.enabled,row.script.form.resolved(values) != row.values {
                            BpxLifecycleHost.changed(row.script,events:["settingsChanged"],library:library)
                        }
                        dismiss()
                    }
                    catch { self.error = error.localizedDescription }
                }.disabled(form.issue(values) != nil || row.values == values)
            }
        }.problem($error)
    }
}

private struct BpxHTTPGrantRow:View {
    let row:BpxLocalTrackStore.Installed
    let domain:String
    @Binding var issue:String?
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privateMode = false
    private struct Approval {
        let row:BpxLocalTrackStore.Installed
        let domain,revision:String
        let owner:HistoryScope
        var message:String {
            let fields = row.script.metadata
                ? "视频标题、简介、编号、时长、公开链接、UP 主信息和脚本设置" : "脚本设置"
            return "主机 \(domain)\n扩展 \(row.id)\n点开面板后，脚本可通过 HTTPS GET 发送\(fields)。主机可见你的网络地址和查询内容。请求不附带 B 站登录凭据。\n授权适用于本机所有账号，直到撤销、停用、替换或移除扩展。"
        }
    }
    @State private var pending:Approval?
    private var canGrant:Bool {
        row.enabled && phase == .active && !privateMode && BpxLifecycleHost.canEnable(library:library)
    }
    private func apply(_ approval:Approval,grant:Bool) {
        guard phase == .active,approval.domain == domain,
              !grant || (canGrant && approval.owner == library.historyScope) else { return }
        do {
            try BpxLocalTrackStore.changeHTTP(approval.row,domain:approval.domain,grant:grant,
                                              revision:approval.revision)
        } catch { issue = error.localizedDescription }
    }
    var body:some View {
        let allowed = row.authorizedHTTPDomains.contains(domain)
        VStack(alignment:.leading,spacing:6) {
            Text(verbatim:domain).font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
            Button(allowed ? "已授权查询 · 撤销" : "授权 HTTPS 查询",role:allowed ? .destructive : nil) {
                let approval = Approval(row:row,domain:domain,revision:revision,owner:library.historyScope)
                if allowed { apply(approval,grant:false) }
                else if canGrant { pending = approval }
            }
            .disabled(allowed ? phase != .active : !canGrant)
            .accessibilityIdentifier("bpx-http-" + row.id + "-" + domain)
        }
        .confirmationDialog("允许详情脚本向此主机发送查询？",isPresented:Binding(
            get:{ pending != nil },set:{ if !$0 { pending = nil } }
        ),titleVisibility:.visible,presenting:pending) { approval in
            Button("允许查询 \(approval.domain)") { apply(approval,grant:true) }
            Button("取消",role:.cancel) {}
        } message: { approval in
            Text(verbatim:approval.message)
        }
        .onChange(of:revision) { pending = nil }
        .onChange(of:canGrant) { if !canGrant { pending = nil } }
        .onChange(of:library.historyScope) { pending = nil }
    }
}

// Android/plugins/bpx-cookbook/bangumi-wiki.bpx.js. Source identity is
// independent of the author and id supplied by an imported file.
private enum BpxBangumiWiki {
    static let id = "official.acg.bangumi_wiki"
    static let host = "api.bgm.tv"
    static let bundled:BpxLocalTrack? = {
        guard let source = Pai.samples["bangumi-wiki.bpx.js"],
              let script = try? BpxLocalTrack(source),script.id == id,
              script.panel?.entry == "onOpenSheet",script.metadata,
              script.httpDomains == [host] else { return nil }
        return script
    }()
    static func matches(_ script:BpxLocalTrack) -> Bool {
        script.id == id && script.digest == bundled?.digest
    }
}

struct BpxLocalTrackSettings:View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privateMode = false
    @State private var rows:[BpxLocalTrackStore.Installed] = []
    @State private var importing = false
    private struct Review:Identifiable {
        let id = UUID()
        let script:BpxLocalTrack
        let previous:BpxLocalTrackStore.Installed?
        let revision:String
    }
    @State private var preview:Review?
    @State private var updateSelection:BpxLocalTrackStore.Installed?
    @State private var approvingUpdate = false
    @State private var enabling:BpxLocalTrackStore.Installed?
    @State private var removing:BpxLocalTrackStore.Installed?
    @State private var issue:String?
    private func load() {
        do { rows = try BpxLocalTrackStore.installed() }
        catch { rows = []; issue = error.localizedDescription }
    }
    private func change(_ row:BpxLocalTrackStore.Installed,_ enabled:Bool?) {
        defer { load() }
        do {
            if enabled == true,!BpxLifecycleHost.canEnable(library:library) {
                throw Failure("请在解锁、退出无痕模式并完成账号切换后启用扩展。")
            }
            guard let events = try BpxLocalTrackStore.change(row,enabled:enabled) else { return }
            BpxLifecycleHost.changed(row.script,events:events,library:library,
                                     resetSequence:enabled == nil || row.pending != nil)
        } catch { issue = error.localizedDescription }
    }
    private func select(_ result:Result<URL,Error>) {
        defer { updateSelection = nil }
        do {
            let url = try result.get()
            guard url.isFileURL,url.lastPathComponent.lowercased().hasSuffix(".bpx.js") else {
                throw Failure("请选择以 .bpx.js 结尾的播放器扩展。")
            }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let info = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
            guard info.isRegularFile == true,info.isSymbolicLink != true,
                  let size = info.fileSize,size > 0,size <= BpxLocalTrack.maxSource else {
                throw Failure("仅支持不超过 192 KB 的普通脚本文件。")
            }
            let file = try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            let bytes = try file.read(upToCount:BpxLocalTrack.maxSource + 1) ?? Data()
            guard bytes.count == size,let source = String(data:bytes,encoding:.utf8) else {
                throw Failure("脚本读取不完整或文件不是 UTF-8。")
            }
            try previewSource(source)
        } catch { issue = error.localizedDescription }
    }
    private func selectSample(_ sample:BpxLocalTrack?,replacing row:BpxLocalTrackStore.Installed? = nil) {
        guard phase == .active,preview == nil,!importing else { return }
        updateSelection = row
        defer { updateSelection = nil }
        do {
            guard let sample else { throw Failure("此版本未包含可用的内置示例。") }
            try previewSource(sample.source)
        } catch { issue = error.localizedDescription }
    }
    @ViewBuilder private func wikiStatus(_ row:BpxLocalTrackStore.Installed) -> some View {
        if row.id == BpxBangumiWiki.id,let sample = BpxBangumiWiki.bundled {
            if BpxBangumiWiki.matches(row.script) {
                LabeledContent("番剧资料百科 · 内置版",value:row.script.version)
                if !row.enabled {
                    Text("先启用扩展，再单独授权 api.bgm.tv。启用时不会发出查询。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if !row.authorizedHTTPDomains.contains(BpxBangumiWiki.host) {
                    Label("请在下方授权 api.bgm.tv 后使用",systemImage:"lock")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let panel = row.script.panel {
                    Text("在视频详情页点「\(panel.name)」，用标题关键词查找评分、排名和简介。可在「扩展设置」选择动画、游戏、书籍或全部。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if BpxUpdatePolicy.isNewer(sample.version,than:row.script.version) {
                Button("查看内置新版番剧资料百科 \(sample.version)",systemImage:"arrow.triangle.2.circlepath") {
                    selectSample(sample,replacing:row)
                }.accessibilityIdentifier("bpx-bangumi-wiki-update")
                Text("本机同 ID 文件与内置版内容不同。替换前请核对文件摘要和查询权限。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("本机文件与内置番剧资料百科内容不同，已保留本机版本 \(row.script.version)。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private func notesStatus(_ row:BpxLocalTrackStore.Installed) -> some View {
        if let edition = BpxMenuNotes.edition(row.script) {
            switch edition {
            case .bundled:
                LabeledContent("随手摘录 · 内置版",value:row.script.version)
                DisclosureGroup("从哪里摘录") {
                    ForEach(row.script.actions) { action in
                        LabeledContent(action.target.title,value:action.title)
                    }
                    Text("在播放器更多菜单里选择「播放器扩展」。点开时间点可重新取当前进度，或回到摘录处。复制前请确认预览文字。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            case .available(let version):
                Button("查看内置新版随手摘录 \(version)",systemImage:"arrow.triangle.2.circlepath") {
                    selectSample(BpxMenuNotes.bundled,replacing:row)
                }.accessibilityIdentifier("bpx-menu-notes-update")
                Text("已安装的同 ID 文件和内置版内容不同。替换前可查看权限差异和两份文件的摘要。")
                    .font(.footnote).foregroundStyle(.secondary)
            case .local:
                Text("此文件与内置随手摘录的内容不同。已保留本机版本 \(row.script.version)。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    private func previewSource(_ source:String) throws {
        let script = try BpxLocalTrack(source)
        let previous = try BpxLocalTrackStore.installed().first { $0.id == script.id }
        if let expected = updateSelection {
            guard script.id == expected.id else {
                throw Failure("所选文件的扩展 ID 不符，请选择「" + expected.id + "」的更新文件。")
            }
            guard let previous,previous.installation == expected.installation,
                  previous.script.digest == expected.script.digest else {
                throw Failure("已安装的扩展已变化，请重新选择。")
            }
        }
        if let previous,let update = BpxUpdatePolicy(previous:previous.script,incoming:script,saved:previous.values) {
            guard !update.identical else { throw Failure("此文件与已安装的扩展完全相同，原设置和运行状态已保留。") }
            guard update.newer else {
                throw Failure("已安装 \(previous.script.version)，所选文件为 \(script.version)。请选择更高版本，原扩展未变更。")
            }
        }
        approvingUpdate = false
        preview = Review(script:script,previous:previous,revision:BpxLocalTrackStore.revision)
    }
    private func capabilities(_ script:BpxLocalTrack) -> String {
        var lines:[String] = []
        if let composer = script.composer {
            lines.append("评论输入 · " + composer.tabs.map(\.title).joined(separator:"、"))
            lines.append("只在点按脚本按键时运行。评论脚本不能自行联网、使用扩展存储或直接发布。")
            if composer.canOfferImages && !script.imageDomains.isEmpty {
                lines.append("应用会逐张询问是否加载评论贴纸。核对图片地址后再授权，预览确认后才会加入当前草稿。动图只保留首帧。")
            }
            if script.draftRead { lines.append("每次确认后可读取当前完整评论草稿、选中文字和回复对象昵称。") }
            else if script.comments { lines.append("评论按键可读取回复对象昵称。") }
            if script.metadata { lines.append("评论按键可读取公开视频信息和 UP 主信息。") }
            if script.playbackPosition { lines.append("评论按键可读取触发时的播放进度。") }
        }
        if !script.actions.isEmpty {
            lines.append("仅在点按菜单后调用所选处理函数。")
            if script.metadata { lines.append("允许菜单读取所选视频的公开信息和分 P 链接。") }
            if script.comments { lines.append("允许读取所选评论的编号、署名和文字。") }
            if script.playbackPosition { lines.append("播放器菜单可以读取触发时的播放位置。") }
        }
        if !script.lifecycleEvents.isEmpty {
            lines.append("启用后订阅扩展事件 " + script.lifecycleEvents.sorted().joined(separator:"、") + "。不提供登录身份。")
        }
        if script.storage {
            lines.append("在本机按安装和账号分别保存数据。每个账号最多 128 项，每项 64 KiB。停用保留数据，移除时清除。")
        }
        if !script.imageDomains.isEmpty {
            if script.panel != nil || !script.actions.isEmpty {
                lines.append("菜单或详情面板显示时，应用可从以下主机获取图片。对方能看到你的网络地址和请求路径。")
            } else {
                lines.append("授权后，以下图片来源可看到你的网络地址和请求路径。")
            }
            lines.append(script.imageDomains.sorted().joined(separator:"、"))
        }
        if !script.httpDomains.isEmpty {
            lines.append("详情面板还申请 HTTPS GET 查询。安装和启用都不会授予查询权限，请在启用后逐一授权。脚本可将设置和已允许读取的信息发给授权主机。")
            lines.append(script.httpDomains.sorted().joined(separator:"、"))
        }
        if script.clipboardWrite { lines.append("可提出复制内容，需你点按确认。") }
        if script.openExternalLink { lines.append("可提出打开外部 HTTPS 地址，需你点按确认。") }
        if let panel = script.panel {
            lines.append("点开详情面板后在本机运行。可点击时间点跳转。")
            if script.metadata { lines.append("可读取视频标题、简介、编号、时长、公开链接和 UP 主信息。") }
            if panel.subtitles { lines.append("允许读取首条公开视频字幕的前 320 句。") }
            if script.managedSummary {
                lines.append("允许提出区间摘要请求。仅在你逐次确认后，由应用将视频标题和区间字幕发送给所选模型。扩展无法读取密钥或摘要。")
                if panel.subtitles,!script.imageDomains.isEmpty {
                    lines.append("此扩展还单独声明了字幕读取和网络图片权限。请确认来源可信。")
                }
            }
        }
        if script.trackEntry != nil || script.subscription != nil { lines.append(playbackCapabilities(script)) }
        return lines.joined(separator:"\n")
    }
    private func playbackCapabilities(_ script:BpxLocalTrack) -> String {
        if let sub = script.subscription {
            let labels:[BpxControl.Event:String] = [.started:"开始",.paused:"暂停",.position:"进度",.rateChanged:"变速",.ended:"结束"]
            let names = BpxControl.Event.allCases.filter { sub.accepts($0) }.compactMap { labels[$0] }
            var lines = ["订阅播放事件 " + names.joined(separator:"、") + "。"]
            if script.trackEntry != nil {
                lines.append("另提供章节、字幕或弹幕。轨道处理函数不能发出播放指令。")
                if script.metadata { lines.append("轨道可读取标题、简介和公开链接。") }
            }
            if script.metadata { lines.append("可读取视频编号、分 P 编号和时长。") }
            if sub.position { lines.append("可读取当前进度、倍速与播放状态。") }
            lines.append(sub.canControl ? "启用后可跳转、改倍速、暂停和显示提示。" : "仅可显示提示，不能控制播放。")
            return lines.joined(separator:"\n")
        }
        return script.metadata ? "可读取视频标题、简介、公开链接、时长、BV 号、AV 号和分 P 编号。不能控制播放。" : "不提供视频元数据。不能控制播放。"
    }
    @ViewBuilder private func updateSummary(_ old:BpxLocalTrackStore.Installed,_ script:BpxLocalTrack) -> some View {
        if let change = BpxUpdatePolicy(previous:old.script,incoming:script,saved:old.values) {
            Section("确认扩展更新") {
                LabeledContent("版本",value:old.script.version + " → " + script.version)
                LabeledContent("现有状态",value:old.enabled ? "已启用" : "已关闭")
                LabeledContent("原作者",value:old.script.author)
                if old.script.author != script.author {
                    Text(verbatim:"新文件声明的作者为「" + script.author + "」。").foregroundStyle(.orange)
                }
                DisclosureGroup("原文件摘要 · SHA-256") {
                    Text(verbatim:old.script.digest).font(.caption.monospaced()).textSelection(.enabled)
                }
                Text("本机脚本未签名，无法确认两份文件来自同一发布者。更新后扩展将关闭，旧版设置、查询授权及本机扩展数据将被移除。请核对来源后决定是否替换。")
                    .foregroundStyle(.red)
            }
            Section("权限和入口变化") {
                if change.added.isEmpty && change.removed.isEmpty {
                    Text("申请的权限没有变化。")
                }
                ForEach(change.added,id:\.self) { item in
                    Label("新增权限 · " + item,systemImage:"plus.circle").foregroundStyle(.orange)
                }
                ForEach(change.removed,id:\.self) { item in
                    Label("移除权限 · " + item,systemImage:"minus.circle")
                }
                ForEach(change.addedMounts,id:\.self) { item in
                    Label("新增入口 · " + item,systemImage:"plus.square")
                }
                ForEach(change.removedMounts,id:\.self) { item in
                    Label("移除入口 · " + item,systemImage:"minus.square")
                }
                if let issue = script.form.issue(change.values) {
                    Text(verbatim:"新版将使用默认设置。启用前" + issue + "。").font(.footnote)
                } else if !change.values.isEmpty {
                    Text("新版将使用默认设置，可在启用前重新配置。").font(.footnote)
                }
            }
        }
    }
    private func audit(_ script:BpxLocalTrack,previous:BpxLocalTrackStore.Installed? = nil) -> some View {
        let wiki = BpxBangumiWiki.matches(script)
        return List {
            if let previous { updateSummary(previous,script) }
            Section(wiki ? "BiliPai 内置示例 · 番剧资料百科" : "本机脚本 · 来源未经验证") {
                Text(verbatim:script.title).font(.headline)
                if !script.summary.isEmpty { Text(verbatim:script.summary) }
                if wiki {
                    LabeledContent("上游文件",value:"bangumi-wiki.bpx.js")
                    Text("安装后默认关闭。启用并授权 api.bgm.tv 后，点开「Bangumi 百科」才会发送标题关键词。打开 bgm.tv 条目或复制评分时还会单独询问。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                LabeledContent("作者",value:script.author)
                LabeledContent("标识",value:script.id)
                LabeledContent("版本",value:script.version)
                LabeledContent("协议",value:"BPX \(script.protocolVersion)")
                LabeledContent("挂载点",value:script.slot)
                ForEach(script.actions) { action in
                    LabeledContent(action.target.title,value:action.title + " · " + action.entry)
                }
                if let panel = script.panel { LabeledContent("详情函数",value:panel.entry) }
                if let entry = script.trackEntry { LabeledContent("轨道函数",value:entry) }
                if let entry = script.controlEntry { LabeledContent("事件函数",value:entry) }
                if !script.license.isEmpty { LabeledContent("许可",value:script.license) }
            }
            Section("运行权限") {
                Text(capabilities(script))
                if script.httpDomains.isEmpty {
                    Text("脚本仅在本机执行，不能直接联网或读取账号。图片由应用按上方授权单独获取，不携带登录信息。")
                } else {
                    Text("查询和图片由应用分别获取，均不附带 B 站登录信息。撤销查询授权不改变图片权限，停用扩展将同时停止两者。")
                }
            }
            Section("文件摘要 · SHA-256") {
                Text(verbatim:script.digest).font(.caption.monospaced()).textSelection(.enabled)
                NavigationLink("查看完整源码") {
                    ScrollView {
                        Text(verbatim:script.source).font(.caption.monospaced()).textSelection(.enabled).padding()
                    }.navigationTitle("脚本源码")
                }
            }
        }.navigationTitle("扩展权限")
    }
    private func install(_ review:Review) {
        guard phase == .active,preview?.id == review.id else { return }
        preview = nil
        defer { load() }
        do {
            if let old = review.previous {
                try BpxLocalTrackStore.replace(review.script,approved:old,revision:review.revision)
            } else {
                try BpxLocalTrackStore.install(review.script)
            }
        } catch { issue = error.localizedDescription }
    }
    private func toggle(_ row:BpxLocalTrackStore.Installed) -> Binding<Bool> {
        Binding(get:{ row.enabled },set:{ active in
            if active { enabling = row }
            else { change(row,false) }
        })
    }
    var body:some View {
        Form {
            Section {
                Button("导入本机 .bpx.js 文件") { updateSelection = nil; importing = true }
                    .accessibilityIdentifier("bpx-track-import")
                if !rows.contains(where:{ $0.id == BpxMenuNotes.id }) {
                    Button("查看内置示例「随手摘录」",systemImage:"text.quote") { selectSample(BpxMenuNotes.bundled) }
                        .accessibilityIdentifier("bpx-menu-notes")
                }
                if !rows.contains(where:{ $0.id == BpxBangumiWiki.id }) {
                    Button("查看内置示例「番剧资料百科」",systemImage:"books.vertical") {
                        selectSample(BpxBangumiWiki.bundled)
                    }.accessibilityIdentifier("bpx-bangumi-wiki")
                    Text("授权后可在视频详情页用标题关键词向 api.bgm.tv 查询 Bangumi 评分、排名和简介。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if privateMode { Label("无痕模式下暂停运行扩展",systemImage:"eye.slash") }
            } footer: {
                Text("支持菜单、详情面板、播放轨道、评论输入和 BPX 2 播放事件。查看和安装不会运行脚本。详情查询需按主机授权。启用评论扩展后，在视频评论或回复框点按排版按钮使用。图片 ZIP 和含固定按键的贴纸 JSON 请在「评论贴纸包」导入。评论贴纸的网络图片需逐张授权，预览确认后只会加入当前草稿。暂不支持评论按键存储。")
            }
            ForEach(rows) { row in
                Section {
                    NavigationLink { audit(row.script) } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(verbatim:row.script.title).font(.headline)
                            Text(verbatim:row.script.id).font(.caption).foregroundStyle(.secondary)
                            if let panel = row.script.panel {
                                Label(panel.name,systemImage:"rectangle.bottomthird.inset.filled").font(.caption)
                            }
                            if row.script.trackEntry != nil {
                                Label("播放轨道",systemImage:"list.bullet.rectangle").font(.caption).foregroundStyle(.secondary)
                            }
                            if let sub = row.script.subscription {
                                Label(sub.canControl ? "播放控制" : "播放事件",systemImage:"play.circle")
                                    .font(.caption).foregroundStyle(.tint)
                            }
                        }
                    }
                    notesStatus(row)
                    wikiStatus(row)
                    if row.script.managedSummary,!privateMode,!library.privacy.locked {
                        NavigationLink("字幕摘要记录") {
                            BpxSummaryHistory(installation:row.installation,scope:library.historyScope)
                        }
                    }
                    if row.script.form.fields.contains(where:\.editable) {
                        NavigationLink("扩展设置") { BpxPlayerOptions(row:row) }
                    }
                    Toggle("允许此扩展运行",isOn:toggle(row))
                    if !row.script.httpDomains.isEmpty {
                        Text("详情查询需单独授权。启用后可按主机授权，停用会清除全部查询授权。撤销查询不影响图片加载。")
                            .font(.footnote).foregroundStyle(.secondary)
                        ForEach(row.script.httpDomains.sorted(),id:\.self) { domain in
                            BpxHTTPGrantRow(row:row,domain:domain,issue:$issue)
                        }
                    }
                    Button("从本机文件更新",systemImage:"arrow.triangle.2.circlepath") {
                        guard phase == .active,!importing,preview == nil else { return }
                        updateSelection = row
                        importing = true
                    }.accessibilityIdentifier("bpx-update-" + row.id)
                    Button("移除扩展",role:.destructive) { removing = row }
                }
            }
        }
        .navigationTitle("本机播放器扩展")
        .onChange(of:revision,initial:true) { load() }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.javaScript,.plainText],onCompletion:select)
        .sheet(item:$preview,onDismiss:{ approvingUpdate = false }) { review in
            NavigationStack {
                audit(review.script,previous:review.previous).toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { preview = nil } }
                    ToolbarItem(placement:.confirmationAction) {
                        if review.previous != nil {
                            Button("确认更新") { approvingUpdate = true }.disabled(phase != .active)
                        } else {
                            Button("安装并保持关闭") { install(review) }.disabled(phase != .active)
                        }
                    }
                }
                .confirmationDialog("替换同 ID 扩展并清除旧数据？",isPresented:$approvingUpdate,titleVisibility:.visible) {
                    if review.previous != nil {
                        Button("替换并保持关闭",role:.destructive) { install(review) }
                    }
                    Button("取消",role:.cancel) {}
                } message: {
                    Text(verbatim:review.script.id + " · " + review.script.version + "\n请确认已查看权限变化。替换会移除旧设置、查询授权和扩展存储，无法撤销。")
                }
            }
        }
        .confirmationDialog("允许此脚本在本机运行？",isPresented:Binding(get:{ enabling != nil },
            set:{ if !$0 { enabling = nil } }),titleVisibility:.visible,presenting:enabling) { row in
            Button(row.script.subscription?.canControl == true ? "允许控制播放" : "允许本机运行") { if phase == .active { change(row,true) } }
            Button("取消",role:.cancel) {}
        } message: { row in
            let events = row.script.activationEvents(row.pending)
            let notice = events.isEmpty ? "" : "\n确认后将依次通知脚本 " + events.joined(separator:"、") + "。"
            Text(verbatim:row.id + "\n" + capabilities(row.script) + notice + "\n请仅启用自己信任的源码。")
        }
        .confirmationDialog("移除此扩展并清除它在本机所有账号下的数据？",isPresented:Binding(get:{ removing != nil },
            set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { row in
            Button("确认移除",role:.destructive) { change(row,nil) }
        }
        .problem($issue)
    }
}
