// GPL-3.0 · BpxWorkshopComponents, BpxInstallAuditSheet, BpxIptvPlaylistImporter.
import SwiftUI
import UniformTypeIdentifiers

struct IPTVLibraryView:View {
    @Environment(Library.self) private var library
    @AppStorage("privateMode") private var privateMode = false
    @State private var store:IPTVStore?
    @State private var edit:Edit?
    @State private var removal:IPTVSource?
    @State private var selection:UUID?
    @State private var warning:String?
    private struct Edit:Identifiable {
        let id = UUID()
        let old:IPTVSource?
        let online:Bool
    }
    private var account:HistoryScope? {
        guard !privateMode,!library.privacy.locked,!library.showLogin,library.ready else { return nil }
        return library.historyScope
    }
    private func reset() {
        store?.end()
        selection = nil
        edit = nil
        removal = nil
        warning = nil
        guard account != nil else { store = nil; return }
        let next = IPTVStore(library:library)
        store = next
        do { try next.reload() } catch { warning = "无法打开本账号的直播源目录。" }
    }
    private func actions(_ row:IPTVSource) -> some View {
        Group {
            Button(row.subscription == nil ? "重新导入文件" : "编辑订阅",systemImage:"pencil") {
                edit = Edit(old:row,online:row.subscription != nil)
            }
            Button("删除直播源",systemImage:"trash",role:.destructive) { removal = row }
        }
    }
    private func catalog(_ session:IPTVStore) -> some View {
        List {
            Section {
                Button("从文件导入",systemImage:"doc.badge.plus") { edit = Edit(old:nil,online:false) }
                Button("添加 HTTPS 订阅",systemImage:"link.badge.plus") { edit = Edit(old:nil,online:true) }
            } footer: {
                Text("支持 UTF-8 编码的 M3U、M3U8 和 TXT 频道列表。直播源、收藏和首选线路仅保存在此设备和当前账号。")
            }
            Section("我的直播源") {
                if session.sources.isEmpty { Text("尚未导入直播源").foregroundStyle(.secondary) }
                ForEach(session.sources) { row in
                    HStack {
                        Button { selection = row.id } label: {
                            HStack(spacing:12) {
                                Image(systemName:row.subscription == nil ? "doc.text" : "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(.tint).frame(width:26)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(verbatim:row.name).font(.headline)
                                    Text(verbatim:row.summary).font(.caption).foregroundStyle(.secondary)
                                    Text(row.updated,format:.dateTime.year().month().day().hour().minute())
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength:4)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Menu { actions(row) } label: {
                            Image(systemName:"ellipsis.circle").frame(width:44,height:44)
                        }.accessibilityLabel("管理直播源")
                    }.contextMenu { actions(row) }
                }
            }
        }
        .sheet(item:$edit) { request in
            NavigationStack {
                PrivacyGate {
                    IPTVImportView(store:session,old:request.old,online:request.online)
                }
            }
        }
        .navigationDestination(item:$selection) { id in
            PrivacyGate { IPTVChannels(store:session,id:id) }
        }
        .confirmationDialog("删除直播源及其收藏？",isPresented:Binding(get:{ removal != nil },
            set:{ if !$0 { removal = nil } }),titleVisibility:.visible,presenting:removal) { row in
            Button("删除",role:.destructive) {
                do { try session.remove(row) } catch { warning = "删除失败，请重新打开直播源目录。" }
            }
            Button("取消",role:.cancel) {}
        } message: { row in Text(verbatim:row.name) }
    }
    var body:some View {
        Group {
            if let store,store.current,store.scope == account { catalog(store) }
            else if account == nil {
                ContentUnavailableView(privateMode ? "无痕模式下暂停直播源" : "直播源已锁定",systemImage:"lock.fill")
            } else { ProgressView() }
        }
        .onChange(of:account,initial:true) { reset() }
        .navigationTitle("IPTV 直播源")
        .problem($warning)
    }
}

private struct IPTVImportView:View {
    let store:IPTVStore
    let old:IPTVSource?
    let online:Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var primary = ""
    @State private var backup = ""
    @State private var agent = ""
    @State private var excluded = ""
    @State private var minutes = 15
    @State private var picking = false
    @State private var ticket:UUID?
    @State private var job:Task<Void,Never>?
    @State private var draft:IPTVPreview?
    @State private var warning:String?
    @State private var initialized = false
    private var plan:IPTVPolicy.Subscription? {
        try? IPTVPolicy.Subscription(primary:primary,backup:backup,minutes:minutes,excluded:excluded)
    }
    private static var types:[UTType] {
        IPTVPolicy.extensions.compactMap { UTType(filenameExtension:$0) } + [.plainText]
    }
    private func cancel() {
        ticket = nil
        job?.cancel()
        job = nil
    }
    private func preview(_ file:URL? = nil) {
        guard store.current,ticket == nil,draft == nil else { return }
        let id = UUID()
        ticket = id
        job = Task { @MainActor in
            defer { if ticket == id { ticket = nil; job = nil } }
            do {
                let value:IPTVPreview
                if online {
                    let request = try IPTVPolicy.Subscription(primary:primary,backup:backup,minutes:minutes,excluded:excluded)
                    value = try await IPTVPreview.online(request,name:name,agent:agent,old:old)
                } else if let file {
                    value = try await IPTVPreview.local(file,name:name,agent:agent,old:old)
                } else { return }
                guard ticket == id,store.current,!Task.isCancelled else { return }
                draft = value
            } catch {
                guard ticket == id,store.current,!Task.isCancelled else { return }
                warning = (error as? Failure)?.message ?? "无法读取直播源，请检查文件或订阅地址。"
            }
        }
    }
    private func text(_ title:String,_ value:Binding<String>) -> some View {
        TextField(title,text:value).textInputAutocapitalization(.never).autocorrectionDisabled()
    }
    @ViewBuilder private var fields:some View {
        Section("显示名称") { TextField("可选，默认使用文件名或订阅名",text:$name) }
        if online {
            Section {
                text("主订阅 HTTPS 地址",$primary).keyboardType(.URL)
                text("附加 HTTPS 地址，可选",$backup).keyboardType(.URL)
            } footer: {
                Text("两份订阅都会读取。同组同名的频道会合并，任一订阅失败时可使用另一份。请勿填写账号、密码或令牌。")
            }
            Section {
                Picker("列表缓存",selection:$minutes) {
                    Text("不缓存").tag(0)
                    Text("15 分钟").tag(15)
                    Text("1 小时").tag(60)
                    Text("6 小时").tag(360)
                }
                TextField("屏蔽分组或频道关键词，逗号分隔",text:$excluded,axis:.vertical)
            }
        }
        Section {
            text("User-Agent，可选",$agent)
        } footer: { Text(online ? "用于读取订阅和播放线路。" : "仅用于播放线路。") }
        Section {
            if online {
                if let plan {
                    ForEach(plan.urls,id:\.self) { url in
                        Label(url.host ?? "",systemImage:"globe").font(.callout)
                    }
                }
                Button("允许访问并读取预览") { preview() }
            } else { Button("选择频道列表并预览") { picking = true } }
        } footer: {
            Text(online ? "预览仅联系列出的订阅域名。打开频道页时按缓存时长更新，失败后可使用上次保存的列表。选择不缓存时不会保存频道列表。" :
                "最大 6 MiB。仅在本机读取，按上游 148 KiB 紧凑列表容量导入，超出部分会在预览中说明。")
        }
    }
    @ViewBuilder private func audit(_ value:IPTVPreview) -> some View {
        Section("确认直播源") {
            Text(verbatim:value.source.name).font(.headline)
            Text(verbatim:value.source.summary + " · \(value.streams) 条线路")
            if let plan = value.source.subscription {
                ForEach(plan.urls,id:\.self) { url in
                    Text(verbatim:url.host ?? "").font(.callout)
                }
                if plan.minutes > 0,value.encoded == nil { Text("列表过大，将仅使用内存缓存。") }
            }
            if value.list.invalid > 0 { Text("已忽略 \(value.list.invalid) 条无效或非公网线路") }
            if value.list.excluded > 0 { Text("已按关键词过滤 \(value.list.excluded) 条线路") }
            if value.list.excess > 0 { Text("已略过超出每台 12 条上限的 \(value.list.excess) 条线路") }
            if value.list.truncated > 0 { Text("已因容量限制截断末尾 \(value.list.truncated) 个频道").foregroundStyle(.orange) }
            ForEach(value.list.warnings,id:\.self) { notice in Text(verbatim:notice).foregroundStyle(.orange) }
            if let old {
                let missing = value.list.absentFavorites(old.favorites)
                if missing > 0 { Text("原有 \(missing) 个收藏在本次预览中暂缺，仍会保留收藏记录。") }
                if !value.list.canAutoReplace {
                    Text("只有部分订阅可用。确认替换将移除旧列表，保留同组同名的收藏和首选线路。")
                        .foregroundStyle(.orange)
                }
            }
        }
        Section {
            Button(old == nil ? "确认添加直播源" : "确认替换原直播源") {
                guard store.current,draft?.source.revision == value.source.revision else { return }
                do { try store.install(value,replacing:old); dismiss() }
                catch { warning = (error as? Failure)?.message ?? "未能保存直播源。" }
            }
            Button("返回修改") { draft = nil }
        } footer: {
            Text("播放会连接第三方媒体服务器。只添加你信任且有权使用的直播源。预览不会播放频道或请求台标。")
        }
        Section("频道预览") {
            ForEach(value.list.channels) { row in
                DisclosureGroup {
                    ForEach(Array(row.streams.enumerated()),id:\.offset) { index,stream in
                        Text(verbatim:stream.title(index) + " · " + (stream.url.host ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    VStack(alignment:.leading) {
                        Text(verbatim:row.name)
                        Text(verbatim:row.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
    var body:some View {
        Form {
            if !store.current { Text("账号已变更，请关闭此页。") }
            else if let draft { audit(draft) }
            else if ticket != nil { ProgressView("正在读取直播源…"); Button("停止读取") { cancel() } }
            else { fields }
        }
        .navigationTitle(draft == nil ? (online ? "订阅直播源" : "导入直播源") : "预览与确认")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { cancel(); dismiss() } } }
        .fileImporter(isPresented:$picking,allowedContentTypes:Self.types) { result in
            switch result {
            case .success(let url):preview(url)
            case .failure:warning = "无法打开所选文件。"
            }
        }
        .onAppear {
            guard !initialized,let old else { return }
            initialized = true
            name = old.name
            agent = old.agent
            if let old = old.subscription {
                primary = old.primary.absoluteString
                backup = old.backup?.absoluteString ?? ""
                minutes = old.minutes
                excluded = old.excluded
            }
        }
        .onDisappear { cancel() }
        .problem($warning)
    }
}
