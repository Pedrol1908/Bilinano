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
    }
    struct Installed:Identifiable {
        let script:BpxLocalTrack
        let enabled:Bool
        var id:String { script.id }
    }
    private static var cache:(revision:String,rows:[Installed])?
    static func installed() throws -> [Installed] {
        if let cache,cache.revision == revision { return cache.rows }
        guard FileManager.default.fileExists(atPath:LibraryFiles.folder.appendingPathComponent(file).path)
        else { cache = (revision,[]); return [] }
        guard let records = LibraryFiles.read([Record].self,name:file) else { throw Failure("本机扩展列表无法读取。") }
        var seen = Set<String>()
        let rows = try records.map { record -> Installed in
            let script = try BpxLocalTrack(record.source)
            guard script.digest == record.digest,seen.insert(script.id).inserted else {
                throw Failure("扩展内容与安装时不一致，已停止加载。")
            }
            return Installed(script:script,enabled:record.enabled)
        }
        cache = (revision,rows)
        return rows
    }
    static var enabled:[BpxLocalTrack] {
        guard !UserDefaults.standard.bool(forKey:"privateMode"),let rows = try? installed() else { return [] }
        return rows.filter(\.enabled).map(\.script)
    }
    static var hasEnabled:Bool { enabled.contains { $0.subscription == nil } }
    static var controllers:[BpxLocalTrack] { enabled.filter { $0.subscription != nil } }
    private static func save(_ rows:[Installed]) throws {
        let persisted = rows.map { Record(source:$0.script.source,digest:$0.script.digest,enabled:$0.enabled) }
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
        try save(current + [Installed(script:script,enabled:false)])
    }
    static func change(_ script:BpxLocalTrack,enabled:Bool?) throws {
        var rows = try installed()
        guard let index = rows.firstIndex(where:{ $0.script.digest == script.digest && $0.id == script.id })
        else { throw Failure("扩展已变化，请重新查看清单。") }
        if let enabled { rows[index] = Installed(script:rows[index].script,enabled:enabled) }
        else { rows.remove(at:index) }
        try save(rows)
    }
    static func run(input:[String:Any]) async -> [Wire] {
        let start = ProcessInfo.processInfo.systemUptime
        let token = revision
        var results:[Wire] = []
        for script in enabled where script.subscription == nil {
            guard token == revision,!Task.isCancelled,!UserDefaults.standard.bool(forKey:"privateMode")
            else { return [] }
            let remaining = 18 - (ProcessInfo.processInfo.systemUptime - start)
            guard remaining > 0 else { break }
            do {
                let output = try await ScriptRuntime.offlinePlayerTrack(script,input:input,budget:remaining)
                results.append(output)
            } catch is CancellationError { return [] }
            catch { continue }
        }
        guard token == revision,!Task.isCancelled,!UserDefaults.standard.bool(forKey:"privateMode")
        else { return [] }
        return results
    }
}

struct BpxLocalTrackSettings:View {
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privateMode = false
    @State private var rows:[BpxLocalTrackStore.Installed] = []
    @State private var importing = false
    @State private var preview:BpxLocalTrack?
    @State private var enabling:BpxLocalTrack?
    @State private var removing:BpxLocalTrack?
    @State private var issue:String?
    private func load() {
        do { rows = try BpxLocalTrackStore.installed() }
        catch { rows = []; issue = error.localizedDescription }
    }
    private func change(_ script:BpxLocalTrack,_ enabled:Bool?) {
        do {
            try BpxLocalTrackStore.change(script,enabled:enabled)
            load()
        } catch { issue = error.localizedDescription }
    }
    private func select(_ result:Result<URL,Error>) {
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
            preview = try BpxLocalTrack(source)
        } catch { issue = error.localizedDescription }
    }
    private func capabilities(_ script:BpxLocalTrack) -> String {
        if let sub = script.subscription {
            let labels:[BpxControl.Event:String] = [.started:"开始",.paused:"暂停",.position:"进度",.rateChanged:"变速",.ended:"结束"]
            let names = BpxControl.Event.allCases.filter { sub.accepts($0) }.compactMap { labels[$0] }
            var lines = ["订阅播放事件 " + names.joined(separator:"、") + "。"]
            if script.metadata { lines.append("可读取视频编号、分 P 编号和时长。") }
            if sub.position { lines.append("可读取当前进度、倍速与播放状态。") }
            lines.append(sub.canControl ? "启用后可跳转、改倍速、暂停和显示提示。" : "仅可显示提示，不能控制播放。")
            return lines.joined(separator:"\n")
        }
        return script.metadata ? "可读取视频标题、简介、公开链接、时长、BV 号、AV 号和分 P 编号。不能控制播放。" : "不提供视频元数据。不能控制播放。"
    }
    private func audit(_ script:BpxLocalTrack) -> some View {
        List {
            Section("本机脚本 · 来源未经验证") {
                Text(verbatim:script.title).font(.headline)
                if !script.summary.isEmpty { Text(verbatim:script.summary) }
                LabeledContent("作者",value:script.author)
                LabeledContent("标识",value:script.id)
                LabeledContent("版本",value:script.version)
                LabeledContent("协议",value:"BPX \(script.protocolVersion)")
                LabeledContent("挂载点",value:script.slot)
                LabeledContent("处理函数",value:script.entry)
                if !script.license.isEmpty { LabeledContent("许可",value:script.license) }
            }
            Section("运行权限") {
                Text(capabilities(script))
                Text("仅离线运行。禁止联网、持久存储和读取账号。扩展使用清单中的默认设置。")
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
    private func install(_ script:BpxLocalTrack) {
        preview = nil
        do { try BpxLocalTrackStore.install(script); load() }
        catch { issue = error.localizedDescription }
    }
    private func toggle(_ row:BpxLocalTrackStore.Installed) -> Binding<Bool> {
        Binding(get:{ row.enabled },set:{ active in
            if active { enabling = row.script }
            else { change(row.script,false) }
        })
    }
    var body:some View {
        Form {
            Section {
                Button("导入本机 .bpx.js 文件") { importing = true }
                    .accessibilityIdentifier("bpx-track-import")
                if privateMode { Label("无痕模式下暂停运行扩展",systemImage:"eye.slash") }
            } footer: {
                Text("支持单挂载的播放轨道和 BPX 2 播放事件扩展。查看和安装不会运行脚本，启用后可在普通在线视频播放期间运行。")
            }
            ForEach(rows) { row in
                Section {
                    NavigationLink { audit(row.script) } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(verbatim:row.script.title).font(.headline)
                            Text(verbatim:row.script.id).font(.caption).foregroundStyle(.secondary)
                            if let sub = row.script.subscription {
                                Label(sub.canControl ? "播放控制" : "播放事件",systemImage:"play.circle")
                                    .font(.caption).foregroundStyle(.tint)
                            }
                        }
                    }
                    Toggle("允许此扩展运行",isOn:toggle(row))
                    Button("移除扩展",role:.destructive) { removing = row.script }
                }
            }
        }
        .navigationTitle("本机播放器扩展")
        .onChange(of:revision,initial:true) { load() }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.javaScript,.plainText],onCompletion:select)
        .sheet(item:$preview) { script in
            NavigationStack {
                audit(script).toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { preview = nil } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("安装并保持关闭") { install(script) }.disabled(phase != .active)
                    }
                }
            }
        }
        .confirmationDialog("允许此脚本在播放时运行？",isPresented:Binding(get:{ enabling != nil },
            set:{ if !$0 { enabling = nil } }),titleVisibility:.visible,presenting:enabling) { script in
            Button(script.subscription?.canControl == true ? "允许控制播放" : "允许离线运行") { if phase == .active { change(script,true) } }
            Button("取消",role:.cancel) {}
        } message: { script in
            Text(verbatim:script.id + "\n" + capabilities(script) + "请仅启用自己信任的源码。")
        }
        .confirmationDialog("移除此播放器扩展？",isPresented:Binding(get:{ removing != nil },
            set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { script in
            Button("确认移除",role:.destructive) { change(script,nil) }
        }
        .problem($issue)
    }
}
