// GPL-3.0 · BpxWorkshopComponents, BpxInstallAuditSheet, BpxSourceAuditSheet
// and both official media templates. The picker never installs on selection.
import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

private struct BpxMediaReview:Identifiable {
    let id = UUID()
    let candidate:BpxMediaSource
    let previous:BpxMediaAccess?
    let origin:String
    let kind:BpxMediaUpgradePolicy.Origin
    let inspecting:Bool
    let scope:HistoryScope
    let revision:String
}

private struct BpxMediaSourceText:View {
    let text:String
    @State private var query = ""
    private struct Line:Identifiable {
        let id:Int
        let value:String
    }
    private var matches:[Line] {
        let needle = query.trimmed
        return text.components(separatedBy:"\n").enumerated().compactMap { offset,line in
            guard needle.isEmpty || line.localizedCaseInsensitiveContains(needle) else { return nil }
            return Line(id:offset+1,value:line)
        }
    }
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:6) {
                ForEach(matches) { line in
                    HStack(alignment:.firstTextBaseline,spacing:10) {
                        Text(verbatim:String(line.id)).foregroundStyle(.secondary)
                            .frame(minWidth:36,alignment:.trailing).accessibilityHidden(true)
                        Text(verbatim:line.value).textSelection(.enabled)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
            }.font(.caption.monospaced()).padding(.horizontal,12)
        }
        .searchable(text:$query,prompt:"搜索脚本原文")
        .navigationTitle("脚本原文")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

private struct BpxMediaAudit:View {
    let review:BpxMediaReview
    let valid:() -> Bool
    let install:(Bool) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var confirming = false
    @State private var keepSettings = false
    @State private var problem:String?
    @State private var committing = false
    private var item:BpxMediaSource { review.candidate }
    private var canKeepSettings:Bool {
        guard let prior = review.previous,prior.values != item.form.resolved() else { return false }
        return BpxMediaUpgradePolicy.samePackage(prior.source,origin:prior.origin,item,from:review.kind)
    }
    private func accept() {
        guard phase == .active,valid(),!review.inspecting,!committing else { return }
        committing = true
        do { try install(canKeepSettings && keepSettings); dismiss() }
        catch {
            committing = false
            problem = (error as? Failure)?.message ?? "未能安装视频来源，请重新打开文件。"
        }
    }
    private func field(_ title:String,_ value:String) -> some View {
        LabeledContent { Text(verbatim:value).textSelection(.enabled) } label: { Text(title) }
    }
    private func code(_ source:BpxMediaSource,title:String) -> some View {
        let hash = SHA256.hash(data:Data(source.source.utf8)).map { String(format:"%02x",$0) }.joined()
        return Group {
            NavigationLink {
                if valid() { BpxMediaSourceText(text:source.source) }
            } label: { Label(title,systemImage:"chevron.left.forwardslash.chevron.right") }
            Text(verbatim:"SHA-256  " + hash).font(.caption2.monospaced())
                .foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
    @ViewBuilder private var networkSummary:some View {
        if item.usesHTTP {
            if item.declaresUserDomains {
                Label("userDomains · 由你填写公开 HTTPS 地址",systemImage:"link")
            }
            if !item.networkDomains.isEmpty {
                Text("脚本声明的主机").font(.subheadline)
                ForEach(item.networkDomains.sorted(),id:\.self) { host in
                    Text(verbatim:host).font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
                }
            }
            Text("启用后可按入口和主机授权 HTTPS GET 查询。脚本可将已填写的设置和入口收到的信息发送到所选主机。请求不附带 B 站登录信息。")
                .font(.footnote).foregroundStyle(.secondary)
            if !review.inspecting {
                Text("安装或替换后默认关闭，未授权任何主机。请先保存设置，启用后再到「设置与查询授权」选择主机。")
                    .font(.footnote)
            }
        } else {
            if item.declaresUserDomains {
                Label("userDomains · 此离线示例不启用自定义端点",systemImage:"network.slash")
            }
            Text("脚本只在本机离线运行，不能访问站内账号、网络或持久存储。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var iptvSummary:some View {
        if item.officialIPTV {
            Section("官方 IPTV 模板 · M3U / TXT") {
                Text("可填写主订阅和附加订阅。同名频道合并为多条线路。地址都留空时展示演示频道，播放公开测试流仍需确认。")
                Text("频道、搜索和播放解析可分别查询订阅。请只为需要的入口授权。模板没有剧集详情入口。")
                Label("storage · 本机分片缓存",systemImage:"internaldrive")
                Text("默认缓存频道列表 15 分钟，也可选不缓存、1 小时或 6 小时。缓存可能包含订阅地址和播放链接。保存新设置或停用时清除。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("可设置分组或频道屏蔽关键词和 User-Agent。只使用有权访问的公开来源。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var summary:some View {
        Section("来源与作者") {
            Text(verbatim:item.title).font(.headline)
            if !item.summary.isEmpty { Text(verbatim:item.summary).font(.callout) }
            field("来自",review.origin)
            field("标识",item.id)
            field("版本",item.version)
            field("作者",item.author.isEmpty ? "未注明" : item.author)
            field("脚本大小","\(item.source.utf8.count) 字节")
            code(item,title:"查看脚本原文")
        }
        Section("声明的权限") {
            Label("externalPlayback · 外部媒体播放",systemImage:"play.rectangle")
            networkSummary
            Text("加载外部封面需逐张确认，播放第三方媒体前会另行询问。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        iptvSummary
        Section("提供的功能") {
            if !item.searches.isEmpty {
                Text("点击主搜索页的扩展搜入口后，所选来源会收到已提交的关键词。输入建议和站内搜索结果不会传给脚本。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(item.mounts,id:\.self) { mount in
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:BpxMediaPermissionLabels.title(mount.slot) + " · " + mount.title)
                    Text(verbatim:mount.slot + " / " + mount.id + " / " + mount.entry)
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    if review.inspecting,item.usesHTTP {
                        let hosts = (review.previous?.grants[mount.slot] ?? []).sorted()
                        Text(verbatim:hosts.isEmpty ? "未授权查询主机" : "已授权查询 " + hosts.joined(separator:"、"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
    var body:some View {
        Form {
            if valid() {
                summary
                if !review.inspecting {
                    if let prior = review.previous?.source {
                        Section("将替换已安装的同名标识") {
                            field("原名称",prior.title)
                            field("原版本",prior.version)
                            field("原作者",prior.author.isEmpty ? "未注明" : prior.author)
                            code(prior,title:"对照已安装脚本")
                            if canKeepSettings {
                                Toggle("保留相同脚本的来源设置",isOn:$keepSettings)
                                Text("两份文件的来源和字节一致。保留设置可能包含你填写的订阅地址。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if prior.provider == item.provider {
                                Text("原收藏和播放进度继续保留。")
                            } else {
                                Text("原收藏和播放进度按旧文件单独保留。安装后可在频道或详情中选择迁移匹配的记录。旧查询权限不会转交。")
                            }
                        }
                    }
                    Section {
                        Button(review.previous == nil ? (item.usesHTTP ? "安装并保持关闭" : "确认安装") : "继续替换") {
                            if review.previous == nil { accept() }
                            else { confirming = true }
                        }
                        .disabled(phase != .active || committing)
                    } footer: {
                        Text("作者和版本由脚本自行声明。摘要仅用于核对文件内容，请只安装你信任的脚本。")
                    }
                }
            } else { Text("来源或账号已变更，请关闭后重新打开。") }
        }
        .navigationTitle(review.inspecting ? "视频来源信息" : "安装前审阅")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button(review.inspecting ? "完成" : "取消") { dismiss() }
            }
        }
        .confirmationDialog("确认替换此视频来源？",isPresented:$confirming,titleVisibility:.visible) {
            Button("替换已安装脚本",role:.destructive) { accept() }
            Button("取消",role:.cancel) {}
        } message: {
            if let old = review.previous?.source {
                Text(verbatim:old.title + " " + old.version + " → " + item.title + " " + item.version +
                    "。替换将覆盖原脚本，包括相同版本或更低版本。" +
                    (canKeepSettings && keepSettings ? "保留原设置。" : "恢复默认设置。") +
                    "清除原授权和缓存。" + (item.usesHTTP ? "重新启用后需再次授权。" : ""))
            }
        }
        .problem($problem)
    }
}

struct BpxMediaSettings:View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxMediaStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privateMode = false
    private static let limit = 192 * 1024
    private static let sample = "external-vod-template.bpx.js"
    private static let iptv = "iptv-live-template.bpx.js"
    private struct Session:Equatable {
        let scope:HistoryScope
        let revision:String
    }
    private struct Selection:Identifiable {
        let id = UUID()
        let session:Session
        let updating:BpxMediaAccess?
    }
    @State private var loaded:Session?
    @State private var items:[BpxMediaAccess] = []
    @State private var picking = false
    @State private var selection:Selection?
    @State private var reading:Task<Void,Never>?
    @State private var review:BpxMediaReview?
    @State private var removing:BpxMediaAccess?
    @State private var problem:String?
    private var session:Session? {
        let scope = library.historyScope
        guard library.ready,!privateMode,!library.privacy.locked,!library.showLogin,
              scope.accepts(library.historyScope,loggedIn:library.account?.id) else { return nil }
        return Session(scope:scope,revision:revision)
    }
    private func current(_ expected:Session) -> Bool {
        loaded == expected && session == expected && !UserDefaults.standard.bool(forKey:"privateMode") &&
            (UserDefaults.standard.string(forKey:BpxMediaStore.revisionKey) ?? "") == expected.revision
    }
    private func clearSelection() {
        reading?.cancel()
        reading = nil
        selection = nil
        picking = false
    }
    private func reload() {
        clearSelection()
        review = nil
        removing = nil
        loaded = nil
        items = []
        problem = nil
        guard let session,!UserDefaults.standard.bool(forKey:"privateMode") else { return }
        do {
            let rows = try BpxMediaStore.installed(session.scope)
            guard session == self.session else { return }
            items = rows.filter { $0.scope == session.scope }
            loaded = session
        } catch { problem = "无法读取当前账号的视频来源。" }
    }
    private func change(_ row:BpxMediaAccess,enabled:Bool?,in owner:Session) {
        guard phase == .active,current(owner),row.scope == owner.scope else { return }
        do { try BpxMediaStore.change(row,enabled:enabled); reload() }
        catch { problem = (error as? Failure)?.message ?? "视频来源状态已变化，请刷新。" }
    }
    private func preview(_ text:String,origin:String,kind:BpxMediaUpgradePolicy.Origin = .file,
                         in owner:Session,updating:BpxMediaAccess? = nil) throws {
        guard current(owner),!Task.isCancelled else { throw CancellationError() }
        guard text.utf8.count <= Self.limit else { throw Failure("脚本超过 192 KiB。") }
        let item = try BpxMediaSource(text)
        if let updating,item.id != updating.source.id {
            throw Failure("脚本标识与要更新的来源不同，请从“导入本地脚本”单独添加。")
        }
        let previous = items.first { $0.source.id == item.id }
        guard current(owner),!Task.isCancelled else { throw CancellationError() }
        review = .init(candidate:item,previous:previous,origin:origin,kind:kind,inspecting:false,
                       scope:owner.scope,revision:owner.revision)
    }
    private func choose(in owner:Session,updating:BpxMediaAccess? = nil) {
        guard phase == .active,current(owner),selection == nil,review == nil else { return }
        selection = Selection(session:owner,updating:updating)
    }
    private nonisolated static func read(_ url:URL,limit:Int) async throws -> String {
        try Task.checkCancellation()
        guard url.isFileURL,url.pathExtension.lowercased() == "js" else { throw Failure("请选择本地 .js 文件。") }
        let acquired = url.startAccessingSecurityScopedResource()
        defer { if acquired { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,(values.fileSize ?? 0) <= limit else {
            throw Failure("请选择 192 KiB 内的普通 JavaScript 文件。")
        }
        let stream = try FileHandle(forReadingFrom:url)
        defer { try? stream.close() }
        var bytes = Data()
        while let part = try stream.read(upToCount:16384),!part.isEmpty {
            try Task.checkCancellation()
            guard part.count <= limit-bytes.count else { throw Failure("脚本超过 192 KiB。") }
            bytes.append(part)
        }
        guard !bytes.isEmpty,!bytes.contains(0),let text = String(data:bytes,encoding:.utf8)
        else { throw Failure("文件应为非空 UTF-8 脚本。") }
        return text
    }
    private func selected(_ result:Result<[URL],Error>,request:Selection) {
        guard selection?.id == request.id,current(request.session),reading == nil else { return }
        guard case .success(let urls) = result,urls.count == 1,let url = urls.first else {
            clearSelection()
            problem = "无法打开所选文件。"
            return
        }
        reading = Task { @MainActor in
            defer { if selection?.id == request.id { reading = nil; selection = nil } }
            do {
                let source = try await Self.read(url,limit:Self.limit)
                guard selection?.id == request.id,current(request.session),!Task.isCancelled else { return }
                try preview(source,origin:"本地文件 · " + url.lastPathComponent,
                            in:request.session,updating:request.updating)
            } catch {
                guard !Task.isCancelled,selection?.id == request.id,current(request.session) else { return }
                problem = (error as? Failure)?.message ?? "无法读取或解析所选脚本。"
            }
        }
    }
    @ViewBuilder private func section(_ row:BpxMediaAccess,owner:Session) -> some View {
        Section {
            Toggle(isOn:Binding(get:{ row.enabled },set:{ change(row,enabled:$0,in:owner) })) {
                VStack(alignment:.leading,spacing:3) {
                    Text(verbatim:row.source.title).font(.headline)
                    Text(verbatim:row.source.author + " · " + row.source.version)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.disabled(phase != .active)
            if row.source.usesHTTP || row.source.form.fields.contains(where:{
                $0.editable && !row.source.urlKeys.contains($0.key)
            }) {
                NavigationLink {
                    if current(owner),row.scope == owner.scope {
                        PrivacyGate {
                            BpxMediaPermissions(row:row,revision:owner.revision)
                                .id(row.installation)
                        }
                    } else { Text("视频来源已变更。") }
                } label: {
                    Label(row.source.usesHTTP ? "设置与查询授权" : "来源设置",systemImage:"slider.horizontal.3")
                }.accessibilityIdentifier("bpx-media-permissions-" + row.id)
            }
            if row.source.usesHTTP {
                let count = row.grants.values.reduce(0) { $0 + $1.count }
                if !row.enabled {
                    Text("已停用。可先保存设置，启用后再按入口授权。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if row.source.officialIPTV,row.values["m3uUrl",default:""].trimmed.isEmpty,
                          row.values["backupUrl",default:""].trimmed.isEmpty {
                    Text("未设置订阅地址，仅展示演示频道。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("已授权 \(count) 组入口和主机。停用将撤回全部查询权限。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if row.enabled {
                ForEach(row.source.mounts.filter { $0.slot == "channel.feed" || $0.slot == "search.source" },
                        id:\.self) { mount in
                    NavigationLink {
                        if current(owner),row.scope == owner.scope {
                            PrivacyGate { BpxMediaChannel(access:row,mount:mount) }
                        } else { Text("视频来源已变更。") }
                    } label: {
                        Label {
                            Text(verbatim:mount.title.isEmpty ? (mount.slot == "channel.feed" ? "频道" : "搜索") : mount.title)
                        } icon: { Image(systemName:mount.slot == "channel.feed" ? "play.rectangle" : "magnifyingglass") }
                    }
                }
            }
            Button("查看来源与权限",systemImage:"doc.text.magnifyingglass") {
                guard current(owner) else { return }
                review = .init(candidate:row.source,previous:row,origin:"本机已安装",kind:row.origin,inspecting:true,
                    scope:owner.scope,revision:owner.revision)
            }
            Button("从本地文件更新",systemImage:"arrow.triangle.2.circlepath") { choose(in:owner,updating:row) }
            Button("删除视频来源",systemImage:"trash",role:.destructive) {
                if current(owner) { removing = row }
            }
        }
    }
    private func contents(_ owner:Session) -> some View {
        List {
            Section {
                Button("导入本地脚本",systemImage:"doc.badge.plus") { choose(in:owner) }
                if let sample = Pai.samples[Self.sample] {
                    Button("预览 BiliPai 离线点播示例",systemImage:"film.stack") {
                        guard phase == .active,current(owner) else { return }
                        do { try preview(sample,origin:"内置示例 · " + Self.sample,kind:.cookbook,in:owner) }
                        catch { problem = (error as? Failure)?.message ?? "无法解析内置示例。" }
                    }
                }
                if let sample = Pai.samples[Self.iptv] {
                    Button("预览 BiliPai 直播频道模板",systemImage:"tv") {
                        guard phase == .active,current(owner) else { return }
                        do { try preview(sample,origin:"内置示例 · " + Self.iptv,kind:.cookbook,in:owner) }
                        catch { problem = (error as? Failure)?.message ?? "无法解析内置直播模板。" }
                    }.accessibilityIdentifier("bpx-media-iptv-preview")
                }
                if reading != nil { ProgressView("正在读取脚本…") }
            } footer: {
                Text("只接受 192 KiB 内的 UTF-8 .js 脚本。预览和安装不会运行脚本。直播模板支持主备订阅和缓存，需单独授权查询主机。播放外部媒体前会另行询问。")
            }
            if items.isEmpty { Text("还没有安装视频来源").foregroundStyle(.secondary) }
            ForEach(items) { row in section(row,owner:owner) }
        }
        .disabled(selection != nil || phase != .active)
        .background {
            if let request = selection {
                Color.clear
                    .fileImporter(isPresented:$picking,allowedContentTypes:[.javaScript,.plainText],
                                  allowsMultipleSelection:false) { result in
                        selected(result,request:request)
                    } onCancellation: {
                        if selection?.id == request.id { clearSelection() }
                    }
                    .onAppear {
                        if selection?.id == request.id,reading == nil,current(request.session) { picking = true }
                    }
                    .id(request.id)
            }
        }
        .confirmationDialog("删除此视频来源？",isPresented:Binding(get:{ removing != nil },
            set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { row in
            Button("删除",role:.destructive) { change(row,enabled:nil,in:owner) }
            Button("取消",role:.cancel) {}
        } message: { row in
            Text(verbatim:row.source.title + " · " + row.source.version +
                "\n删除该来源及旧版保留的收藏、播放进度、设置和缓存。若想保留记录，请先停用。")
        }
        .sheet(item:$review) { draft in
            NavigationStack {
                PrivacyGate {
                    BpxMediaAudit(review:draft,valid:{
                        current(owner) && review?.id == draft.id && draft.scope == owner.scope &&
                            draft.revision == owner.revision
                    },install:{ keep in
                        guard !draft.inspecting,current(owner),phase == .active,review?.id == draft.id,
                              draft.scope == owner.scope,draft.revision == owner.revision else { throw CancellationError() }
                        try BpxMediaStore.install(draft.candidate,replacing:draft.previous,scope:owner.scope,
                                                  origin:draft.kind,keepSettings:keep)
                        reload()
                    })
                }
            }
        }
    }
    var body:some View {
        Group {
            if let session,loaded == session { contents(session) }
            else if session == nil {
                ContentUnavailableView(privateMode ? "无痕模式下暂停视频来源" : "视频来源已锁定",systemImage:"lock")
            } else { Button("重新读取视频来源") { reload() } }
        }
        .navigationTitle("BPX 视频来源")
        .onChange(of:session,initial:true) { reload() }
        .onDisappear { if reading != nil { clearSelection() } }
        .problem($problem)
    }
}
