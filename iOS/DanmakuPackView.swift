// GPL-3.0 · DanmakuSettingsPanel, CommunityDanmakuPackDialog and VideoPlayerSectionSuccessOverlay.
import SwiftUI
import UniformTypeIdentifiers

struct DanmakuPackView:View {
    typealias Policy = DanmakuPackPolicy
    let engine:Transport?
    @Binding var words:String
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @AppStorage(BpxLocalTrackStore.revisionKey) private var extensionRevision = ""
    @AppStorage("privateMode") private var privateMode = false
    @State private var importing = false
    @State private var saving = false
    @State private var packs:[Policy.Pack] = []
    @State private var selected = ""
    @State private var attempt:UUID?
    @State private var task:Task<Void,Never>?
    @State private var ready:Prepared?
    @State private var status:String?
    @State private var confirm = false
    private struct Prepared {
        let file:CachedExport
        let count:Int
        let source:BulletWindow.Source?
    }
    private var pack:Policy.Pack? { packs.first { $0.id == selected } }
    private var available:Bool {
        !library.privacy.locked && attempt == nil && !saving
    }
    private func owns(_ source:BulletWindow.Source?) -> Bool {
        !library.privacy.locked && (source == nil || engine?.danmakuExportSource == source)
    }
    private func reset() {
        task?.cancel()
        task = nil
        attempt = nil
        ready?.file.discard()
        ready = nil
        status = nil
        saving = false
        confirm = false
    }
    private func prepare(source:BulletWindow.Source?,operation:@escaping @Sendable () throws -> Policy.Document) {
        guard available,owns(source) else { return }
        reset()
        let ticket = UUID()
        attempt = ticket
        task = Task { @MainActor in
            let work = Task.detached(priority:.userInitiated) { () throws -> (CachedExport,Int) in
                try Task.checkCancellation()
                let document = try operation()
                try Task.checkCancellation()
                return (try CachedExport.danmaku(document),document.count)
            }
            defer { if attempt == ticket { task = nil; attempt = nil } }
            do {
                let (file,count) = try await withTaskCancellationHandler(operation:{ try await work.value },
                                                                         onCancel:{ work.cancel() })
                guard !Task.isCancelled,attempt == ticket,owns(source) else { file.discard(); return }
                ready = Prepared(file:file,count:count,source:source)
            } catch {
                if attempt == ticket,!Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
    private func export(_ format:Policy.Kind) {
        guard let snapshot = engine?.danmakuExportSnapshot() else { status = "当前暂无可导出的弹幕"; return }
        prepare(source:snapshot.source) { try Policy.encode(snapshot,as:format) }
    }
    nonisolated private static func read(_ url:URL) throws -> [Policy.Pack] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard url.isFileURL,info.isRegularFile == true,info.isSymbolicLink != true,
              (info.fileSize ?? 0) <= Policy.inputLimit else { throw Failure("请选择不超过 512 KB 的本地规则文件") }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= Policy.inputLimit {
            try Task.checkCancellation()
            guard let block = try handle.read(upToCount:16384),!block.isEmpty else { break }
            data.append(block)
        }
        return try Policy.read(data)
    }
    private func open(_ url:URL) {
        guard available else { return }
        reset()
        packs = []
        selected = ""
        let ticket = UUID()
        attempt = ticket
        task = Task { @MainActor in
            defer { if attempt == ticket { attempt = nil; task = nil } }
            let work = Task.detached(priority:.userInitiated) { try Self.read(url) }
            do {
                let values = try await withTaskCancellationHandler(operation:{ try await work.value },
                                                                   onCancel:{ work.cancel() })
                guard !Task.isCancelled,attempt == ticket,!library.privacy.locked else { return }
                packs = values
                selected = values.first?.id ?? ""
            } catch {
                if attempt == ticket,!Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
    @ViewBuilder private var preview:some View {
        if let pack {
            Section("预览词包") {
                if packs.count > 1 {
                    Picker("选择词包",selection:$selected) {
                        ForEach(packs) { item in Text(verbatim:item.name).tag(item.id) }
                    }
                } else { Text(verbatim:pack.name) }
                if !pack.detail.isEmpty { Text(verbatim:pack.detail).font(.footnote) }
                let result = pack.result
                let groups = result.sections
                Text("关键词 \(groups.keyword.count) · 正则 \(groups.regex.count) · 用户 \(groups.userHash.count)")
                if result.skippedDisabled > 0 || !result.invalid.isEmpty {
                    Text("忽略无效或高风险规则 \(result.invalid.count) 条，跳过禁用或超出上限的规则 \(result.skippedDisabled) 条")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                DisclosureGroup("查看可用规则（\(result.rules.count)）") {
                    ForEach(result.rules,id:\.self) { rule in Text(verbatim:rule).font(.caption) }
                }
                Button("合并到本地屏蔽规则") { confirm = true }
                    .disabled(!available || !result.canImport)
            }
        }
    }
    @ViewBuilder private var output:some View {
        if let ready,let url = ready.file.files.first,owns(ready.source) {
            Section("已生成 \(ready.count) 条") {
                Text(verbatim:url.lastPathComponent).font(.footnote)
                Button("存储到文件",systemImage:"folder") { if available,owns(ready.source) { saving = true } }
                ShareLink(item:url) { Label("系统分享",systemImage:"square.and.arrow.up") }
                    .disabled(!available)
                Button("清除临时文件") { reset() }
            }
        }
    }
    var body:some View {
        NavigationStack {
            Form {
                if engine != nil {
                    Section {
                        Button("导出 XML") { export(.xml) }
                        Button("导出 ASS 字幕") { export(.ass) }
                    } header: { Text("当前分 P") } footer: {
                        Text("导出当前已加载的普通弹幕，包括被本地规则过滤的内容和有效扩展提供的普通弹幕。XML 含发送者哈希和弹幕编号，扩展弹幕不含真实发送者和服务器编号。")
                    }.disabled(!available || engine?.danmakuExportSource == nil)
                }
                Section {
                    Button("从文件导入词包或规则") { importing = true }
                    Button("导出本地屏蔽词包 JSON") {
                        let current = words
                        prepare(source:nil) { try Policy.exportRules(current) }
                    }.disabled(words.trimmed.isEmpty)
                } header: { Text("本地屏蔽词包") } footer: {
                    Text("可选择社区词包 JSON 或本地 TXT、XML 规则文件。预览后手动合并，每包最多 500 条。")
                }.disabled(!available)
                if attempt != nil {
                    HStack { ProgressView(); Text("正在处理文件"); Spacer(); Button("取消") { reset() } }
                }
                if let status { Text(status).font(.footnote) }
                output
                preview
            }
            .navigationTitle("弹幕文件与词包").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("完成") { close() } } }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.json,.xml,.plainText,.data]) { result in
                switch result {
                case .success(let url): open(url)
                case .failure(let error): status = error.localizedDescription
                }
            }
            .sheet(isPresented:$saving) {
                if let ready,owns(ready.source) {
                    FileDestination(export:ready.file) { count in
                        saving = false
                        guard self.ready?.file.id == ready.file.id,owns(ready.source) else { return }
                        status = count > 0 ? "文件已存储" : "未存储文件"
                    }
                }
            }
            .confirmationDialog("将可用规则合并到本机？",isPresented:$confirm,titleVisibility:.visible) {
                Button("确认合并") {
                    guard available,let pack,pack.result.canImport else { return }
                    let merged = pack.merged(words)
                    if merged.added > 0 { words = merged.value }
                    status = "新增 \(merged.added) 条屏蔽规则"
                    packs = []
                }
                Button("取消",role:.cancel) {}
            }
            .onChange(of:engine?.danmakuExportSource) { reset() }
            .onChange(of:extensionRevision) { reset() }
            .onChange(of:privateMode) { reset() }
            .onChange(of:library.historyScope) { reset(); packs = [] }
            .onChange(of:library.privacy.locked) { if library.privacy.locked { reset(); packs = []; close() } }
            .onDisappear { reset() }
        }
    }
}
